import { ErrorCode, constantTimeStringEqual, type ClientGrantRecord } from '@cicada/shared';
import { PUBLIC_CONTROL_ERROR_HEADER } from '../../../presentation/public-error-response';

/** Internal DO ↔ Worker header signaling Room DO lacks hydrated grants and Worker must fall back to Registry DO. */
export const REGISTRY_FALLBACK_HEADER = 'X-Cicada-Registry-Fallback';

/** Internal DO ↔ Worker header signaling Registry confirmed a live Room DO ready for 1-hop direct routing. */
export const ROOM_DIRECT_HEADER = 'X-Cicada-Room-Direct';

/** Registry retains revoked/expired grants for 7 days to disambiguate 403 revoked/expired vs 401 invalid_token. */
export const CLIENT_GRANT_RETENTION_MS = 7 * 24 * 60 * 60 * 1000;

export type ControlCommandPayload = {
  deviceId: string;
  command: string;
  requestId: string;
  deadline?: number;
  params?: Record<string, unknown>;
};

export type GrantAuthorizationResult =
  | { ok: true; grant: ClientGrantRecord }
  | { ok: false; code: string; error: string; status: number };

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

export function extractControlBearerTokenFromHeader(
  authorizationHeader: string | null | undefined
): string | undefined {
  const authorization = (authorizationHeader ?? '').trim();
  return authorization.match(/^bearer\s+(cicada_tk_[A-Za-z0-9_-]+)$/i)?.[1];
}

export function extractCapabilityToken(request: Request): string | undefined {
  return extractControlBearerTokenFromHeader(
    request.headers.get('Authorization') ?? request.headers.get('authorization')
  );
}

export const extractControlBearerToken = extractCapabilityToken;

export function pruneRetainedClientGrants(
  grants: readonly ClientGrantRecord[],
  now: number
): ClientGrantRecord[] {
  const retentionCutoff = now - CLIENT_GRANT_RETENTION_MS;
  return grants.filter(
    existing =>
      (existing.revokedAt === undefined || existing.revokedAt >= retentionCutoff) &&
      existing.expiresAt >= retentionCutoff
  );
}

export function clientGrantsEqual(
  a: ClientGrantRecord | undefined,
  b: ClientGrantRecord | undefined
): boolean {
  if (!a || !b) {
    return false;
  }
  if (
    a.grantId !== b.grantId ||
    a.deviceId !== b.deviceId ||
    a.name !== b.name ||
    a.tokenHash !== b.tokenHash ||
    a.tokenPreview !== b.tokenPreview ||
    a.expiresAt !== b.expiresAt ||
    a.revokedAt !== b.revokedAt ||
    a.createdAt !== b.createdAt ||
    a.updatedAt !== b.updatedAt ||
    a.allowedCommands.length !== b.allowedCommands.length
  ) {
    return false;
  }
  for (let i = 0; i < a.allowedCommands.length; i += 1) {
    if (a.allowedCommands[i] !== b.allowedCommands[i]) {
      return false;
    }
  }
  return true;
}

export function clientGrantListsEqual(
  a: readonly ClientGrantRecord[] | null | undefined,
  b: readonly ClientGrantRecord[] | null | undefined
): boolean {
  if (!a || !b) {
    return false;
  }
  if (a.length !== b.length) {
    return false;
  }
  if (a.length === 0) {
    return true;
  }
  const byId = new Map<string, ClientGrantRecord>();
  for (const item of a) {
    byId.set(item.grantId, item);
  }
  if (byId.size !== b.length) {
    return false;
  }
  for (const item of b) {
    if (!clientGrantsEqual(byId.get(item.grantId), item)) {
      return false;
    }
  }
  return true;
}

export function authorizeControlGrant(
  grants: readonly ClientGrantRecord[] | undefined,
  tokenHash: string,
  command: string,
  now: number
): GrantAuthorizationResult {
  const matchingGrants = (grants ?? []).filter(
    candidate =>
      candidate.tokenHash.length === tokenHash.length &&
      constantTimeStringEqual(candidate.tokenHash, tokenHash)
  );
  // 同一个共享 token 续期或扩容权限时，7 天保留期内可能同时存在旧记录与新记录：
  // 优先匹配「有效且允许本次命令」的授权，其次匹配「仍有效」的授权，最后才回退到最新一条已吊销/过期记录。
  const activeMatchingGrants = matchingGrants.filter(
    candidate => !candidate.revokedAt && now < candidate.expiresAt
  );
  const grant =
    activeMatchingGrants.find(candidate => candidate.allowedCommands.includes(command)) ??
    activeMatchingGrants[activeMatchingGrants.length - 1] ??
    matchingGrants.slice().sort((a, b) => (b.updatedAt ?? 0) - (a.updatedAt ?? 0))[0];

  if (!grant) {
    return {
      ok: false,
      code: ErrorCode.INVALID_TOKEN,
      error: 'Capability token is invalid.',
      status: 401,
    };
  }
  if (grant.revokedAt) {
    return {
      ok: false,
      code: ErrorCode.GRANT_REVOKED,
      error: 'Client grant has been revoked.',
      status: 403,
    };
  }
  if (now >= grant.expiresAt) {
    return {
      ok: false,
      code: ErrorCode.GRANT_EXPIRED,
      error: 'Client grant has expired.',
      status: 403,
    };
  }
  if (!grant.allowedCommands.includes(command)) {
    return {
      ok: false,
      code: ErrorCode.COMMAND_NOT_ALLOWED,
      error: 'Client grant does not allow this command.',
      status: 403,
    };
  }
  return { ok: true, grant };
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
