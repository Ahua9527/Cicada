import type { ClientGrantRecord } from '@cicada/shared';
import { PUBLIC_CONTROL_ERROR_HEADER } from '../../../presentation/public-error-response';

export type ControlCommandPayload = {
  deviceId: string;
  command: string;
  requestId: string;
  deadline?: number;
  params?: Record<string, unknown>;
};

export function controlFailureStatus(code?: string): number {
  switch (code) {
    case 'grant_expired':
    case 'grant_revoked':
    case 'command_not_allowed':
      return 403;
    case 'agent_unavailable':
      return 503;
    case 'command_timeout':
      return 504;
    default:
      return 400;
  }
}

export function methodNotAllowed(allowed: string[]): Response {
  return Response.json(
    {
      success: false,
      error: 'Method not allowed',
    },
    {
      status: 405,
      headers: {
        Allow: allowed.join(', '),
      },
    }
  );
}

export function normalizeGrantCommands(value?: string[]): string[] {
  if (!Array.isArray(value)) {
    return [];
  }
  return Array.from(
    new Set(
      value
        .filter(command => typeof command === 'string')
        .map(command => command.trim())
        .filter(Boolean)
    )
  );
}

export function normalizeClientGrant(
  deviceId: string,
  value: Partial<ClientGrantRecord> | undefined,
  now: number
): ClientGrantRecord | undefined {
  if (!value || typeof value !== 'object') {
    return undefined;
  }
  const grantId = typeof value.grantId === 'string' ? value.grantId.trim() : '';
  const name = typeof value.name === 'string' ? value.name.trim() : '';
  const tokenHash = typeof value.tokenHash === 'string' ? value.tokenHash.trim() : '';
  const tokenPreview = typeof value.tokenPreview === 'string' ? value.tokenPreview.trim() : '';
  const allowedCommands = normalizeGrantCommands(value.allowedCommands);
  const expiresAt = typeof value.expiresAt === 'number' ? value.expiresAt : 0;
  const createdAt = typeof value.createdAt === 'number' ? value.createdAt : now;
  const updatedAt = typeof value.updatedAt === 'number' ? value.updatedAt : now;
  if (!grantId || !name || !tokenHash || !tokenPreview || allowedCommands.length === 0 || expiresAt <= now) {
    return undefined;
  }
  return {
    grantId,
    deviceId,
    name,
    tokenHash,
    tokenPreview,
    allowedCommands,
    expiresAt,
    revokedAt: typeof value.revokedAt === 'number' ? value.revokedAt : undefined,
    createdAt,
    updatedAt,
  };
}

export function extractCapabilityToken(request: Request): string | undefined {
  const authorization = (
    request.headers.get('Authorization') ??
    request.headers.get('authorization') ??
    ''
  ).trim();
  return authorization.match(/^bearer\s+(cicada_tk_[A-Za-z0-9_-]+)$/i)?.[1];
}

export function parseControlCommandPayload(
  payload: Record<string, unknown>,
  fallbackRequestId: string | (() => string)
): ControlCommandPayload {
  const deviceId = typeof payload.device_id === 'string' ? payload.device_id.trim() : '';
  const command = typeof payload.command === 'string' ? payload.command.trim() : '';
  const trimmedRequestId = typeof payload.request_id === 'string' ? payload.request_id.trim() : '';
  const requestId =
    trimmedRequestId ||
    (typeof fallbackRequestId === 'function' ? fallbackRequestId() : fallbackRequestId);
  const deadline =
    typeof payload.deadline === 'number' && Number.isFinite(payload.deadline)
      ? payload.deadline
      : undefined;
  const params =
    payload.params && typeof payload.params === 'object' && !Array.isArray(payload.params)
      ? (payload.params as Record<string, unknown>)
      : undefined;
  return { deviceId, command, requestId, ...(deadline !== undefined ? { deadline } : {}), params };
}

export function controlErrorResponse(
  code: string,
  error: string,
  status: number,
  timestamp: number,
  requestId = '',
  command = ''
): Response {
  const headers: Record<string, string> = {};
  if (
    (status === 503 || status === 504) &&
    (code === 'agent_unavailable' || code === 'command_timeout')
  ) {
    headers[PUBLIC_CONTROL_ERROR_HEADER] = '1';
  }
  return Response.json(
    {
      ok: false,
      request_id: requestId,
      command,
      code,
      error,
      timestamp,
    },
    { status, headers }
  );
}

export async function readJsonObject(
  request: Request
): Promise<Record<string, unknown> | undefined> {
  try {
    const payload = await request.json();
    if (!payload || typeof payload !== 'object' || Array.isArray(payload)) {
      return undefined;
    }
    return payload as Record<string, unknown>;
  } catch {
    return undefined;
  }
}
