/**
 * Unified Control Command Route (`POST /v1/control/command`)
 *
 * Shared application-layer entry point for iOS UIKit App, CLI, and MCP Gateway.
 * Accepts both the unified `ControlRequest` schema (`action`, `arguments`, `scope`, `deadline`)
 * and legacy (`command`, `params`) fields, enforces fail-fast deadlines and scope checks,
 * and dispatches through the Registry Durable Object (zero offline queueing).
 */

import {
  CONTROL_SCOPES,
  ErrorCode,
  getDeprecatedCommandReplacement,
  isValidCommand,
  isValidDeviceId,
  normalizeDeviceId,
  type ControlScope,
} from '@cicada/shared';
import type { Env, MiddlewareContext } from '../../types';
import { SESSION_CONSTANTS } from '../../config/constants';
import {
  copyDurableObjectResponse,
  toDurableObjectRequest,
} from '../../infrastructure/cloudflare/worker-fetch-adapter';
import { parseContextJsonBody } from '../../infrastructure/middleware/types';
import {
  controlErrorResponse,
  extractControlBearerToken,
  REGISTRY_FALLBACK_HEADER,
  ROOM_DIRECT_HEADER,
} from '../../infrastructure/persistence/durable-objects/session-manager.logic';
import {
  createPublicServerErrorResponse,
  PUBLIC_CONTROL_ERROR_HEADER,
} from '../public-error-response';

const MAX_KNOWN_DIRECT_DEVICES = 5000;
const knownDirectDevicesByNamespace = new WeakMap<object, Set<string>>();

function getKnownDirectDevices(namespace: unknown): Set<string> | undefined {
  if (!namespace || (typeof namespace !== 'object' && typeof namespace !== 'function')) {
    return undefined;
  }
  let known = knownDirectDevicesByNamespace.get(namespace);
  if (!known) {
    known = new Set<string>();
    knownDirectDevicesByNamespace.set(namespace, known);
  }
  return known;
}

/**
 * Record a verified device ID as eligible for 1-hop direct Room DO routing.
 * Bounded LRU per CICADA_SESSIONS namespace prevents empty-DO creation DoS and keeps tests isolated.
 */
export function rememberDirectDevice(namespace: unknown, deviceId: string): void {
  const known = getKnownDirectDevices(namespace);
  if (!known) {
    return;
  }
  if (known.has(deviceId)) {
    known.delete(deviceId);
  } else if (known.size >= MAX_KNOWN_DIRECT_DEVICES) {
    const oldest = known.values().next().value;
    if (oldest !== undefined) {
      known.delete(oldest);
    }
  }
  known.add(deviceId);
}

export function isKnownDirectDevice(namespace: unknown, deviceId: string): boolean {
  const known = getKnownDirectDevices(namespace);
  if (!known || !known.has(deviceId)) {
    return false;
  }
  // Refresh LRU recency on hit
  known.delete(deviceId);
  known.add(deviceId);
  return true;
}

export function forgetDirectDevice(namespace: unknown, deviceId: string): void {
  const known = getKnownDirectDevices(namespace);
  known?.delete(deviceId);
}

function stripInternalControlHeaders(response: Response): Response {
  response.headers.delete(ROOM_DIRECT_HEADER);
  response.headers.delete(REGISTRY_FALLBACK_HEADER);
  return response;
}

