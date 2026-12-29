/**
 * Session Repository Implementation
 * Implements SessionRepository using Durable Objects storage
 */

import {
  Session,
  DeviceId,
  SessionState,
  type SessionMetadata,
} from '../../../domain/session/session.entity';
import {
  RepositoryError,
  type SessionRepository,
  type SessionResult,
} from '../../../domain/session/session.repository';
import type { SessionId, DeviceId as DeviceIdentifier } from '@cicada/shared/types/common.types';
import type { SessionInfo } from '@cicada/shared/types/session.types';
import type { DurableObjectStorage } from '@cloudflare/workers-types';

const SESSION_KEY_PREFIX = 'session:';
const ACTIVE_SESSION_BY_DEVICE_PREFIX = 'active_session_by_device:';

function sessionStorageKey(sessionId: SessionId): string {
  return `${SESSION_KEY_PREFIX}${sessionId}`;
}

function activeSessionIndexKey(deviceId: string): string {
  return `${ACTIVE_SESSION_BY_DEVICE_PREFIX}${deviceId}`;
}

export class SessionRepositoryImpl implements SessionRepository {
  constructor(private readonly storage: DurableObjectStorage) {}

  async findById(sessionId: SessionId): Promise<SessionResult<Session | null>> {
    try {
      const sessionData = await this.storage.get<SessionInfo>(sessionStorageKey(sessionId));

      if (!sessionData) {
        return { success: true, data: null };
      }

      const session = this.toEntity(sessionData);
      return { success: true, data: session };
    } catch (error) {
      return {
        success: false,
        error: this.toRepositoryError('Failed to find session', error, { sessionId }),
      };
    }
  }

  async save(session: Session): Promise<SessionResult<void>> {
    try {
      const sessionId = session.id;
      if (!sessionId) {
        return {
          success: false,
          error: new RepositoryError('Session ID is required to persist session', {
            deviceId: session.deviceId,
          }),
        };
      }

      const sessionInfo = this.toSessionInfo(session);
      const sessionKey = sessionStorageKey(sessionId);
      const deviceId = sessionInfo.deviceId;
      if (sessionInfo.isActive && deviceId) {
        await this.storage.put({
          [sessionKey]: sessionInfo,
          [activeSessionIndexKey(deviceId)]: sessionId,
        });
      } else {
        const indexKey = deviceId ? activeSessionIndexKey(deviceId) : null;
        const [currentIndexedId] = await Promise.all([
          indexKey ? this.storage.get<SessionId>(indexKey) : Promise.resolve(undefined),
          this.storage.put(sessionKey, sessionInfo),
        ]);
        if (indexKey && currentIndexedId === sessionId) {
          await this.storage.delete(indexKey);
        }
      }
      return { success: true, data: undefined };
    } catch (error) {
      return {
        success: false,
        error: this.toRepositoryError('Failed to save session', error, {
          sessionId: session.id ?? null,
          deviceId: session.deviceId,
        }),
      };
    }
  }

  async delete(sessionId: SessionId): Promise<SessionResult<void>> {
    try {
      const sessionKey = sessionStorageKey(sessionId);
      const existing = await this.storage.get<SessionInfo>(sessionKey);
      await this.storage.delete(sessionKey);
      if (existing?.deviceId) {
        const indexKey = activeSessionIndexKey(existing.deviceId);
        const indexedSessionId = await this.storage.get<SessionId>(indexKey);
        if (indexedSessionId === sessionId) {
          await this.storage.delete(indexKey);
        }
      }
      return { success: true, data: undefined };
    } catch (error) {
      return {
        success: false,
        error: this.toRepositoryError('Failed to delete session', error, { sessionId }),
      };
    }
  }

  async findActiveByDeviceId(
    deviceId: DeviceIdentifier | DeviceId
  ): Promise<SessionResult<Session | null>> {
    const deviceIdStr = String(deviceId);
    try {
      const indexKey = activeSessionIndexKey(deviceIdStr);
      const indexedSessionId = await this.storage.get<SessionId>(indexKey);
      if (indexedSessionId) {
        const indexedSession = await this.storage.get<SessionInfo>(
          sessionStorageKey(indexedSessionId)
        );
        if (
          indexedSession &&
          indexedSession.deviceId === deviceIdStr &&
          indexedSession.isActive
        ) {
          return { success: true, data: this.toEntity(indexedSession) };
        }
        // 索引已过期或与实际会话不一致：清理脏索引并回退扫描以自愈。
        await this.storage.delete(indexKey);
      }

      const allSessions = await this.storage.list<SessionInfo>({ prefix: SESSION_KEY_PREFIX });

      for (const [, sessionData] of allSessions) {
        if (sessionData.deviceId === deviceIdStr && sessionData.isActive) {
          const session = this.toEntity(sessionData);
          if (sessionData.sessionId) {
            await this.storage.put(indexKey, sessionData.sessionId);
          }
          return { success: true, data: session };
        }
      }

      return { success: true, data: null };
    } catch (error) {
      return {
        success: false,
        error: this.toRepositoryError('Failed to find session by device ID', error, {
          deviceId: deviceIdStr,
        }),
      };
    }
  }

  async listActive(): Promise<SessionResult<Session[]>> {
    try {
      const allSessions = await this.storage.list<SessionInfo>({ prefix: SESSION_KEY_PREFIX });
      const sessions: Session[] = [];

      for (const [, sessionData] of allSessions) {
        if (sessionData.isActive) {
          sessions.push(this.toEntity(sessionData));
        }
      }

      return { success: true, data: sessions };
    } catch (error) {
      return {
        success: false,
        error: this.toRepositoryError('Failed to list active sessions', error),
      };
    }
  }

  private toEntity(sessionInfo: SessionInfo): Session {
    const rawDeviceId = sessionInfo.deviceId;
    if (!rawDeviceId) {
      throw new RepositoryError('Session payload missing deviceId', {
        sessionId: sessionInfo.sessionId,
      });
    }

    const deviceId = DeviceId.create(rawDeviceId);
    if (!deviceId) {
      throw new RepositoryError('Stored session has invalid deviceId', {
        deviceId: rawDeviceId,
        sessionId: sessionInfo.sessionId,
      });
    }

    const metadata = sessionInfo.metadata as SessionMetadata | undefined;

    return Session.create({
      sessionId: sessionInfo.sessionId,
      deviceId,
      connectedAt: sessionInfo.connectedAt ?? undefined,
      lastActivity: sessionInfo.lastActivity ?? undefined,
      lastPing: sessionInfo.lastPing ?? null,
      metadata,
      state: sessionInfo.isActive ? SessionState.ACTIVE : SessionState.INACTIVE,
    });
  }

  private toSessionInfo(session: Session): SessionInfo {
    return session.toSessionInfo();
  }

  private toRepositoryError(
    message: string,
    cause: unknown,
    context?: Record<string, unknown>
  ): RepositoryError {
    return new RepositoryError(message, {
      ...context,
      cause: cause instanceof Error ? cause.message : String(cause),
    });
  }
}
