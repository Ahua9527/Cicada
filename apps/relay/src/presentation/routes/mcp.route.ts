/**
 * MCP Gateway Route (`POST /mcp`)
 * Connects Streamable HTTP MCP JSON-RPC 2.0 requests to the Registry Durable Object.
 */

import { ErrorCode, normalizeDeviceId } from '@cicada/shared';
import type { MiddlewareContext } from '../../types';
import { SESSION_CONSTANTS } from '../../config/constants';
import {
  toDurableObjectRequest,
  toWorkerResponse,
} from '../../infrastructure/cloudflare/worker-fetch-adapter';
import { extractControlBearerTokenFromHeader } from '../../infrastructure/persistence/durable-objects/session-manager.logic';
import { dispatchControlCommand } from './control.route';
import {
  handleMcpJsonRpcRequest,
  type AuthorizedDeviceEntry,
  type McpDispatchBridge,
} from '../mcp/mcp-gateway';

function createRegistryMcpBridge(context: MiddlewareContext): McpDispatchBridge {
  const { env, requestId } = context;

  const getRegistry = () => {
    if (
      typeof env.CICADA_SESSIONS?.idFromName !== 'function' ||
      typeof env.CICADA_SESSIONS?.get !== 'function'
    ) {
      return undefined;
    }
    return env.CICADA_SESSIONS.get(
      env.CICADA_SESSIONS.idFromName(SESSION_CONSTANTS.REGISTRY_DO_NAME)
    );
  };

  return {
    async listAuthorizedDevices(authorizationHeader: string) {
      const token = extractControlBearerTokenFromHeader(authorizationHeader);
      if (!token) {
        return {
          ok: false,
          status: 401,
          code: ErrorCode.INVALID_TOKEN,
          error: 'Capability token is missing or malformed.',
        };
      }

      const registry = getRegistry();
      if (!registry) {
        return {
          ok: false,
          status: 503,
          code: 'registry_unavailable',
          error: 'Device registry is unavailable.',
        };
      }

      try {
        const rawResponse = await registry.fetch(
          toDurableObjectRequest(
            new Request('http://registry/registry/mcp/authorized-devices', {
              method: 'POST',
              headers: {
                Authorization: `Bearer ${token}`,
                'X-Request-ID': requestId,
              },
            })
          )
        );
        const response = toWorkerResponse(rawResponse);
        const body = (await response.json()) as {
          ok?: boolean;
          devices?: AuthorizedDeviceEntry[];
          code?: string;
          error?: string;
        };

        if (!response.ok || body.ok === false) {
          return {
            ok: false,
            status: response.status,
            code: body.code ?? 'unauthorized',
            error: body.error ?? 'Failed to list authorized devices.',
          };
        }

        return {
          ok: true,
          devices: Array.isArray(body.devices) ? body.devices : [],
        };
      } catch (error) {
        context.logger.error('MCP registry listAuthorizedDevices failed', {
          requestId,
          error: error as Error,
          tags: ['mcp', 'error'],
        });
        return {
          ok: false,
          status: 503,
          code: 'registry_unavailable',
          error: 'Device registry is temporarily unavailable.',
        };
      }
    },

    async dispatchCommand(authorizationHeader, payload) {
      const token = extractControlBearerTokenFromHeader(authorizationHeader);
      if (!token) {
        return {
          status: 401,
          body: {
            ok: false,
            code: ErrorCode.INVALID_TOKEN,
            error: 'Capability token is missing or malformed.',
          },
        };
      }

      if (
        typeof env.CICADA_SESSIONS?.idFromName !== 'function' ||
        typeof env.CICADA_SESSIONS?.get !== 'function'
      ) {
        return {
          status: 503,
          body: {
            ok: false,
            code: 'agent_unavailable',
            error: 'Device registry is unavailable.',
          },
        };
      }

      try {
        const deviceId = normalizeDeviceId(payload.device_id);
        const response = await dispatchControlCommand({
          namespace: env.CICADA_SESSIONS,
          authorization: `Bearer ${token}`,
          requestId,
          deviceId,
          bodyText: JSON.stringify({
            ...payload,
            device_id: deviceId,
            client_id: 'mcp',
          }),
        });
        const body = (await response.json()) as Record<string, unknown>;
        return { status: response.status, body };
      } catch (error) {
        context.logger.error('MCP registry dispatchCommand failed', {
          requestId,
          error: error as Error,
          tags: ['mcp', 'error'],
        });
        return {
          status: 503,
          body: {
            ok: false,
            code: 'registry_unavailable',
            error: 'Device registry is temporarily unavailable.',
          },
        };
      }
    },
  };
}

export async function handleMcpRoute(context: MiddlewareContext): Promise<Response> {
  return handleMcpJsonRpcRequest(
    context.request,
    context.requestId,
    createRegistryMcpBridge(context),
    context.rawBodyText ?? context.rawBodyBytes
  );
}

export async function handleMcpOptionsRoute(): Promise<Response> {
  return new Response(null, {
    status: 204,
    headers: {
      Allow: 'POST, OPTIONS',
      'MCP-Protocol-Version': '2025-03-26',
    },
  });
}

export async function handleMcpUnsupportedMethodRoute(): Promise<Response> {
  return Response.json(
    {
      jsonrpc: '2.0',
      id: null,
      error: {
        code: -32600,
        message: 'Method Not Allowed: use POST /mcp for JSON-RPC requests.',
      },
    },
    {
      status: 405,
      headers: {
        Allow: 'POST, OPTIONS',
        'MCP-Protocol-Version': '2025-03-26',
      },
    }
  );
}