export async function dispatchControlCommand(params: {
  namespace: Env['CICADA_SESSIONS'];
  authorization: string;
  requestId: string;
  deviceId: string;
  bodyText: string;
}): Promise<Response> {
  const { namespace, authorization, requestId, deviceId, bodyText } = params;

  const createHeaders = (): Headers => {
    const headers = new Headers();
    headers.set('Authorization', authorization);
    headers.set('Content-Type', 'application/json');
    headers.set('X-Request-ID', requestId);
    return headers;
  };

  let didFallbackFromRoom = false;
  if (isKnownDirectDevice(namespace, deviceId)) {
    const room = namespace.get(namespace.idFromName(deviceId));
    const directResponse = await room.fetch(
      toDurableObjectRequest(
        new Request('http://session/control/direct', {
          method: 'POST',
          headers: createHeaders(),
          body: bodyText,
        })
      )
    );
    if (directResponse.headers.get(REGISTRY_FALLBACK_HEADER) === '1') {
      didFallbackFromRoom = true;
      forgetDirectDevice(namespace, deviceId);
      await directResponse.body?.cancel?.().catch(() => undefined);
    } else {
      return stripInternalControlHeaders(copyDurableObjectResponse(directResponse));
    }
  }

  const registry = namespace.get(namespace.idFromName(SESSION_CONSTANTS.REGISTRY_DO_NAME));
  const registryResponse = await registry.fetch(
    toDurableObjectRequest(
      new Request('http://registry/v1/control/command', {
        method: 'POST',
        headers: createHeaders(),
        body: bodyText,
      })
    )
  );
  if (!didFallbackFromRoom && registryResponse.headers.get(ROOM_DIRECT_HEADER) === '1') {
    rememberDirectDevice(namespace, deviceId);
  }
  return stripInternalControlHeaders(copyDurableObjectResponse(registryResponse));
}

const COMMAND_REQUIRED_SCOPE: Readonly<Record<string, ControlScope>> = {
  ping: 'read:status',
  status: 'read:status',
  sentry_status: 'read:status',
  work_session_start: 'control:work_session',
  work_session_stop: 'control:work_session',
  wake: 'control:work_session',
  sleep_displays: 'control:work_session',
  privacy_shield_enable: 'control:privacy_shield',
  privacy_shield_disable: 'control:privacy_shield',
  lock: 'system:high_risk',
  sentry_start: 'system:high_risk',
  sentry_stop: 'system:high_risk',
  sentry_unlock: 'system:high_risk',
};

export interface NormalizedControlPayload {
  device_id: string;
  command: string;
  request_id: string;
  client_id?: string;
  scope?: ControlScope;
  deadline?: number;
  params?: Record<string, unknown>;
}

export function normalizeUnifiedControlRequest(
  raw: Record<string, unknown>,
  fallbackRequestId: string,
  nowMs = Date.now()
): { ok: true; payload: NormalizedControlPayload } | { ok: false; status: number; code: string; error: string } {
  const deviceId = typeof raw.device_id === 'string' ? normalizeDeviceId(raw.device_id) : '';
  if (!deviceId || !isValidDeviceId(deviceId)) {
    return {
      ok: false,
      status: 400,
      code: ErrorCode.INVALID_DEVICE_ID,
      error: 'Valid device_id (MAC_<32 hex>) is required.',
    };
  }

  const command =
    typeof raw.command === 'string' && raw.command.trim()
      ? raw.command.trim()
      : typeof raw.action === 'string' && raw.action.trim()
        ? raw.action.trim()
        : '';
  if (!command || !isValidCommand(command)) {
    const replacement = command ? getDeprecatedCommandReplacement(command) : undefined;
    return {
      ok: false,
      status: 400,
      code: ErrorCode.INVALID_COMMAND,
      error: !command
        ? 'command (or action) is required.'
        : replacement
          ? `Command "${command}" has been replaced by "${replacement}".`
          : `Unsupported command: ${command}.`,
    };
  }

  let deadline: number | undefined;
  if (raw.deadline !== undefined) {
    if (typeof raw.deadline !== 'number' || !Number.isFinite(raw.deadline)) {
      return {
        ok: false,
        status: 400,
        code: 'invalid_deadline',
        error: 'deadline must be a finite epoch millisecond timestamp.',
      };
    }
    if (raw.deadline <= nowMs) {
      return {
        ok: false,
        status: 408,
        code: 'request_deadline_exceeded',
        error: 'Control request deadline has already expired.',
      };
    }
    deadline = raw.deadline;
  }

  let scope: ControlScope | undefined;
  if (raw.scope !== undefined) {
    if (typeof raw.scope !== 'string' || !(CONTROL_SCOPES as readonly string[]).includes(raw.scope)) {
      return {
        ok: false,
        status: 400,
        code: 'invalid_scope',
        error: `scope must be one of: ${CONTROL_SCOPES.join(', ')}.`,
      };
    }
    scope = raw.scope as ControlScope;
    const expectedScope = COMMAND_REQUIRED_SCOPE[command];
    if (expectedScope && scope !== expectedScope) {
      return {
        ok: false,
        status: 403,
        code: 'scope_mismatch',
        error: `Command "${command}" requires scope "${expectedScope}", received "${scope}".`,
      };
    }
  }

  const requestId =
    typeof raw.request_id === 'string' && raw.request_id.trim()
      ? raw.request_id.trim()
      : fallbackRequestId;

  const clientId =
    typeof raw.client_id === 'string' && raw.client_id.trim() ? raw.client_id.trim() : undefined;

  const rawParamsInput = raw.params !== undefined ? raw.params : raw.arguments;
  let rawParams: Record<string, unknown> | undefined;
  if (rawParamsInput !== undefined) {
    if (!rawParamsInput || typeof rawParamsInput !== 'object' || Array.isArray(rawParamsInput)) {
      return {
        ok: false,
        status: 400,
        code: 'invalid_params',
        error: 'params (or arguments) must be a JSON object.',
      };
    }
    rawParams = { ...(rawParamsInput as Record<string, unknown>) };
  }

  return {
    ok: true,
    payload: {
      device_id: deviceId,
      command,
      request_id: requestId,
      ...(clientId ? { client_id: clientId } : {}),
      ...(scope ? { scope } : {}),
      ...(deadline !== undefined ? { deadline } : {}),
      ...(rawParams && Object.keys(rawParams).length > 0 ? { params: rawParams } : {}),
    },
  };
}

