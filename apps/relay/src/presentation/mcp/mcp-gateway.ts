/**
 * Cicada Streamable HTTP MCP Gateway
 *
 * Implements JSON-RPC 2.0 MCP endpoints over `POST /mcp`:
 * - `initialize`, `notifications/initialized`, `ping`
 * - `tools/list` (6 fixed capability-scoped tools)
 * - `tools/call` (strict per-device authorization, mandatory `device_id`, zero arbitrary shell, fail-fast offline)
 */

import {
  MCP_TOOL_NAMES,
  PRIVACY_SHIELD_THEMES,
  isValidDeviceId,
  normalizeDeviceId,
  type McpToolName,
  type PrivacyShieldTheme,
} from '@cicada/shared';
import { API_CONSTANTS } from '../../config/constants';
import { decodeUtf8Body } from '../../infrastructure/middleware/types';
import { PUBLIC_CONTROL_ERROR_HEADER } from '../public-error-response';

export interface McpToolAnnotations {
  title: string;
  readOnlyHint: boolean;
  destructiveHint: boolean;
  idempotentHint: boolean;
  openWorldHint: boolean;
}

export interface McpToolDefinition {
  name: McpToolName;
  description: string;
  requiredScope: 'read:status' | 'control:work_session' | 'control:privacy_shield';
  annotations: McpToolAnnotations;
  inputSchema: Record<string, unknown>;
}

export interface AuthorizedDeviceEntry {
  device_id: string;
  display_name?: string;
  connected: boolean;
  last_seen: number;
  grant_id: string;
  allowed_commands: string[];
  expires_at: number;
}

export interface McpDispatchResult {
  status: number;
  body: Record<string, unknown>;
}

export interface McpDispatchBridge {
  listAuthorizedDevices(
    authorizationHeader: string
  ): Promise<{ ok: true; devices: AuthorizedDeviceEntry[] } | { ok: false; status: number; code: string; error: string }>;
  dispatchCommand(
    authorizationHeader: string,
    payload: {
      device_id: string;
      command: string;
      request_id: string;
      params?: Record<string, unknown>;
    }
  ): Promise<McpDispatchResult>;
}

interface JsonRpcRequest {
  jsonrpc?: unknown;
  id?: string | number | null;
  method?: unknown;
  params?: unknown;
}

const MCP_PROTOCOL_VERSION = '2025-03-26';

