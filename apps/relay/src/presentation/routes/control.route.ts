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
import type { MiddlewareContext } from '../../types';
import { SESSION_CONSTANTS } from '../../config/constants';
import {
  toDurableObjectRequest,
  toWorkerResponse,
} from '../../infrastructure/cloudflare/worker-fetch-adapter';
import { parseContextJsonBody } from '../../infrastructure/middleware/types';
import {
  createPublicServerErrorResponse,
  PUBLIC_CONTROL_ERROR_HEADER,
} from '../public-error-response';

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
    const registry = env.CICADA_SESSIONS.get(
      env.CICADA_SESSIONS.idFromName(SESSION_CONSTANTS.REGISTRY_DO_NAME)
    );
    const authorization = request.headers.get('Authorization');
    const headers: Record<string, string> = {
      'Content-Type': 'application/json',
      'X-Request-ID': requestId,
    };
    if (authorization) {
      headers.Authorization = authorization;
    }

    const rawResponse = await registry.fetch(
      toDurableObjectRequest(
        new Request('http://registry/v1/control/command', {
          method: 'POST',
          headers,
          body: JSON.stringify(normalized.payload),
        })
      )
    );
    return toWorkerResponse(rawResponse);
  } catch (error) {
    context.logger.error('Control command dispatch failed', {
      requestId,
      error: error as Error,
      tags: ['control', 'error'],
    });
    return createPublicServerErrorResponse(requestId);
  }
}