export async function handleControlCommandRoute(context: MiddlewareContext): Promise<Response> {
  const { request, env, requestId } = context;

  // Worker 边缘预校验 Bearer 令牌格式，缺失/畸形鉴权零 DO RPC 快速失败，且 401 响应与 DO 完全一致。
  const token = extractControlBearerToken(request);
  if (!token) {
    return controlErrorResponse(
      ErrorCode.INVALID_TOKEN,
      'Capability token is missing or malformed.',
      401,
      Date.now()
    );
  }

  let raw: unknown;
  try {
    raw = await parseContextJsonBody(context);
  } catch {
    return Response.json(
      {
        ok: false,
        request_id: requestId,
        code: 'invalid_control_command',
        error: 'Request body must be valid JSON.',
        timestamp: Date.now(),
      },
      { status: 400 }
    );
  }

  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
    return Response.json(
      {
        ok: false,
        request_id: requestId,
        code: 'invalid_control_command',
        error: 'Request body must be a JSON object.',
        timestamp: Date.now(),
      },
      { status: 400 }
    );
  }

  const normalized = normalizeUnifiedControlRequest(raw as Record<string, unknown>, requestId);
  if (!normalized.ok) {
    return Response.json(
      {
        ok: false,
        request_id: requestId,
        code: normalized.code,
        error: normalized.error,
        timestamp: Date.now(),
      },
      { status: normalized.status }
    );
  }

  if (
    typeof env.CICADA_SESSIONS?.idFromName !== 'function' ||
    typeof env.CICADA_SESSIONS?.get !== 'function'
  ) {
    return Response.json(
      {
        ok: false,
        request_id: normalized.payload.request_id,
        command: normalized.payload.command,
        code: ErrorCode.AGENT_UNAVAILABLE,
        error: 'Device registry is unavailable.',
        timestamp: Date.now(),
      },
      {
        status: 503,
        headers: { [PUBLIC_CONTROL_ERROR_HEADER]: '1' },
      }
    );
  }

  try {
    return await dispatchControlCommand({
      namespace: env.CICADA_SESSIONS,
      authorization: `Bearer ${token}`,
      requestId,
      deviceId: normalized.payload.device_id,
      bodyText: JSON.stringify(normalized.payload),
    });
  } catch (error) {
    context.logger.error('Control command dispatch failed', {
      requestId,
      error: error as Error,
      tags: ['control', 'error'],
    });
    return createPublicServerErrorResponse(requestId);
  }
}