export const MCP_TOOL_DEFINITIONS: readonly McpToolDefinition[] = [
  {
    name: 'device.list',
    description: '列出当前令牌已授权的 Mac 设备及其在线状态（只返回已显式授权的设备）',
    requiredScope: 'read:status',
    annotations: {
      title: 'List Authorized Devices',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    inputSchema: {
      type: 'object',
      properties: {},
      additionalProperties: false,
    },
  },
  {
    name: 'device.status',
    description: '查询指定 Mac 设备的实时状态、电量与运行信息',
    requiredScope: 'read:status',
    annotations: {
      title: 'Get Device Status',
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    inputSchema: {
      type: 'object',
      required: ['device_id'],
      properties: {
        device_id: { type: 'string', description: '目标 Mac 设备 ID（MAC_<32位十六进制>）' },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'work_session.start',
    description: '让指定 Mac 持续或定时保持唤醒，可同时开启幕帘',
    requiredScope: 'control:work_session',
    annotations: {
      title: 'Start Work Session',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    inputSchema: {
      type: 'object',
      required: ['device_id'],
      properties: {
        device_id: { type: 'string' },
        continuous: { type: 'boolean', description: '设为 true 时持续保持唤醒，忽略计时时长' },
        lease_minutes: { type: 'integer', minimum: 15, maximum: 480 },
        privacy_shield: { type: 'boolean' },
        theme: { type: 'string', enum: [...PRIVACY_SHIELD_THEMES] },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'work_session.stop',
    description: '结束指定 Mac 的唤醒保护，默认保留幕帘',
    requiredScope: 'control:work_session',
    annotations: {
      title: 'Stop Work Session',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    inputSchema: {
      type: 'object',
      required: ['device_id'],
      properties: {
        device_id: { type: 'string' },
        disable_privacy_shield: { type: 'boolean' },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'privacy_shield.enable',
    description: '开启指定 Mac 的视觉隐私幕帘（保持 WindowServer 活跃以继续运行 GUI 测试）',
    requiredScope: 'control:privacy_shield',
    annotations: {
      title: 'Enable Privacy Shield',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    inputSchema: {
      type: 'object',
      required: ['device_id'],
      properties: {
        device_id: { type: 'string' },
        theme: { type: 'string', enum: [...PRIVACY_SHIELD_THEMES] },
      },
      additionalProperties: false,
    },
  },
  {
    name: 'privacy_shield.disable',
    description: '关闭指定 Mac 的视觉隐私幕帘',
    requiredScope: 'control:privacy_shield',
    annotations: {
      title: 'Disable Privacy Shield',
      readOnlyHint: false,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    inputSchema: {
      type: 'object',
      required: ['device_id'],
      properties: {
        device_id: { type: 'string' },
      },
      additionalProperties: false,
    },
  },
] as const;

const MCP_TOOLS_LIST_PAYLOAD = MCP_TOOL_DEFINITIONS.map(
  ({ name, description, annotations, inputSchema }) => ({
    name,
    description,
    annotations,
    inputSchema,
  })
);

const TOOL_TO_COMMAND: Readonly<Record<Exclude<McpToolName, 'device.list'>, string>> = {
  'device.status': 'status',
  'work_session.start': 'work_session_start',
  'work_session.stop': 'work_session_stop',
  'privacy_shield.enable': 'privacy_shield_enable',
  'privacy_shield.disable': 'privacy_shield_disable',
};

function jsonRpcResult(id: string | number | null, result: unknown, status = 200): Response {
  return Response.json(
    {
      jsonrpc: '2.0',
      id,
      result,
    },
    {
      status,
      headers: {
        'Content-Type': 'application/json',
        'MCP-Protocol-Version': MCP_PROTOCOL_VERSION,
      },
    }
  );
}

function jsonRpcError(
  id: string | number | null,
  code: number,
  message: string,
  status = 400,
  data?: Record<string, unknown>,
  extraHeaders?: Record<string, string>
): Response {
  const headers: Record<string, string> = {
    'Content-Type': 'application/json',
    'MCP-Protocol-Version': MCP_PROTOCOL_VERSION,
    ...(extraHeaders ?? {}),
  };
  if (status === 503 || status === 504) {
    // 保留 JSON-RPC 2.0 错误封包，避免被外层 REST 5xx 净化中间件改写成非 MCP 响应。
    headers[PUBLIC_CONTROL_ERROR_HEADER] = '1';
  }
  return Response.json(
    {
      jsonrpc: '2.0',
      id,
      error: {
        code,
        message,
        ...(data ? { data } : {}),
      },
    },
    {
      status,
      headers,
    }
  );
}

function mcpToolResult(payload: Record<string, unknown>, isError: boolean) {
  return {
    content: [
      {
        type: 'text',
        text: JSON.stringify(payload),
      },
    ],
    structuredContent: payload,
    isError,
  };
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function extractBearerHeader(request: Request): string | undefined {
  const auth = (request.headers.get('Authorization') ?? request.headers.get('authorization') ?? '').trim();
  const match = /^bearer\s+(cicada_tk_[A-Za-z0-9_-]+)$/i.exec(auth);
  return match ? `Bearer ${match[1]}` : undefined;
}

const TOOL_NAME_ALIASES: Record<string, McpToolName> = {
  device_list: 'device.list',
  device_status: 'device.status',
  work_session_start: 'work_session.start',
  work_session_stop: 'work_session.stop',
  privacy_shield_enable: 'privacy_shield.enable',
  privacy_shield_disable: 'privacy_shield.disable',
};

function normalizeToolName(raw: string): McpToolName | null {
  if ((MCP_TOOL_NAMES as readonly string[]).includes(raw)) {
    return raw as McpToolName;
  }
  return TOOL_NAME_ALIASES[raw] ?? null;
}

export async function handleMcpJsonRpcRequest(
  request: Request,
  requestId: string,
  bridge: McpDispatchBridge,
  preloadedBody?: string | Uint8Array
): Promise<Response> {
  let raw: unknown;
  try {
    if (typeof preloadedBody === 'string') {
      raw = JSON.parse(preloadedBody);
    } else if (preloadedBody !== undefined) {
      raw = JSON.parse(decodeUtf8Body(preloadedBody));
    } else {
      raw = await request.json();
    }
  } catch {
    return jsonRpcError(null, -32700, 'Parse error: request body must be valid JSON.', 400);
  }

  if (!isPlainObject(raw)) {
    return jsonRpcError(null, -32600, 'Invalid Request: expected JSON-RPC object.', 400);
  }

  const rpc = raw as JsonRpcRequest & { result?: unknown; error?: unknown };
  const id = typeof rpc.id === 'string' || typeof rpc.id === 'number' ? rpc.id : null;
  if (rpc.jsonrpc !== '2.0') {
    return jsonRpcError(id, -32600, 'Invalid Request: jsonrpc="2.0" is required.', 400);
  }

  // Streamable HTTP MCP 2025-03-26: client JSON-RPC responses (result/error without method)
  // and notifications (without id) are acknowledged with 202 Accepted.
  if (typeof rpc.method !== 'string') {
    if ('result' in rpc || 'error' in rpc) {
      return new Response(null, {
        status: 202,
        headers: { 'MCP-Protocol-Version': MCP_PROTOCOL_VERSION },
      });
    }
    return jsonRpcError(id, -32600, 'Invalid Request: jsonrpc="2.0" and string method are required.', 400);
  }

  if (rpc.method.startsWith('notifications/') || rpc.id === undefined) {
    if (rpc.method.startsWith('notifications/')) {
      return new Response(null, {
        status: 202,
        headers: { 'MCP-Protocol-Version': MCP_PROTOCOL_VERSION },
      });
    }
  }

  switch (rpc.method) {
    case 'initialize':
      return jsonRpcResult(id, {
        protocolVersion: MCP_PROTOCOL_VERSION,
        capabilities: {
          tools: {
            listChanged: false,
          },
        },
        serverInfo: {
          name: 'cicada-relay-mcp',
          version: API_CONSTANTS.VERSION,
        },
      });

    case 'ping':
      return jsonRpcResult(id, {});

    case 'tools/list':
      return jsonRpcResult(id, {
        tools: MCP_TOOLS_LIST_PAYLOAD,
      });

    case 'tools/call':
      return handleToolsCall(id, rpc.params, request, requestId, bridge);

    default:
      // Streamable HTTP MCP: unknown JSON-RPC methods return HTTP 200 with -32601
      // (HTTP 404 is reserved for expired MCP sessions).
      return jsonRpcError(id, -32601, `Method not found: ${rpc.method}`, 200);
  }
}

async function handleToolsCall(
  id: string | number | null,
  params: unknown,
  request: Request,
  requestId: string,
  bridge: McpDispatchBridge
): Promise<Response> {
  const authHeader = extractBearerHeader(request);
  if (!authHeader) {
    return jsonRpcError(
      id,
      -32001,
      'Unauthorized: valid Bearer cicada_tk_* capability token is required.',
      401,
      { code: 'invalid_token' },
      { 'WWW-Authenticate': 'Bearer realm="cicada-mcp"' }
    );
  }

  if (!isPlainObject(params) || typeof params.name !== 'string') {
    return jsonRpcError(id, -32602, 'Invalid params: tool name is required.', 200);
  }

  const toolName = normalizeToolName(params.name);
  if (!toolName) {
    return jsonRpcError(
      id,
      -32602,
      `Unknown or disallowed MCP tool: ${params.name}`,
      200,
      { code: 'tool_not_allowed' }
    );
  }

  if (params.arguments !== undefined && !isPlainObject(params.arguments)) {
    return jsonRpcError(
      id,
      -32602,
      'Invalid params: arguments must be a JSON object when provided.',
      200,
      { code: 'invalid_arguments' }
    );
  }
  const args = isPlainObject(params.arguments) ? params.arguments : {};

  if (toolName === 'device.list') {
    const extraKeys = Object.keys(args);
    if (extraKeys.length > 0) {
      return jsonRpcError(
        id,
        -32602,
        `Invalid params: device.list does not accept arguments (unexpected: ${extraKeys.join(', ')}).`,
        200,
        { code: 'unexpected_argument' }
      );
    }
    const listed = await bridge.listAuthorizedDevices(authHeader);
    if (!listed.ok) {
      if (listed.status === 401 || listed.status === 403) {
        return jsonRpcResult(
          id,
          mcpToolResult(
            {
              ok: false,
              tool: 'device.list',
              code: listed.code,
              error: listed.error,
            },
            true
          )
        );
      }
      return jsonRpcError(id, -32002, listed.error, listed.status, { code: listed.code });
    }
    return jsonRpcResult(
      id,
      mcpToolResult(
        {
          ok: true,
          devices: listed.devices,
          total: listed.devices.length,
          online: listed.devices.filter(device => device.connected).length,
        },
        false
      )
    );
  }

  const deviceId = typeof args.device_id === 'string' ? normalizeDeviceId(args.device_id) : '';
  if (!deviceId || !isValidDeviceId(deviceId)) {
    return jsonRpcError(
      id,
      -32602,
      'Invalid params: every device tool requires an explicit valid device_id (MAC_<32 hex>).',
      200,
      { code: 'invalid_device_id' }
    );
  }

  const validation = validateToolArguments(toolName, args);
  if (!validation.ok) {
    return jsonRpcError(id, -32602, validation.error, 200, { code: validation.code });
  }

  const command = TOOL_TO_COMMAND[toolName];
  const dispatchResult = await bridge.dispatchCommand(authHeader, {
    device_id: deviceId,
    command,
    request_id: `mcp-${requestId}`,
    ...(validation.commandParams ? { params: validation.commandParams } : {}),
  });

  const ok =
    dispatchResult.status >= 200 &&
    dispatchResult.status < 300 &&
    dispatchResult.body.ok === true &&
    dispatchResult.body.success !== false;
  if (!ok) {
    const errCode =
      typeof dispatchResult.body.code === 'string' ? dispatchResult.body.code : 'dispatch_failed';
    const errMsg =
      typeof dispatchResult.body.error === 'string'
        ? dispatchResult.body.error
        : typeof dispatchResult.body.message === 'string'
          ? dispatchResult.body.message
          : 'Device command failed.';
    if (dispatchResult.status === 503 && errCode === 'registry_unavailable') {
      return jsonRpcError(id, -32002, errMsg, 503, { code: errCode });
    }
    return jsonRpcResult(
      id,
      mcpToolResult(
        {
          ok: false,
          device_id: deviceId,
          tool: toolName,
          command,
          code: errCode,
          error: errMsg,
        },
        true
      )
    );
  }

  return jsonRpcResult(
    id,
    mcpToolResult(
      {
        ok: true,
        device_id: deviceId,
        tool: toolName,
        command,
        message: dispatchResult.body.message,
        data: dispatchResult.body.data ?? {},
        latency_ms: dispatchResult.body.latency_ms,
      },
      false
    )
  );
}

const ALLOWED_TOOL_ARGUMENT_KEYS: Record<Exclude<McpToolName, 'device.list'>, readonly string[]> = {
  'device.status': ['device_id'],
  'privacy_shield.disable': ['device_id'],
  'work_session.start': ['device_id', 'lease_minutes', 'continuous', 'privacy_shield', 'theme'],
  'work_session.stop': ['device_id', 'disable_privacy_shield'],
  'privacy_shield.enable': ['device_id', 'theme'],
};

function validateToolArguments(
  toolName: Exclude<McpToolName, 'device.list'>,
  args: Record<string, unknown>
):
  | { ok: true; commandParams?: Record<string, unknown> }
  | { ok: false; code: string; error: string } {
  const allowedKeys = ALLOWED_TOOL_ARGUMENT_KEYS[toolName];
  const unexpectedKeys = Object.keys(args).filter(key => !allowedKeys.includes(key));
  if (unexpectedKeys.length > 0) {
    return {
      ok: false,
      code: 'unexpected_argument',
      error: `Unexpected argument(s) for ${toolName}: ${unexpectedKeys.join(', ')}. Allowed: ${allowedKeys.join(', ')}.`,
    };
  }
  switch (toolName) {
    case 'device.status':
    case 'privacy_shield.disable':
      return { ok: true };

    case 'work_session.start': {
      const commandParams: Record<string, unknown> = {};
      if (args.continuous !== undefined) {
        if (typeof args.continuous !== 'boolean') {
          return { ok: false, code: 'invalid_param', error: 'continuous must be a boolean.' };
        }
        commandParams.continuous = args.continuous;
      }
      if (!args.continuous && args.lease_minutes !== undefined) {
        if (
          typeof args.lease_minutes !== 'number' ||
          !Number.isInteger(args.lease_minutes) ||
          args.lease_minutes < 15 ||
          args.lease_minutes > 480
        ) {
          return {
            ok: false,
            code: 'invalid_lease_minutes',
            error: 'lease_minutes must be an integer between 15 and 480.',
          };
        }
        commandParams.lease_minutes = args.lease_minutes;
      }
      if (args.privacy_shield !== undefined) {
        if (typeof args.privacy_shield !== 'boolean') {
          return { ok: false, code: 'invalid_param', error: 'privacy_shield must be a boolean.' };
        }
        commandParams.privacy_shield = args.privacy_shield;
      }
      if (args.theme !== undefined) {
        if (
          typeof args.theme !== 'string' ||
          !(PRIVACY_SHIELD_THEMES as readonly string[]).includes(args.theme as PrivacyShieldTheme)
        ) {
          return {
            ok: false,
            code: 'invalid_theme',
            error: `theme must be one of: ${PRIVACY_SHIELD_THEMES.join(', ')}.`,
          };
        }
        commandParams.theme = args.theme;
      }
      return { ok: true, commandParams };
    }

    case 'work_session.stop': {
      const commandParams: Record<string, unknown> = {};
      if (args.disable_privacy_shield !== undefined) {
        if (typeof args.disable_privacy_shield !== 'boolean') {
          return {
            ok: false,
            code: 'invalid_param',
            error: 'disable_privacy_shield must be a boolean.',
          };
        }
        commandParams.disable_privacy_shield = args.disable_privacy_shield;
      }
      return { ok: true, commandParams };
    }

    case 'privacy_shield.enable': {
      const commandParams: Record<string, unknown> = {};
      if (args.theme !== undefined) {
        if (
          typeof args.theme !== 'string' ||
          !(PRIVACY_SHIELD_THEMES as readonly string[]).includes(args.theme as PrivacyShieldTheme)
        ) {
          return {
            ok: false,
            code: 'invalid_theme',
            error: `theme must be one of: ${PRIVACY_SHIELD_THEMES.join(', ')}.`,
          };
        }
        commandParams.theme = args.theme;
      }
      return { ok: true, commandParams };
    }
  }
}
