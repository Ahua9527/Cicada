/**
 * Session Manager Durable Object
 * Manages WebSocket sessions using Cloudflare Durable Objects
 */

import {
  SessionInfo,
  Timer,
  RelayTransportMessage,
  RELAY_CLOSE_CODES,
  ClientGrantRecord,
  Env,
} from '../../../types';
import { ErrorCode, constantTimeStringEqual, isValidDeviceId, normalizeDeviceId } from '@cicada/shared';
import { SESSION_CONSTANTS } from '../../../config/constants';
import {
  createPublicServerErrorResponse,
  enforcePublicServerErrorResponse,
  generateRequestId,
  PUBLIC_CONTROL_ERROR_HEADER,
} from '../../../presentation/public-error-response';
import { sanitizeError } from '../../../utils/sensitive-error';
import {
  copyDurableObjectResponse,
  toDurableObjectRequest,
} from '../../cloudflare/worker-fetch-adapter';
import {
  methodNotAllowed,
  extractCapabilityToken,
  normalizeClientGrant,
  parseControlCommandPayload,
  readJsonObject,
  controlErrorResponse,
  controlFailureStatus,
  authorizeControlGrant,
  clientGrantsEqual,
  clientGrantListsEqual,
  pruneRetainedClientGrants,
  REGISTRY_FALLBACK_HEADER,
  ROOM_DIRECT_HEADER,
} from './session-manager.logic';

const ROOM_GRANTS_STORAGE_KEY = 'room_grants';

type RoomGrantsSnapshot = {
  deviceId?: string;
  sessionId?: string;
  grants: ClientGrantRecord[];
};

const TEXT_ENCODER = new TextEncoder();
const TEXT_DECODER = new TextDecoder();

type DeviceRegistryRecord = {
  deviceId: string;
  displayName?: string;
  connected: boolean;
  liveSessionId?: string;
  agentIdentityPublicKey?: string;
  clientGrants?: ClientGrantRecord[];
  connectedAt?: number;
  lastPing?: number;
  lastSeen: number;
  uptime?: number;
  sessionId?: string;
  ipAddress?: string;
  userAgent?: string;
};

type RelayRoomInfo = {
  sessionId: string;
  deviceId?: string;
  agentIdentityPublicKey?: string;
};

/** 一次性注册码只存 SHA-256 哈希，明文只在签发响应里出现一次。 */
type EnrollmentCodeRecord = {
  codeHash: string;
  createdAt: number;
  expiresAt: number;
  usedAt?: number;
};

const ENROLLMENT_CODE_FAILURES = {
  agent_enrollment_code_required: {
    status: 401,
    error: 'A new device needs an accepted pairing statement or managed enrollment code.',
  },
  agent_enrollment_code_invalid: { status: 403, error: 'Agent enrollment code is invalid.' },
  agent_enrollment_code_expired: { status: 401, error: 'Agent enrollment code has expired.' },
  agent_enrollment_code_used: { status: 409, error: 'Agent enrollment code was already used.' },
} as const;

type EnrollmentCodeFailure = keyof typeof ENROLLMENT_CODE_FAILURES;

type PendingControlCommand = {
  resolve: (response: Response) => void;
  timer: Timer;
  clientRequestId: string;
  command: string;
  dispatchedAt: number;
};

export interface SessionManagerOptions {
  sessionTimeout?: number;
  cleanupInterval?: number;
  agentAbsenceGraceMs?: number;
  controlCommandTimeoutMs?: number;
  maxUsedRegistrationNonces?: number;
  noncePruneIntervalMs?: number;
}

export class SessionManagerDO {
  private sessionInfo: Map<string, SessionInfo> = new Map();
  private registryDevices: Map<string, DeviceRegistryRecord> = new Map();
  private tokenHashToDeviceIds: Map<string, Set<string>> = new Map();
  private deviceGrantIndexes: Map<string, Map<string, ClientGrantRecord[]>> = new Map();
  private activeDeviceCount = 0;
  private enrollmentCodes: EnrollmentCodeRecord[] = [];
  private enrollmentCodesLoaded = false;
  private enrollmentCodesLoadPromise: Promise<void> | null = null;
  private relaySockets: Map<'agent', WebSocket> = new Map();
  private relayRoomInfo: RelayRoomInfo | null = null;
  private agentAbsenceTimer: Timer | null = null;
  private agentAbsentSince: number | null = null;
  private pendingControlCommands: Map<string, PendingControlCommand> = new Map();
  private usedRegistrationNonces: Map<string, number> = new Map();
  private lastNoncePruneAt = 0;
  private options: Required<SessionManagerOptions>;
  private cleanupTimer: Timer | null = null;
  private saveInFlight = false;
  private saveDirty = false;
  private registryLoaded = false;
  private registryLoadPromise: Promise<void> | null = null;
  private pendingAbsencePersisted = false;
  private suppressedCloseSockets = new WeakSet<WebSocket>();
  private roomClientGrants: ClientGrantRecord[] | null = null;
  private roomGrantById: Map<string, ClientGrantRecord> | null = null;
  private roomGrantIndex: Map<string, ClientGrantRecord[]> | null = null;
  private roomGrantsSynced = false;
  private roomGrantsChecked = false;
  private roomGrantsPersisted = false;
  private roomDeviceId: string | undefined;
  private lastSyncedSessionId: string | undefined;
  private offlineNotifiedForSessionId: string | null = null;
  private inFlightActiveGrantIds: Set<string> = new Set();
  private revokedWhileInFlightGrantIds: Set<string> = new Set();

  constructor(
    private state: DurableObjectState,
    private env: Env,
    options: SessionManagerOptions = {}
  ) {
    this.options = {
      sessionTimeout: options.sessionTimeout ?? SESSION_CONSTANTS.TIMEOUT,
      cleanupInterval: options.cleanupInterval ?? SESSION_CONSTANTS.CLEANUP_INTERVAL,
      agentAbsenceGraceMs: options.agentAbsenceGraceMs ?? SESSION_CONSTANTS.AGENT_ABSENCE_GRACE_MS,
      controlCommandTimeoutMs:
        options.controlCommandTimeoutMs ?? SESSION_CONSTANTS.CONTROL_COMMAND_TIMEOUT_MS,
      maxUsedRegistrationNonces:
        options.maxUsedRegistrationNonces ?? SESSION_CONSTANTS.MAX_USED_REGISTRATION_NONCES,
      noncePruneIntervalMs:
        options.noncePruneIntervalMs ?? SESSION_CONSTANTS.NONCE_PRUNE_INTERVAL_MS,
    };

    const hibernatableState = this.state as DurableObjectState & {
      setWebSocketAutoResponse?: (pair: unknown) => void;
    };
    const PairCtor = (
      globalThis as { WebSocketRequestResponsePair?: new (req: string, res: string) => unknown }
    ).WebSocketRequestResponsePair;
    if (typeof hibernatableState.setWebSocketAutoResponse === 'function' && PairCtor) {
      // 允许静态心跳包 {"type":"ping"} 在 Cloudflare DO 休眠态自动回 {"type":"pong"}，避免唤醒 JS isolate。
      hibernatableState.setWebSocketAutoResponse(
        new PairCtor('{"type":"ping"}', '{"type":"pong"}')
      );
    }

    // 设备专属 Room DO（id.name 为 MAC_<32 hex> 或存在休眠中的 agent WebSocket）只负责房间与命令转发，
    // 不保存全局注册表或历史会话，唤醒时跳过 SQLite 读取以降低延迟与计费开销。
    if (!this.isDeviceRoomInstance() && !this.hasHibernatedAgentSockets()) {
      this.state.blockConcurrencyWhile(async () => {
        await this.loadSessions();
        if (this.sessionInfo.size > 0) {
          this.startCleanupTimer();
        }
      });
    }
  }

  private isDeviceRoomInstance(): boolean {
    return typeof this.state.id.name === 'string' && isValidDeviceId(this.state.id.name);
  }

  private supportsWebSocketHibernation(): boolean {
    return (
      typeof (this.state as DurableObjectState & { acceptWebSocket?: unknown })
        .acceptWebSocket === 'function'
    );
  }

  private hasHibernatedAgentSockets(): boolean {
    const hibernated = (
      this.state as DurableObjectState & { getWebSockets?: (tag?: string) => WebSocket[] }
    ).getWebSockets?.('agent');
    return Array.isArray(hibernated) && hibernated.length > 0;
  }

  private setRoomClientGrants(grants: ClientGrantRecord[]): void {
    const nextGrants = grants.slice();
    const byId = new Map<string, ClientGrantRecord>();
    const index = new Map<string, ClientGrantRecord[]>();
    for (const grant of nextGrants) {
      byId.set(grant.grantId, grant);
      let bucket = index.get(grant.tokenHash);
      if (!bucket) {
        bucket = [];
        index.set(grant.tokenHash, bucket);
      }
      bucket.push(grant);
    }
    this.roomClientGrants = nextGrants;
    this.roomGrantById = byId;
    this.roomGrantIndex = index;
    this.roomGrantsSynced = true;
    this.roomGrantsChecked = true;
  }

  private clearRoomClientGrants(): void {
    this.roomClientGrants = null;
    this.roomGrantById = null;
    this.roomGrantIndex = null;
    this.roomGrantsSynced = false;
    this.roomGrantsChecked = true;
    this.roomGrantsPersisted = false;
    this.roomDeviceId = undefined;
    this.lastSyncedSessionId = undefined;
    this.inFlightActiveGrantIds.clear();
    this.revokedWhileInFlightGrantIds.clear();
  }

  private async persistRoomGrantsSnapshot(): Promise<void> {
    if (!this.roomGrantsSynced || !this.roomClientGrants) {
      return;
    }
    const snapshot: RoomGrantsSnapshot = {
      ...(this.roomDeviceId ?? this.relayRoomInfo?.deviceId
        ? { deviceId: this.roomDeviceId ?? this.relayRoomInfo?.deviceId }
        : {}),
      ...(this.relayRoomInfo?.sessionId ?? this.lastSyncedSessionId
        ? { sessionId: this.relayRoomInfo?.sessionId ?? this.lastSyncedSessionId }
        : {}),
      grants: this.roomClientGrants,
    };
    await this.state.storage.put(ROOM_GRANTS_STORAGE_KEY, snapshot);
    this.roomGrantsPersisted = true;
  }

  private async ensureRoomGrantsLoaded(): Promise<boolean> {
    if (this.roomGrantsSynced) {
      return true;
    }
    if (this.roomGrantsChecked) {
      return false;
    }
    this.roomGrantsChecked = true;
    try {
      const saved = await this.state.storage.get<RoomGrantsSnapshot | ClientGrantRecord[]>(
        ROOM_GRANTS_STORAGE_KEY
      );
      if (Array.isArray(saved)) {
        this.roomGrantsPersisted = true;
        this.setRoomClientGrants(saved);
        return true;
      }
      if (saved && typeof saved === 'object' && Array.isArray(saved.grants)) {
        if (typeof saved.deviceId === 'string' && saved.deviceId) {
          this.roomDeviceId = normalizeDeviceId(saved.deviceId);
        }
        if (typeof saved.sessionId === 'string' && saved.sessionId) {
          this.lastSyncedSessionId = saved.sessionId;
        }
        this.roomGrantsPersisted = true;
        this.setRoomClientGrants(saved.grants);
        return true;
      }
    } catch (error) {
      this.roomGrantsChecked = false;
      this.logStructured('warn', 'Failed to load room grants snapshot', { error });
    }
    return false;
  }

  private isRegistryInstance(): boolean {
    return this.state.id.name === SESSION_CONSTANTS.REGISTRY_DO_NAME;
  }

  private registryDeviceStorageKey(deviceId: string): string {
    return `${SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY_PREFIX}${deviceId}`;
  }

  private removeDeviceFromGrantIndexes(deviceId: string): void {
    const perDeviceIndex = this.deviceGrantIndexes.get(deviceId);
    if (!perDeviceIndex) {
      return;
    }
    for (const tokenHash of perDeviceIndex.keys()) {
      const devices = this.tokenHashToDeviceIds.get(tokenHash);
      if (devices) {
        devices.delete(deviceId);
        if (devices.size === 0) {
          this.tokenHashToDeviceIds.delete(tokenHash);
        }
      }
    }
    this.deviceGrantIndexes.delete(deviceId);
  }

  private addDeviceToGrantIndexes(
    deviceId: string,
    grants: ClientGrantRecord[] | undefined
  ): void {
    if (!grants || grants.length === 0) {
      return;
    }
    const perDeviceIndex = new Map<string, ClientGrantRecord[]>();
    for (const grant of grants) {
      const tokenHash = grant.tokenHash;
      if (!tokenHash) {
        continue;
      }
      let bucket = perDeviceIndex.get(tokenHash);
      if (!bucket) {
        bucket = [];
        perDeviceIndex.set(tokenHash, bucket);
      }
      bucket.push(grant);

      let deviceSet = this.tokenHashToDeviceIds.get(tokenHash);
      if (!deviceSet) {
        deviceSet = new Set<string>();
        this.tokenHashToDeviceIds.set(tokenHash, deviceSet);
      }
      deviceSet.add(deviceId);
    }
    if (perDeviceIndex.size > 0) {
      this.deviceGrantIndexes.set(deviceId, perDeviceIndex);
    }
  }

  private setRegistryDeviceRecord(record: DeviceRegistryRecord): void {
    const deviceId = record.deviceId;
    const previous = this.registryDevices.get(deviceId);
    if (previous?.connected && !record.connected) {
      this.activeDeviceCount = Math.max(0, this.activeDeviceCount - 1);
    } else if (!previous?.connected && record.connected) {
      this.activeDeviceCount += 1;
    }

    if (!previous || previous.clientGrants !== record.clientGrants) {
      this.removeDeviceFromGrantIndexes(deviceId);
      this.addDeviceToGrantIndexes(deviceId, record.clientGrants);
    }

    this.registryDevices.set(deviceId, record);
  }

  private deleteRegistryDeviceRecord(deviceId: string): boolean {
    const previous = this.registryDevices.get(deviceId);
    if (!previous) {
      return false;
    }
    if (previous.connected) {
      this.activeDeviceCount = Math.max(0, this.activeDeviceCount - 1);
    }
    this.removeDeviceFromGrantIndexes(deviceId);
    this.registryDevices.delete(deviceId);
    return true;
  }

  private async ensureRegistryLoaded(): Promise<void> {
    if (this.registryLoaded) {
      return;
    }
    if (this.registryLoadPromise) {
      return this.registryLoadPromise;
    }
    const loadTask = (async () => {
      const prefix = SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY_PREFIX;
      const [shardedEntries, legacyData] = await Promise.all([
        typeof this.state.storage.list === 'function'
          ? this.state.storage.list<DeviceRegistryRecord>({ prefix })
          : Promise.resolve(new Map<string, DeviceRegistryRecord>()),
        this.state.storage.get<DeviceRegistryRecord[]>(
          SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY
        ),
      ]);

      const loadedDevices = new Map<string, DeviceRegistryRecord>();
      if (shardedEntries) {
        for (const [key, record] of shardedEntries) {
          if (!key.startsWith(prefix)) {
            continue;
          }
          if (typeof record?.deviceId === 'string' && record.deviceId.trim()) {
            const normalizedId = normalizeDeviceId(record.deviceId);
            loadedDevices.set(normalizedId, {
              ...record,
              deviceId: normalizedId,
            });
          }
        }
      }

      if (Array.isArray(legacyData)) {
        // 无感懒迁移旧版单键 device_registry -> device_registry:<deviceId>：
        // 已分片记录优先保留，缺失记录按 DO 单次 128 键上限分批写入后再删除旧键，确保幂等与崩溃安全。
        const recordsToMigrate: Array<[string, DeviceRegistryRecord]> = [];
        for (const record of legacyData) {
          if (typeof record?.deviceId === 'string' && record.deviceId.trim()) {
            const normalizedId = normalizeDeviceId(record.deviceId);
            if (!loadedDevices.has(normalizedId)) {
              const normalizedRecord: DeviceRegistryRecord = {
                ...record,
                deviceId: normalizedId,
              };
              loadedDevices.set(normalizedId, normalizedRecord);
              recordsToMigrate.push([
                this.registryDeviceStorageKey(normalizedId),
                normalizedRecord,
              ]);
            }
          }
        }
        const batchSize = SESSION_CONSTANTS.STORAGE_PUT_BATCH_SIZE;
        for (let offset = 0; offset < recordsToMigrate.length; offset += batchSize) {
          const batch: Record<string, DeviceRegistryRecord> = {};
          const end = Math.min(offset + batchSize, recordsToMigrate.length);
          for (let i = offset; i < end; i++) {
            const [key, record] = recordsToMigrate[i]!;
            batch[key] = record;
          }
          await this.state.storage.put(batch);
        }
        await this.state.storage.delete(SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY);
      }

      this.registryDevices.clear();
      this.tokenHashToDeviceIds.clear();
      this.deviceGrantIndexes.clear();
      this.activeDeviceCount = 0;
      for (const record of loadedDevices.values()) {
        this.setRegistryDeviceRecord(record);
      }
      this.registryLoaded = true;
    })();
    this.registryLoadPromise = loadTask;
    try {
      await loadTask;
    } catch (error) {
      this.logStructured('error', 'Failed to load registry data', { error });
      throw error;
    } finally {
      if (this.registryLoadPromise === loadTask) {
        this.registryLoadPromise = null;
      }
    }
  }

  private async ensureEnrollmentCodesLoaded(): Promise<void> {
    if (this.enrollmentCodesLoaded) {
      return;
    }
    if (this.enrollmentCodesLoadPromise) {
      return this.enrollmentCodesLoadPromise;
    }
    const loadTask = (async () => {
      const enrollmentCodes = await this.state.storage.get<EnrollmentCodeRecord[]>(
        SESSION_CONSTANTS.STORAGE_KEYS.ENROLLMENT_CODES
      );
      if (enrollmentCodes) {
        this.enrollmentCodes = enrollmentCodes;
      }
      this.enrollmentCodesLoaded = true;
    })();
    this.enrollmentCodesLoadPromise = loadTask;
    try {
      await loadTask;
    } catch (error) {
      this.logStructured('error', 'Failed to load enrollment codes', { error });
      throw error;
    } finally {
      if (this.enrollmentCodesLoadPromise === loadTask) {
        this.enrollmentCodesLoadPromise = null;
      }
    }
  }

  /**
   * Load sessions from persistent storage
   */
  private async loadSessions(): Promise<void> {
    try {
      // 注册表 DO 不存储历史 sessions 列表；其他实例并发加载 sessions 与注册表，避免冷启动串行等待。
      const sessionLoad = this.isRegistryInstance()
        ? Promise.resolve<SessionInfo[] | null | undefined>(null)
        : this.state.storage.get<SessionInfo[]>(SESSION_CONSTANTS.STORAGE_KEYS.SESSIONS);
      const [sessionData] = await Promise.all([sessionLoad, this.ensureRegistryLoaded()]);
      if (sessionData) {
        sessionData.forEach(info => {
          if (!info) {
            return;
          }
          const deviceKey = info.deviceId ?? this.state.id.toString();
          const normalized = this.normalizeSessionInfo(deviceKey, info);
          this.sessionInfo.set(deviceKey, normalized);
        });
      }
    } catch (error) {
      this.logStructured('error', 'Failed to load session data', { error });
    }
  }

  /**
   * Save sessions to persistent storage
   *
   * H9: 单写合并。一次 storage.put 进行期间，新的落盘请求只标记 saveDirty，
   * 不再各自触发一次完整 put；落盘完成后若 dirty 则尾随一次补写。
   */
  private async saveSessions(): Promise<void> {
    if (this.saveInFlight) {
      this.saveDirty = true;
      return;
    }
    this.saveInFlight = true;
    try {
      const sessions = Array.from(this.sessionInfo.values()).map(info =>
        this.normalizeSessionInfo(info.deviceId ?? this.state.id.toString(), info)
      );
      await this.state.storage.put({
        [SESSION_CONSTANTS.STORAGE_KEYS.SESSIONS]: sessions,
      });
    } catch (error) {
      this.logStructured('error', 'Failed to save session data', { error });
    } finally {
      this.saveInFlight = false;
    }
    // 落盘期间到达的变更：尾随一次补写（仍受 in-flight 闸门保护）。
    if (this.saveDirty) {
      this.saveDirty = false;
      this.state.waitUntil(this.saveSessions());
    }
  }

  private async saveRegistryDevice(record: DeviceRegistryRecord): Promise<void> {
    await this.state.storage.put(this.registryDeviceStorageKey(record.deviceId), record);
  }

  private async deleteRegistryDevice(deviceId: string): Promise<void> {
    await this.state.storage.delete(this.registryDeviceStorageKey(deviceId));
  }

  private async saveEnrollmentCodes(): Promise<void> {
    await this.state.storage.put(
      SESSION_CONSTANTS.STORAGE_KEYS.ENROLLMENT_CODES,
      this.enrollmentCodes
    );
  }

  /**
   * Start cleanup timer (never starts when no legacy sessions exist, allowing DO hibernation)
   */
  private startCleanupTimer(): void {
    if (this.sessionInfo.size === 0) {
      this.stopCleanupTimer();
      return;
    }

    if (this.cleanupTimer) {
      clearInterval(this.cleanupTimer);
    }

    this.cleanupTimer = setInterval(() => {
      this.cleanupInactiveSessions();
    }, this.options.cleanupInterval);
    // Cloudflare Workers 无 unref，Node 测试运行时需要它让事件循环退出；可选调用兼容两者。
    (this.cleanupTimer as { unref?: () => void }).unref?.();
  }

  private clearAgentAbsenceTimer(): void {
    const hadPending =
      this.agentAbsenceTimer !== null ||
      this.agentAbsentSince !== null ||
      this.pendingAbsencePersisted;
    if (this.agentAbsenceTimer) {
      clearTimeout(this.agentAbsenceTimer);
      this.agentAbsenceTimer = null;
    }
    this.agentAbsentSince = null;
    if (!hadPending) {
      return;
    }
    this.pendingAbsencePersisted = false;
    const cleanup = async () => {
      try {
        await this.state.storage.delete('pending_agent_offline');
        if (typeof this.state.storage.deleteAlarm === 'function') {
          await this.state.storage.deleteAlarm();
        }
      } catch (error) {
        this.logStructured('warn', 'Failed to clear pending agent absence alarm', { error });
      }
    };
    this.state.waitUntil(cleanup());
  }

  private scheduleAgentAbsenceTimeout(deviceId: string, sessionId: string): void {
    if (this.agentAbsenceTimer) {
      clearTimeout(this.agentAbsenceTimer);
      this.agentAbsenceTimer = null;
    }
    const now = Date.now();
    this.agentAbsentSince = now;
    this.pendingAbsencePersisted = true;
    const hasAlarm = typeof this.state.storage.setAlarm === 'function';
    // 在真实 Cloudflare Hibernation 运行时仅使用 DO Alarm，避免 45s setTimeout 阻断休眠（9,000x 计费泄漏）与双唤醒。
    const useAlarmOnly = this.supportsWebSocketHibernation() && hasAlarm;
    const persistAlarm = async () => {
      try {
        await this.state.storage.put('pending_agent_offline', {
          deviceId,
          sessionId,
          absentAt: now,
        });
        if (hasAlarm) {
          await this.state.storage.setAlarm(now + this.options.agentAbsenceGraceMs);
        }
      } catch (error) {
        this.logStructured('warn', 'Failed to schedule agent absence alarm', { error });
      }
    };
    this.state.waitUntil(persistAlarm());

    if (!useAlarmOnly) {
      this.agentAbsenceTimer = setTimeout(() => {
        if (this.resolveActiveAgentSocket()) {
          this.clearAgentAbsenceTimer();
          return;
        }

        this.agentAbsenceTimer = null;
        this.agentAbsentSince = null;
        this.state.waitUntil(this.flushPendingOffline(deviceId, sessionId, false));
      }, this.options.agentAbsenceGraceMs);
      // 同上：可选调用 unref，避免 Node 测试进程被挂起。
      (this.agentAbsenceTimer as { unref?: () => void }).unref?.();
    }
  }

  private async flushPendingOffline(
    deviceId: string,
    sessionId: string,
    fromAlarm = false
  ): Promise<void> {
    if (this.resolveActiveAgentSocket()) {
      return;
    }
    this.pendingAbsencePersisted = false;
    this.agentAbsentSince = null;
    await this.state.storage.delete('pending_agent_offline');
    if (!fromAlarm && typeof this.state.storage.deleteAlarm === 'function') {
      await this.state.storage.deleteAlarm();
    }
    if (this.offlineNotifiedForSessionId !== sessionId) {
      this.offlineNotifiedForSessionId = sessionId;
      await this.syncRelayRegistryAgentOffline(deviceId, sessionId);
    }
  }

  async alarm(): Promise<void> {
    if (this.resolveActiveAgentSocket()) {
      this.pendingAbsencePersisted = false;
      this.agentAbsentSince = null;
      await this.state.storage.delete('pending_agent_offline');
      return;
    }
    const pending = await this.state.storage.get<{
      deviceId?: string;
      sessionId?: string;
    }>('pending_agent_offline');
    if (pending?.deviceId && pending.sessionId) {
      await this.flushPendingOffline(pending.deviceId, pending.sessionId, true);
    }
  }

  private isSocketOpen(ws: WebSocket): boolean {
    const readyState = (ws as { readyState?: number }).readyState;
    return readyState === undefined || readyState === 1;
  }

  private resolveActiveAgentSocket(): WebSocket | undefined {
    const cached = this.relaySockets.get('agent');
    if (cached) {
      if (this.isSocketOpen(cached)) {
        return cached;
      }
      this.relaySockets.delete('agent');
    }
    const hibernated = (
      this.state as DurableObjectState & { getWebSockets?: (tag?: string) => WebSocket[] }
    ).getWebSockets?.('agent');
    const restored = hibernated?.find(ws => this.isSocketOpen(ws));
    if (restored) {
      this.relaySockets.set('agent', restored);
      const attachment = (
        restored as WebSocket & { deserializeAttachment?: () => unknown }
      ).deserializeAttachment?.() as RelayRoomInfo | null | undefined;
      if (attachment?.sessionId) {
        this.relayRoomInfo = attachment;
      }
    }
    return restored;
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    if (!this.relaySockets.has('agent')) {
      this.relaySockets.set('agent', ws);
    }
    if (!this.relayRoomInfo) {
      const attachment = (
        ws as WebSocket & { deserializeAttachment?: () => unknown }
      ).deserializeAttachment?.() as RelayRoomInfo | null | undefined;
      if (attachment?.sessionId) {
        this.relayRoomInfo = attachment;
      }
    }
    const data = typeof message === 'string' ? message : TEXT_DECODER.decode(message);
    this.handleRelayMessage(ws, { data } as MessageEvent);
  }

  async webSocketClose(ws: WebSocket, code?: number, reason?: string): Promise<void> {
    // Cloudflare WebSocket Hibernation 要求在 webSocketClose 回调中回显 close 帧以完成双向关闭握手。
    const safeCode =
      typeof code === 'number' && (code === 1000 || (code >= 3000 && code <= 4999))
        ? code
        : 1000;
    try {
      ws.close(safeCode, reason ?? '');
    } catch {
      // Ignore already-closed sockets.
    }
    this.handleRelaySocketClosed(ws);
  }

  async webSocketError(ws: WebSocket, error: unknown): Promise<void> {
    this.logStructured('error', 'Relay agent WebSocket error', { error });
    try {
      ws.close(1011, 'WebSocket error');
    } catch {
      // Ignore already-closed sockets.
    }
    this.handleRelaySocketClosed(ws);
  }

  private handleRelaySocketClosed(ws: WebSocket): void {
    if (this.suppressedCloseSockets.has(ws)) {
      this.suppressedCloseSockets.delete(ws);
      return;
    }
    const active = this.resolveActiveAgentSocket();
    if (active && active !== ws) {
      return;
    }
    this.relaySockets.delete('agent');
    const attachment = (
      ws as WebSocket & { deserializeAttachment?: () => unknown }
    ).deserializeAttachment?.() as RelayRoomInfo | null | undefined;
    const roomInfo = this.relayRoomInfo ?? attachment ?? null;
    if (roomInfo?.deviceId && roomInfo.sessionId) {
      this.rejectPendingControlCommands(ErrorCode.AGENT_UNAVAILABLE, 'Agent disconnected.');
      this.scheduleAgentAbsenceTimeout(roomInfo.deviceId, roomInfo.sessionId);
    }
  }

  async addRelaySocket(
    sessionId: string,
    ws: WebSocket,
    metadata: {
      deviceId?: string;
      displayName?: string;
      agentIdentityPublicKey?: string;
      enrollmentCode?: string;
      pairingApproval?: string;
      registrationTimestamp?: number;
      registrationNonce?: string;
      registrationSignature?: string;
      hibernated?: boolean;
      requestId?: string;
    } = {}
  ): Promise<{ success: boolean; error?: string; code?: string; status?: number }> {
    const now = Date.now();
    const normalizedDeviceId = metadata.deviceId ? normalizeDeviceId(metadata.deviceId) : undefined;
    let hydratedGrants: ClientGrantRecord[] | undefined;
    if (normalizedDeviceId && metadata.agentIdentityPublicKey) {
      const registration = await this.syncRelayRegistryAgentOnline({
        deviceId: normalizedDeviceId,
        displayName: metadata.displayName,
        sessionId,
        agentIdentityPublicKey: metadata.agentIdentityPublicKey,
        enrollmentCode: metadata.enrollmentCode,
        pairingApproval: metadata.pairingApproval,
        registrationTimestamp: metadata.registrationTimestamp,
        registrationNonce: metadata.registrationNonce,
        registrationSignature: metadata.registrationSignature,
        lastSeen: now,
        requestId: metadata.requestId,
      });
      if (!registration.ok) {
        return {
          success: false,
          error: registration.error ?? registration.code ?? 'Agent registration rejected',
          code: registration.code,
          status: registration.status ?? 403,
        };
      }
      if (registration.grantsSynced) {
        hydratedGrants = registration.clientGrants ?? [];
      }
    }

    const existing = this.resolveActiveAgentSocket();
    if (existing && existing !== ws) {
      this.suppressedCloseSockets.add(existing);
      this.rejectPendingControlCommands(
        ErrorCode.AGENT_UNAVAILABLE,
        'Previous agent connection was replaced.'
      );
      try {
        existing.close(RELAY_CLOSE_CODES.AGENT_REPLACED, 'Previous agent connection replaced');
      } catch {
        // Ignore already-closed superseded sockets.
      }
    }

    this.clearAgentAbsenceTimer();
    this.offlineNotifiedForSessionId = null;

    this.relaySockets.set('agent', ws);
    this.relayRoomInfo = {
      ...(this.relayRoomInfo ?? { sessionId }),
      sessionId,
      ...(normalizedDeviceId ? { deviceId: normalizedDeviceId } : {}),
      ...(metadata.agentIdentityPublicKey
        ? { agentIdentityPublicKey: metadata.agentIdentityPublicKey }
        : {}),
    };
    if (normalizedDeviceId) {
      this.roomDeviceId = normalizedDeviceId;
    }

    if (hydratedGrants !== undefined) {
      const unchanged =
        this.roomGrantsSynced &&
        this.roomGrantsPersisted &&
        clientGrantListsEqual(this.roomClientGrants, hydratedGrants);
      this.lastSyncedSessionId = sessionId;
      this.setRoomClientGrants(hydratedGrants);
      if (!unchanged) {
        try {
          await this.persistRoomGrantsSnapshot();
        } catch (error) {
          this.logStructured('warn', 'Failed to persist room grants snapshot', { error });
        }
      }
    }

    // Per Cloudflare WebSocket Hibernation API contract, acceptWebSocket MUST run BEFORE serializeAttachment.
    if (metadata.hibernated) {
      const hibernatableState = this.state as DurableObjectState & {
        acceptWebSocket?: (socket: WebSocket, tags?: string[]) => void;
      };
      if (typeof hibernatableState.acceptWebSocket === 'function') {
        hibernatableState.acceptWebSocket(ws, ['agent']);
      }
    }

    const serializableWs = ws as WebSocket & { serializeAttachment?: (value: unknown) => void };
    if (typeof serializableWs.serializeAttachment === 'function') {
      serializableWs.serializeAttachment(this.relayRoomInfo);
    }

    if (!metadata.hibernated) {
      ws.addEventListener('message', event => {
        this.handleRelayMessage(ws, event);
      });

      ws.addEventListener('close', () => {
        this.handleRelaySocketClosed(ws);
      });

      ws.addEventListener('error', error => {
        this.logStructured('error', 'Relay agent WebSocket error', { error });
      });
    }

    return { success: true };
  }

  private stopCleanupTimer(): void {
    if (this.cleanupTimer) {
      clearInterval(this.cleanupTimer);
      this.cleanupTimer = null;
    }
  }

  /**
   * Cleanup inactive sessions (only writes storage when entries actually expire)
   */
  async cleanupInactiveSessions(): Promise<{ cleaned: number; remaining: number }> {
    if (this.sessionInfo.size === 0) {
      this.stopCleanupTimer();
      return { cleaned: 0, remaining: 0 };
    }

    const now = Date.now();
    const timeout = this.options.sessionTimeout;
    let cleanedCount = 0;

    for (const [deviceId, info] of this.sessionInfo) {
      const lastPing = info.lastPing ?? info.lastActivity ?? info.connectedAt ?? now;
      if (now - lastPing > timeout) {
        this.sessionInfo.delete(deviceId);
        cleanedCount++;
      }
    }

    if (cleanedCount > 0) {
      await this.saveSessions();
    }
    if (this.sessionInfo.size === 0) {
      this.stopCleanupTimer();
    }
    return {
      cleaned: cleanedCount,
      remaining: this.sessionInfo.size,
    };
  }

  private normalizeSessionInfo(deviceId: string, info: Partial<SessionInfo>): SessionInfo {
    const now = Date.now();
    const connectedAt = info.connectedAt ?? info.createdAt ?? now;
    const lastPing = info.lastPing ?? info.lastActivity ?? connectedAt;
    return {
      sessionId: info.sessionId ?? `${deviceId}-${connectedAt}`,
      deviceId: info.deviceId ?? deviceId,
      isActive: info.isActive ?? true,
      createdAt: info.createdAt ?? connectedAt,
      lastActivity: info.lastActivity ?? lastPing,
      connectedAt,
      lastPing,
      metadata: info.metadata,
    };
  }

  private getDeviceId(fallback?: string | null): string {
    return fallback ?? this.state.id.name ?? this.state.id.toString();
  }

  private parseOptionalNumber(value: string | null): number | undefined {
    const numeric = Number(value);
    return Number.isFinite(numeric) ? numeric : undefined;
  }

  private handleRelayMessage(ws: WebSocket, event: MessageEvent): void {
    if (typeof event.data !== 'string') {
      return;
    }

    let message: RelayTransportMessage | null = null;
    try {
      message = JSON.parse(event.data) as RelayTransportMessage;
    } catch {
      this.sendRelayError(ws, 'invalid_json', 'Relay transport messages must be JSON.');
      return;
    }

    if (message.type === 'ping') {
      ws.send(
        JSON.stringify({
          type: 'pong',
          id: message.id,
          sent_at: Date.now(),
        })
      );
      return;
    }

    if (message.type === 'grant_update') {
      this.state.waitUntil(this.applyClientGrantUpdate(message, ws));
      return;
    }

    if (message.type === 'control_result') {
      this.handleControlResult(message);
      return;
    }
  }

  private sendRelayError(ws: WebSocket, code: string, error: string): void {
    ws.send(
      JSON.stringify({
        type: 'error',
        code,
        error,
        sent_at: Date.now(),
      })
    );
  }

  private async applyClientGrantUpdate(message: RelayTransportMessage, ws: WebSocket): Promise<void> {
    if (!this.relayRoomInfo?.deviceId) {
      this.sendClientGrantUpdateAck(ws, {
        ok: false,
        code: 'agent_room_unavailable',
        error: 'Agent room metadata is unavailable.',
      });
      return;
    }

    const data = 'data' in message && typeof message.data === 'object' ? message.data : {};
    const state = data?.state === 'active' || data?.state === 'revoked' ? data.state : undefined;
    const grant = typeof data?.grant === 'object' ? (data.grant as Partial<ClientGrantRecord>) : undefined;
    if (!state || !grant?.grantId) {
      this.sendClientGrantUpdateAck(ws, {
        ok: false,
        code: 'invalid_grant_update',
        error: 'Client grant update is missing required fields.',
      });
      return;
    }

    const deviceId = this.relayRoomInfo.deviceId;
    const sessionId = this.relayRoomInfo.sessionId;
    const now = Date.now();
    const hasLocalGrants = await this.ensureRoomGrantsLoaded();

    if (hasLocalGrants && this.roomClientGrants) {
      const existing = this.roomGrantById?.get(grant.grantId);

      if (state === 'revoked') {
        // 1) 本地已处于 revoked 状态；或
        // 2) 本地已同步快照中不存在该授权（已被 Registry 7 天保留策略清理，或从未同步到 Registry，Mac 端保留 30 天会重复重放）。
        // 两种情况下 Registry DO 均为无副作用空操作，直接本地回 ACK，消除重连 grant_update 风暴（0 Registry RPC / 0 SQLite 写）。
        if ((!existing && !this.inFlightActiveGrantIds.has(grant.grantId)) || existing?.revokedAt !== undefined) {
          this.sendClientGrantUpdateAck(ws, {
            ok: true,
            grantId: grant.grantId,
            state: 'revoked',
          });
          return;
        }

        if (this.inFlightActiveGrantIds.has(grant.grantId)) {
          this.revokedWhileInFlightGrantIds.add(grant.grantId);
        }

        // 活跃授权被即时吊销：在等待 Registry RPC 前先同步更新 Room DO 本地快照并落盘（fail-closed，零吊销延迟）。
        if (existing && existing.revokedAt === undefined) {
          const revokedAt = typeof grant.revokedAt === 'number' ? grant.revokedAt : now;
          const nextGrants = pruneRetainedClientGrants(
            this.roomClientGrants.map(candidate =>
              candidate.grantId === grant.grantId
                ? { ...candidate, revokedAt, updatedAt: now }
                : candidate
            ),
            now
          );
          this.setRoomClientGrants(nextGrants);
          try {
            await this.persistRoomGrantsSnapshot();
          } catch (error) {
            this.logStructured('warn', 'Failed to persist revoked room grant', { error });
          }
        }

        const result = await this.syncRelayRegistryClientGrantUpdate({
          deviceId,
          sessionId,
          state,
          grant,
          lastSeen: now,
        });
        this.sendClientGrantUpdateAck(ws, result);
        return;
      }

      // state === 'active'
      const normalized = normalizeClientGrant(deviceId, grant, now);
      if (normalized && existing && clientGrantsEqual(existing, normalized)) {
        // 与本地已同步快照逐字段一致：跳过 Registry RPC 与 SQLite 写入，直接回 ACK。
        this.sendClientGrantUpdateAck(ws, {
          ok: true,
          grantId: normalized.grantId,
          state: 'active',
        });
        return;
      }

      this.inFlightActiveGrantIds.add(grant.grantId);
      let result: Awaited<ReturnType<SessionManagerDO['syncRelayRegistryClientGrantUpdate']>>;
      try {
        result = await this.syncRelayRegistryClientGrantUpdate({
          deviceId,
          sessionId,
          state,
          grant,
          lastSeen: now,
        });
      } finally {
        this.inFlightActiveGrantIds.delete(grant.grantId);
      }

      const wasRevokedInFlight = this.revokedWhileInFlightGrantIds.delete(grant.grantId);
      if (
        result.ok &&
        normalized &&
        !wasRevokedInFlight &&
        this.relayRoomInfo?.sessionId === sessionId &&
        this.roomGrantsSynced
      ) {
        const baseGrants = pruneRetainedClientGrants(this.roomClientGrants ?? [], now);
        const nextGrants = baseGrants
          .filter(candidate => candidate.grantId !== normalized.grantId)
          .concat(normalized);
        this.setRoomClientGrants(nextGrants);
        try {
          await this.persistRoomGrantsSnapshot();
        } catch (error) {
          this.logStructured('warn', 'Failed to persist active room grant', { error });
        }
      }
      this.sendClientGrantUpdateAck(ws, result);
      return;
    }

    const result = await this.syncRelayRegistryClientGrantUpdate({
      deviceId,
      sessionId,
      state,
      grant,
      lastSeen: now,
    });

    this.sendClientGrantUpdateAck(ws, result);
  }

  private handleControlResult(message: RelayTransportMessage): void {
    const data = 'data' in message && typeof message.data === 'object' ? message.data : {};
    const dispatchId = typeof data?.requestId === 'string' ? data.requestId : message.id;
    if (!dispatchId) {
      return;
    }

    const pending = this.pendingControlCommands.get(dispatchId);
    if (!pending) {
      return;
    }
    clearTimeout(pending.timer);
    this.pendingControlCommands.delete(dispatchId);

    const rawOk = data?.ok === true;
    const executedSuccessfully = data?.success !== false;
    const ok = rawOk && executedSuccessfully;
    const latencyMs = Date.now() - pending.dispatchedAt;
    const rawResultData =
      typeof data?.resultData === 'object' && data.resultData !== null
        ? (data.resultData as Record<string, unknown>)
        : typeof data?.data === 'object' && data.data !== null
          ? (data.data as Record<string, unknown>)
          : undefined;
    const body = {
      ok,
      request_id: pending.clientRequestId,
      command: typeof data?.command === 'string' ? data.command : pending.command,
      success: data?.success === true,
      message: typeof data?.message === 'string' ? data.message : undefined,
      ...(rawResultData ? { data: rawResultData } : {}),
      latency_ms: latencyMs,
      code:
        typeof data?.code === 'string'
          ? data.code
          : !ok
            ? 'command_execution_failed'
            : undefined,
      error:
        typeof data?.error === 'string'
          ? data.error
          : !ok && typeof data?.message === 'string'
            ? data.message
            : undefined,
      timestamp: Date.now(),
    };
    const status = ok ? 200 : controlFailureStatus(body.code);
    pending.resolve(this.jsonResponse(body, { status }));
  }

  private rejectPendingControlCommands(code: string, error: string): void {
    for (const pending of this.pendingControlCommands.values()) {
      clearTimeout(pending.timer);
      pending.resolve(
        this.controlError(
          code,
          error,
          controlFailureStatus(code),
          pending.clientRequestId,
          pending.command
        )
      );
    }
    this.pendingControlCommands.clear();
  }

  private sendClientGrantUpdateAck(
    ws: WebSocket,
    payload: {
      ok: boolean;
      grantId?: string;
      state?: 'active' | 'revoked';
      code?: string;
      error?: string;
    }
  ): void {
    ws.send(
      JSON.stringify({
        type: 'grant_update_ack',
        ok: payload.ok,
        grantId: payload.grantId,
        state: payload.state,
        code: payload.code,
        error: payload.error,
        sent_at: Date.now(),
      })
    );
  }

  private async syncRelayRegistryAgentOnline(payload: {
    deviceId: string;
    displayName?: string;
    sessionId: string;
    agentIdentityPublicKey: string;
    enrollmentCode?: string;
    pairingApproval?: string;
    registrationTimestamp?: number;
    registrationNonce?: string;
    registrationSignature?: string;
    lastSeen: number;
    requestId?: string;
  }): Promise<{
    ok: boolean;
    error?: string;
    code?: string;
    status?: number;
    grantsSynced?: boolean;
    clientGrants?: ClientGrantRecord[];
  }> {
    if (this.getDeviceId() === SESSION_CONSTANTS.REGISTRY_DO_NAME) {
      return { ok: true };
    }
    if (
      typeof this.env?.CICADA_SESSIONS?.idFromName !== 'function' ||
      typeof this.env?.CICADA_SESSIONS?.get !== 'function'
    ) {
      return { ok: true };
    }

    try {
      const registry = this.env.CICADA_SESSIONS.get(
        this.env.CICADA_SESSIONS.idFromName(SESSION_CONSTANTS.REGISTRY_DO_NAME)
      );
      const { requestId, ...bodyPayload } = payload;
      const headers: Record<string, string> = { 'Content-Type': 'application/json' };
      if (requestId) {
        headers['X-Request-ID'] = requestId;
      }
      const response = await registry.fetch(
        toDurableObjectRequest(new Request('http://registry/registry/agent-online', {
          method: 'POST',
          headers,
          body: JSON.stringify(bodyPayload),
        }))
      );
      const body = (await response.json()) as {
        ok?: boolean;
        error?: string;
        code?: string;
        device?: DeviceRegistryRecord;
      };
      if (!response.ok || body.ok === false) {
        return {
          ok: false,
          error: body.error,
          code: body.code,
          status: response.status,
        };
      }
      const hasDevicePayload = Boolean(body.device && typeof body.device === 'object');
      return {
        ok: true,
        ...(hasDevicePayload
          ? {
              grantsSynced: true,
              clientGrants: Array.isArray(body.device?.clientGrants)
                ? body.device.clientGrants
                : [],
            }
          : {}),
      };
    } catch (error) {
      this.logStructured('error', 'Failed to sync agent registry', { error });
      return {
        ok: false,
        error: 'Agent registry is temporarily unavailable.',
        code: 'agent_registry_sync_failed',
        status: 503,
      };
    }
  }

  private async syncRelayRegistryClientGrantUpdate(payload: {
    deviceId: string;
    sessionId: string;
    state: 'active' | 'revoked';
    grant: Partial<ClientGrantRecord>;
    lastSeen: number;
  }): Promise<{
    ok: boolean;
    grantId?: string;
    state?: 'active' | 'revoked';
    error?: string;
    code?: string;
  }> {
    if (this.getDeviceId() === SESSION_CONSTANTS.REGISTRY_DO_NAME) {
      return { ok: true, grantId: payload.grant.grantId, state: payload.state };
    }
    if (
      typeof this.env?.CICADA_SESSIONS?.idFromName !== 'function' ||
      typeof this.env?.CICADA_SESSIONS?.get !== 'function'
    ) {
      return { ok: true, grantId: payload.grant.grantId, state: payload.state };
    }

    try {
      const registry = this.env.CICADA_SESSIONS.get(
        this.env.CICADA_SESSIONS.idFromName(SESSION_CONSTANTS.REGISTRY_DO_NAME)
      );
      const response = await registry.fetch(
        toDurableObjectRequest(new Request('http://registry/registry/grant-update', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload),
        }))
      );
      const body = (await response.json()) as {
        ok?: boolean;
        grantId?: string;
        state?: 'active' | 'revoked';
        error?: string;
        code?: string;
      };
      if (!response.ok || body.ok === false) {
        return { ok: false, error: body.error, code: body.code };
      }
      return {
        ok: true,
        grantId: body.grantId ?? payload.grant.grantId,
        state: body.state ?? payload.state,
      };
    } catch (error) {
      return {
        ok: false,
        error: error instanceof Error ? error.message : 'Failed to sync client grant update',
        code: 'grant_update_sync_failed',
      };
    }
  }

  private async syncRelayRegistryAgentOffline(
    deviceId: string,
    sessionId?: string
  ): Promise<void> {
    if (this.getDeviceId() === SESSION_CONSTANTS.REGISTRY_DO_NAME) {
      return;
    }
    if (
      typeof this.env?.CICADA_SESSIONS?.idFromName !== 'function' ||
      typeof this.env?.CICADA_SESSIONS?.get !== 'function'
    ) {
      return;
    }
    const registry = this.env.CICADA_SESSIONS.get(
      this.env.CICADA_SESSIONS.idFromName(SESSION_CONSTANTS.REGISTRY_DO_NAME)
    );
    await registry.fetch(
      toDurableObjectRequest(new Request('http://registry/registry/agent-offline', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          deviceId,
          ...(sessionId ? { sessionId } : {}),
        }),
      }))
    );
  }

  private jsonResponse<T>(body: T, init?: ResponseInit): Response {
    return Response.json(body, init);
  }

  private createWebSocketResponse(webSocket: WebSocket): Response {
    try {
      return new Response(null, { status: 101, webSocket });
    } catch (error) {
      if (error instanceof RangeError || String(error).includes('init["status"]')) {
        return new Response(null, { status: 200 });
      }
      throw error;
    }
  }

  private async handleRoomControlCommand(request: Request): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    const payload = await readJsonObject(request);
    if (!payload) {
      return this.controlError(
        ErrorCode.INVALID_CONTROL_COMMAND,
        'Control command dispatch body must be a valid JSON object.',
        400
      );
    }
    const clientRequestId = typeof payload.requestId === 'string' ? payload.requestId : '';
    const targetDeviceId =
      typeof payload.deviceId === 'string' && payload.deviceId.trim()
        ? normalizeDeviceId(payload.deviceId)
        : '';
    const command = typeof payload.command === 'string' ? payload.command : '';
    const grantId = typeof payload.grantId === 'string' ? payload.grantId : '';
    const deadline =
      typeof payload.deadline === 'number' && Number.isFinite(payload.deadline)
        ? payload.deadline
        : undefined;
    const params =
      payload.params && typeof payload.params === 'object' && !Array.isArray(payload.params)
        ? (payload.params as Record<string, unknown>)
        : undefined;
    if (!clientRequestId || !command || !grantId) {
      return this.controlError(
        ErrorCode.INVALID_CONTROL_COMMAND,
        'Control command dispatch is missing required fields.',
        400,
        clientRequestId,
        command
      );
    }

    if (deadline !== undefined && deadline <= Date.now()) {
      return this.controlError(
        'request_deadline_exceeded',
        'Control request deadline has already expired.',
        408,
        clientRequestId,
        command
      );
    }

    if (
      targetDeviceId &&
      this.relayRoomInfo?.deviceId &&
      targetDeviceId !== this.relayRoomInfo.deviceId
    ) {
      return this.controlError(
        ErrorCode.AGENT_UNAVAILABLE,
        'Control command target does not match this agent room.',
        503,
        clientRequestId,
        command
      );
    }

    const agent = this.resolveActiveAgentSocket();
    if (!agent) {
      return this.controlError(
        ErrorCode.AGENT_UNAVAILABLE,
        'Agent is not online.',
        503,
        clientRequestId,
        command
      );
    }

    const response = await this.dispatchControlCommandToAgent(
      agent,
      clientRequestId,
      command,
      grantId,
      deadline,
      params
    );
    if (response.status !== 503 && (await this.ensureRoomGrantsLoaded())) {
      const headers = new Headers(response.headers);
      headers.set(ROOM_DIRECT_HEADER, '1');
      return new Response(response.body, {
        status: response.status,
        statusText: response.statusText,
        headers,
      });
    }
    return response;
  }

  private async handleRoomDirectControlCommand(request: Request): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    const token = extractCapabilityToken(request);
    if (!token) {
      return this.controlError(
        ErrorCode.INVALID_TOKEN,
        'Capability token is missing or malformed.',
        401
      );
    }

    const payload = await readJsonObject(request);
    if (!payload) {
      return this.controlError(
        ErrorCode.INVALID_CONTROL_COMMAND,
        'Control command body must be a valid JSON object.',
        400
      );
    }
    const {
      deviceId: rawDeviceId,
      command,
      requestId,
      deadline,
      params,
    } = parseControlCommandPayload(payload, `ctrl-${this.createRandomToken(12)}`);
    const deviceId = normalizeDeviceId(rawDeviceId);

    if (!deviceId || !command) {
      return this.controlError(
        ErrorCode.INVALID_CONTROL_COMMAND,
        'Control command requires device_id and command.',
        400,
        requestId,
        command
      );
    }

    const hasLocalGrants = await this.ensureRoomGrantsLoaded();
    const knownRoomDeviceId = this.relayRoomInfo?.deviceId ?? this.roomDeviceId;
    if (!hasLocalGrants || !this.roomGrantIndex || (knownRoomDeviceId && deviceId !== knownRoomDeviceId)) {
      return new Response(null, {
        status: 204,
        headers: { [REGISTRY_FALLBACK_HEADER]: '1' },
      });
    }

    const now = Date.now();
    const tokenHash = await this.sha256Base64Url(token);
    // 严格保持 401/403 鉴权优先级高于 503 agent_unavailable，与 Registry DO 语义完全一致。
    const auth = authorizeControlGrant(
      this.roomGrantIndex.get(tokenHash),
      tokenHash,
      command,
      now
    );
    if (!auth.ok) {
      return this.controlError(auth.code, auth.error, auth.status, requestId, command);
    }

    if (deadline !== undefined && deadline <= Date.now()) {
      return this.controlError(
        'request_deadline_exceeded',
        'Control request deadline has already expired.',
        408,
        requestId,
        command
      );
    }

    const agent = this.resolveActiveAgentSocket();
    if (!agent) {
      // 房间内已无存活 WebSocket：异步自愈 Registry 离线状态（不阻塞 503 返回，且按 session 去重）。
      const offlineSessionId = this.relayRoomInfo?.sessionId ?? this.lastSyncedSessionId;
      const dedupeKey = offlineSessionId ?? '__offline__';
      if (this.offlineNotifiedForSessionId !== dedupeKey) {
        this.offlineNotifiedForSessionId = dedupeKey;
        this.state.waitUntil(
          this.syncRelayRegistryAgentOffline(deviceId, offlineSessionId).catch(error => {
            this.logStructured('warn', 'Failed to self-heal registry offline state', { error });
          })
        );
      }
      return this.controlError(
        ErrorCode.AGENT_UNAVAILABLE,
        'Agent is not online.',
        503,
        requestId,
        command
      );
    }

    return await this.dispatchControlCommandToAgent(
      agent,
      requestId,
      command,
      auth.grant.grantId,
      deadline,
      params
    );
  }

  private async dispatchControlCommandToAgent(
    agent: WebSocket,
    clientRequestId: string,
    command: string,
    grantId: string,
    deadline?: number,
    params?: Record<string, unknown>
  ): Promise<Response> {
    const timeoutMs =
      deadline !== undefined
        ? Math.min(this.options.controlCommandTimeoutMs, Math.max(100, deadline - Date.now()))
        : this.options.controlCommandTimeoutMs;
    const dispatchId = this.createControlDispatchId();
    return await new Promise<Response>(resolve => {
      const timer = setTimeout(() => {
        this.pendingControlCommands.delete(dispatchId);
        resolve(
          this.controlError(
            ErrorCode.COMMAND_TIMEOUT,
            'Agent did not return a control result before timeout.',
            504,
            clientRequestId,
            command
          )
        );
      }, timeoutMs);
      (timer as { unref?: () => void }).unref?.();
      this.pendingControlCommands.set(dispatchId, {
        resolve,
        timer,
        clientRequestId,
        command,
        dispatchedAt: Date.now(),
      });

      try {
        agent.send(
          JSON.stringify({
            type: 'control_command',
            id: dispatchId,
            sent_at: Date.now(),
            data: {
              requestId: dispatchId,
              grantId,
              command,
              ...(params ? { params } : {}),
            },
          })
        );
      } catch {
        clearTimeout(timer);
        this.pendingControlCommands.delete(dispatchId);
        resolve(
          this.controlError(
            ErrorCode.AGENT_UNAVAILABLE,
            'Failed to send control command to agent.',
            503,
            clientRequestId,
            command
          )
        );
      }
    });
  }

  private async handleRegistryAgentOnline(request: Request, requestId: string): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    const payload = (await request.json()) as {
      deviceId?: string;
      sessionId?: string;
      agentIdentityPublicKey?: string;
      enrollmentCode?: string;
      pairingApproval?: string;
      registrationTimestamp?: number;
      registrationNonce?: string;
      registrationSignature?: string;
      lastSeen?: number;
    };

    const rawDeviceId =
      typeof payload.deviceId === 'string' && payload.deviceId.trim()
        ? normalizeDeviceId(payload.deviceId)
        : undefined;
    if (!rawDeviceId || !payload.sessionId || !payload.agentIdentityPublicKey) {
      return this.jsonResponse(
        {
          ok: false,
          error: 'Agent online registration requires deviceId, sessionId, and identity key.',
          code: 'invalid_agent_registration',
        },
        { status: 400 }
      );
    }
    payload.deviceId = rawDeviceId;

    const existing = this.registryDevices.get(payload.deviceId);
    if (existing?.agentIdentityPublicKey && existing.agentIdentityPublicKey !== payload.agentIdentityPublicKey) {
      return this.agentIdentityMismatchResponse();
    }
    // 已绑定设备仍只认原公钥。受管部署可关闭自助登记，继续使用原有的 CLI 登记流程。
    const pairing = this.env.CICADA_PAIRED_ENROLLMENT === 'true' && !payload.enrollmentCode
      ? payload.pairingApproval
      : undefined;
    if (!existing?.agentIdentityPublicKey && !payload.enrollmentCode && !pairing) {
      return this.rejectEnrollment('agent_enrollment_code_required', requestId);
    }

    const now = Date.now();
    if (
      !payload.registrationTimestamp ||
      !payload.registrationNonce ||
      !payload.registrationSignature
    ) {
      return this.jsonResponse(
        {
          ok: false,
          error: 'Agent registration signature is required.',
          code: 'agent_registration_signature_required',
        },
        { status: 401 }
      );
    }
    if (
      Math.abs(now - Number(payload.registrationTimestamp)) >
      SESSION_CONSTANTS.AGENT_REGISTRATION_SKEW
    ) {
      return this.jsonResponse(
        {
          ok: false,
          error: 'Agent registration request expired.',
          code: 'agent_registration_expired',
        },
        { status: 401 }
      );
    }
    this.pruneUsedRegistrationNonces(now);
    const nonceKey = `${payload.deviceId}|agent|${payload.registrationNonce}`;
    if (this.hasActiveRegistrationNonce(nonceKey, now)) {
      return this.registrationReplayResponse(requestId);
    }
    // 带注册码时签名内容是 v2（含注册码），否则是 v1；已绑定设备不带码时与原流程一致。
    const transcript = this.buildAgentRegistrationTranscript({
      deviceId: payload.deviceId,
      sessionId: payload.sessionId,
      agentIdentityPublicKey: payload.agentIdentityPublicKey,
      timestamp: Number(payload.registrationTimestamp),
      nonce: payload.registrationNonce,
      enrollmentCode: payload.enrollmentCode,
    });
    // 已绑定时这就是绑定的那把公钥；未绑定时用它验签，证明登记方持有对应私钥。
    const signatureValid = await this.verifyEd25519Signature(
      payload.agentIdentityPublicKey,
      transcript,
      payload.registrationSignature
    );
    if (!signatureValid) {
      return this.jsonResponse(
        {
          ok: false,
          error: 'Agent registration signature is invalid.',
          code: 'invalid_agent_registration_signature',
        },
        { status: 403 }
      );
    }
    // Mac 对本次握手和配对有效期签名。声明只允许登记，控制权限仍由 grant_update 单独同步。
    const selfEnrolling = !existing?.agentIdentityPublicKey && !!pairing;
    if (
      selfEnrolling &&
      !(await this.verifyPairingApproval(
        payload.agentIdentityPublicKey,
        payload.registrationSignature,
        pairing,
        now
      ))
    ) {
      return this.jsonResponse(
        { ok: false, error: 'Invalid or expired pairing approval.', code: 'invalid_pairing_approval' },
        { status: 403 }
      );
    }
    const codeHash = payload.enrollmentCode
      ? await this.sha256Base64Url(payload.enrollmentCode)
      : undefined;
    if (codeHash) {
      await this.ensureEnrollmentCodesLoaded();
    }

    // 验签期间可能有同一请求并发到达，登记前再核对一次。
    if (this.hasActiveRegistrationNonce(nonceKey, now)) {
      return this.registrationReplayResponse(requestId);
    }
    // 过期锚定到所声明时间戳的最晚可接受时间，防止未来时间戳在条目过期后重放。
    this.recordUsedRegistrationNonce(
      nonceKey,
      Number(payload.registrationTimestamp) + SESSION_CONSTANTS.AGENT_REGISTRATION_SKEW,
      now
    );
    const current = this.registryDevices.get(payload.deviceId);
    if (
      current?.agentIdentityPublicKey &&
      current.agentIdentityPublicKey !== payload.agentIdentityPublicKey
    ) {
      return this.agentIdentityMismatchResponse();
    }
    // 已绑定到同一把公钥的设备带码重试（比如没收到上次成功的响应）时不再核销注册码。
    const enrolling = !current?.agentIdentityPublicKey;
    if (enrolling && !selfEnrolling) {
      const failure = codeHash
        ? this.claimEnrollmentCode(codeHash, now)
        : 'agent_enrollment_code_required';
      if (failure) {
        return this.rejectEnrollment(failure, requestId);
      }
    }

    const trimmedDisplayName =
      typeof (payload as { displayName?: unknown }).displayName === 'string'
        ? (payload as { displayName: string }).displayName.trim().slice(0, 80) || undefined
        : undefined;
    const record: DeviceRegistryRecord = {
      ...(current ?? {
        deviceId: payload.deviceId,
        lastSeen: payload.lastSeen ?? now,
        connected: false,
      }),
      deviceId: payload.deviceId,
      ...(trimmedDisplayName ? { displayName: trimmedDisplayName } : {}),
      connected: true,
      liveSessionId: payload.sessionId,
      sessionId: payload.sessionId,
      agentIdentityPublicKey: payload.agentIdentityPublicKey,
      connectedAt: current?.connected ? (current.connectedAt ?? now) : now,
      lastPing: now,
      lastSeen: payload.lastSeen ?? now,
    };

    this.setRegistryDeviceRecord(record);
    if (enrolling && !selfEnrolling) {
      // 绑定和注册码作废放在同一次 put 里写入，不会只落一半。
      await this.state.storage.put({
        [this.registryDeviceStorageKey(payload.deviceId)]: record,
        [SESSION_CONSTANTS.STORAGE_KEYS.ENROLLMENT_CODES]: this.enrollmentCodes,
      });
    } else {
      await this.saveRegistryDevice(record);
    }
    if (enrolling) {
      this.logStructured('info', 'Agent enrolled', {
        request_id: requestId,
        security_event: 'agent_enrolled',
        enrollment_method: selfEnrolling ? 'pairing' : 'code',
        do_operation: 'registry_agent_online',
      });
    }

    return this.jsonResponse({
      ok: true,
      success: true,
      device: record,
    });
  }

  private registrationReplayResponse(requestId: string): Response {
    this.logStructured('warn', 'Agent registration replay rejected', {
      request_id: requestId,
      security_event: 'agent_registration_replayed',
      status: 409,
      do_operation: 'registry_agent_online',
    });
    return this.jsonResponse(
      {
        ok: false,
        error: 'Agent registration request was already used.',
        code: 'agent_registration_replayed',
      },
      { status: 409 }
    );
  }

  private agentIdentityMismatchResponse(): Response {
    return this.jsonResponse(
      {
        ok: false,
        error: 'Agent identity key does not match first-seen binding.',
        code: 'agent_identity_mismatch',
      },
      { status: 403 }
    );
  }

  /** 核对注册码并作废（只改内存，由调用方落盘）；失败时返回具体的错误码。 */
  private claimEnrollmentCode(codeHash: string, now: number): EnrollmentCodeFailure | null {
    // 与快捷指令令牌一致：逐条用恒定时间比较哈希。
    const record = this.enrollmentCodes.find(candidate =>
      constantTimeStringEqual(candidate.codeHash, codeHash)
    );
    if (!record) {
      return 'agent_enrollment_code_invalid';
    }
    if (record.usedAt) {
      return 'agent_enrollment_code_used';
    }
    if (now >= record.expiresAt) {
      return 'agent_enrollment_code_expired';
    }
    record.usedAt = now;
    return null;
  }

  private rejectEnrollment(failure: EnrollmentCodeFailure, requestId: string): Response {
    const { status, error } = ENROLLMENT_CODE_FAILURES[failure];
    // 只记录无效、过期或已用的注册码尝试，日志里不放注册码和 deviceId。
    if (failure !== 'agent_enrollment_code_required') {
      this.logStructured('warn', 'Agent enrollment rejected', {
        request_id: requestId,
        security_event: 'agent_enrollment_rejected',
        reason: failure,
        status,
        do_operation: 'registry_agent_online',
      });
    }
    return this.jsonResponse({ ok: false, error, code: failure }, { status });
  }

  private async handleRegistryAgentOffline(request: Request): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    const payload = (await request.json()) as { deviceId?: unknown; sessionId?: string };
    const normalizedOfflineId =
      typeof payload.deviceId === 'string' && payload.deviceId.trim()
        ? normalizeDeviceId(payload.deviceId)
        : '';
    if (!normalizedOfflineId) {
      return this.jsonResponse({ ok: false, error: 'Missing deviceId' }, { status: 400 });
    }

    const record = this.registryDevices.get(normalizedOfflineId);
    if (record && record.connected && (!payload.sessionId || record.liveSessionId === payload.sessionId)) {
      const updatedRecord: DeviceRegistryRecord = {
        ...record,
        connected: false,
        lastSeen: Date.now(),
      };
      this.setRegistryDeviceRecord(updatedRecord);
      await this.saveRegistryDevice(updatedRecord);
    }

    return this.jsonResponse({ ok: true, success: true });
  }

  private async handleRegistryClientGrantUpdate(request: Request): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    const payload = (await request.json()) as {
      deviceId?: unknown;
      sessionId?: string;
      state?: 'active' | 'revoked';
      grant?: Partial<ClientGrantRecord>;
      lastSeen?: number;
    };

    const normalizedGrantDeviceId =
      typeof payload.deviceId === 'string' && payload.deviceId.trim()
        ? normalizeDeviceId(payload.deviceId)
        : '';
    if (!normalizedGrantDeviceId || !payload.sessionId || !payload.grant?.grantId) {
      return this.jsonResponse(
        {
          ok: false,
          error: 'Client grant update is missing required fields.',
          code: 'invalid_grant_update',
        },
        { status: 400 }
      );
    }
    payload.deviceId = normalizedGrantDeviceId;

    const now = Date.now();
    const record = this.registryDevices.get(normalizedGrantDeviceId);
    if (!record?.connected || record.liveSessionId !== payload.sessionId) {
      return this.jsonResponse(
        {
          ok: false,
          error: 'Client grant target is not online.',
          code: 'device_unavailable',
        },
        { status: 404 }
      );
    }

    const rawGrants = record.clientGrants ?? [];
    const grants = pruneRetainedClientGrants(rawGrants, now);
    const pruned = grants.length !== rawGrants.length;

    if (payload.state === 'revoked') {
      const revokedId = payload.grant.grantId;
      const existing = grants.find(grant => grant.grantId === revokedId);
      if (!existing || existing.revokedAt !== undefined) {
        if (pruned) {
          const updatedRecord: DeviceRegistryRecord = {
            ...record,
            clientGrants: grants,
            lastPing: now,
            lastSeen: payload.lastSeen ?? now,
          };
          this.setRegistryDeviceRecord(updatedRecord);
          await this.saveRegistryDevice(updatedRecord);
        }
        return this.jsonResponse({
          ok: true,
          success: true,
          grantId: revokedId,
          state: 'revoked',
        });
      }
      const revokedAt = payload.grant.revokedAt ?? now;
      const updated = grants.map(grant =>
        grant.grantId === revokedId
          ? { ...grant, revokedAt, updatedAt: now }
          : grant
      );
      const updatedRecord: DeviceRegistryRecord = {
        ...record,
        clientGrants: updated,
        lastPing: now,
        lastSeen: payload.lastSeen ?? now,
      };
      this.setRegistryDeviceRecord(updatedRecord);
      await this.saveRegistryDevice(updatedRecord);
      return this.jsonResponse({
        ok: true,
        success: true,
        grantId: revokedId,
        state: 'revoked',
      });
    }

    const grant = normalizeClientGrant(normalizedGrantDeviceId, payload.grant, now);
    if (!grant) {
      return this.jsonResponse(
        {
          ok: false,
          error: 'Client grant update contains invalid grant metadata.',
          code: 'invalid_grant_update',
        },
        { status: 400 }
      );
    }

    const existing = grants.find(candidate => candidate.grantId === grant.grantId);
    if (existing && clientGrantsEqual(existing, grant) && !pruned) {
      return this.jsonResponse({
        ok: true,
        success: true,
        grantId: grant.grantId,
        state: 'active',
      });
    }

    const nextGrants = grants
      .filter(candidate => candidate.grantId !== grant.grantId)
      .concat(grant);
    const updatedRecord: DeviceRegistryRecord = {
      ...record,
      clientGrants: nextGrants,
      lastPing: now,
      lastSeen: payload.lastSeen ?? now,
    };
    this.setRegistryDeviceRecord(updatedRecord);
    await this.saveRegistryDevice(updatedRecord);

    return this.jsonResponse({
      ok: true,
      success: true,
      grantId: grant.grantId,
      state: 'active',
    });
  }

  private async handleControlCommand(request: Request, traceRequestId?: string): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    const token = extractCapabilityToken(request);
    if (!token) {
      return this.controlError(
        ErrorCode.INVALID_TOKEN,
        'Capability token is missing or malformed.',
        401
      );
    }

    const payload = await readJsonObject(request);
    if (!payload) {
      return this.controlError(
        ErrorCode.INVALID_CONTROL_COMMAND,
        'Control command body must be a valid JSON object.',
        400
      );
    }
    const {
      deviceId: rawDeviceId,
      command,
      requestId,
      deadline,
      params,
    } = parseControlCommandPayload(payload, () => `ctrl-${this.createRandomToken(12)}`);
    const deviceId = normalizeDeviceId(rawDeviceId);

    if (!deviceId || !command) {
      return this.controlError(
        ErrorCode.INVALID_CONTROL_COMMAND,
        'Control command requires device_id and command.',
        400,
        requestId,
        command
      );
    }

    const now = Date.now();
    const tokenHash = await this.sha256Base64Url(token);
    const record = this.registryDevices.get(deviceId);
    if (!record) {
      return this.controlError(
        ErrorCode.INVALID_TOKEN,
        'Capability token is invalid.',
        401,
        requestId,
        command
      );
    }
    const indexedCandidates = this.deviceGrantIndexes.get(deviceId)?.get(tokenHash);
    const auth = authorizeControlGrant(indexedCandidates, tokenHash, command, now);
    if (!auth.ok) {
      return this.controlError(
        auth.code,
        auth.error,
        auth.status,
        requestId,
        command
      );
    }
    const grant = auth.grant;
    if (!record.connected || !record.liveSessionId) {
      return this.controlError(
        ErrorCode.AGENT_UNAVAILABLE,
        'Agent is not online.',
        503,
        requestId,
        command
      );
    }
    if (
      typeof this.env?.CICADA_SESSIONS?.idFromName !== 'function' ||
      typeof this.env?.CICADA_SESSIONS?.get !== 'function'
    ) {
      return this.controlError(
        ErrorCode.AGENT_UNAVAILABLE,
        'Agent routing is unavailable.',
        503,
        requestId,
        command
      );
    }

    // 与 SessionController 保持一致：按稳定 deviceId 路由到设备唯一房间 DO。
    const sessionRoom = this.env.CICADA_SESSIONS.get(
      this.env.CICADA_SESSIONS.idFromName(deviceId)
    );
    const roomHeaders: Record<string, string> = { 'Content-Type': 'application/json' };
    if (traceRequestId) {
      roomHeaders['X-Request-ID'] = traceRequestId;
    }
    const response = await sessionRoom.fetch(
      toDurableObjectRequest(new Request('http://session/control/command', {
        method: 'POST',
        headers: roomHeaders,
        body: JSON.stringify({
          requestId,
          deviceId,
          grantId: grant.grantId,
          command,
          ...(deadline !== undefined ? { deadline } : {}),
          ...(params ? { params } : {}),
        }),
      }))
    );
    // 若房间 DO 回报 503（Agent 实际已离线），立即自愈注册表中的「幽灵在线」状态。
    if (response.status === 503) {
      const latest = this.registryDevices.get(deviceId);
      if (latest?.connected && latest.liveSessionId === record.liveSessionId) {
        const updatedRecord: DeviceRegistryRecord = {
          ...latest,
          connected: false,
          lastSeen: Date.now(),
        };
        this.setRegistryDeviceRecord(updatedRecord);
        await this.saveRegistryDevice(updatedRecord);
      }
    }
    return copyDurableObjectResponse(response);
  }

  private async sha256Base64Url(value: string): Promise<string> {
    const digest = await crypto.subtle.digest('SHA-256', TEXT_ENCODER.encode(value));
    return this.base64UrlEncode(new Uint8Array(digest));
  }

  private controlError(
    code: string,
    error: string,
    status: number,
    requestId = '',
    command = ''
  ): Response {
    return controlErrorResponse(code, error, status, Date.now(), requestId, command);
  }

  private hasActiveRegistrationNonce(nonceKey: string, now: number): boolean {
    const expiresAt = this.usedRegistrationNonces.get(nonceKey);
    if (expiresAt === undefined) {
      return false;
    }
    if (now > expiresAt) {
      this.usedRegistrationNonces.delete(nonceKey);
      return false;
    }
    return true;
  }

  private recordUsedRegistrationNonce(nonceKey: string, expiresAt: number, now: number): void {
    const maxNonces = this.options.maxUsedRegistrationNonces;
    if (this.usedRegistrationNonces.size >= maxNonces) {
      this.pruneUsedRegistrationNonces(now);
      // 若仍在清理节流窗口内或全部未过期，按插入顺序 O(1) 淘汰最老条目以防重连风暴 OOM。
      while (this.usedRegistrationNonces.size >= maxNonces) {
        const oldestKey = this.usedRegistrationNonces.keys().next().value;
        if (oldestKey === undefined) {
          break;
        }
        this.usedRegistrationNonces.delete(oldestKey);
      }
    }
    this.usedRegistrationNonces.set(nonceKey, expiresAt);
  }

  private pruneUsedRegistrationNonces(now: number): void {
    if (this.usedRegistrationNonces.size === 0) {
      return;
    }
    if (now < this.lastNoncePruneAt) {
      this.lastNoncePruneAt = now;
      return;
    }
    if (
      this.lastNoncePruneAt !== 0 &&
      now - this.lastNoncePruneAt < this.options.noncePruneIntervalMs
    ) {
      return;
    }
    this.lastNoncePruneAt = now;
    for (const [nonce, expiresAt] of this.usedRegistrationNonces.entries()) {
      if (now > expiresAt) {
        this.usedRegistrationNonces.delete(nonce);
      }
    }
  }

  private createControlDispatchId(): string {
    let dispatchId = '';
    do {
      dispatchId = `ctrl-${this.createRandomToken(12)}`;
    } while (this.pendingControlCommands.has(dispatchId));
    return dispatchId;
  }

  private createRandomToken(length: number): string {
    const bytes = new Uint8Array(length);
    crypto.getRandomValues(bytes);
    return this.base64UrlEncode(bytes);
  }

  private base64UrlEncode(bytes: Uint8Array): string {
    let binary = '';
    for (let i = 0; i < bytes.length; i++) {
      binary += String.fromCharCode(bytes[i]!);
    }
    const base64 = globalThis.btoa(binary);
    return base64.replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/g, '');
  }

  private buildAgentRegistrationTranscript(payload: {
    deviceId: string;
    sessionId: string;
    agentIdentityPublicKey: string;
    timestamp: number;
    nonce: string;
    enrollmentCode?: string;
  }): Uint8Array {
    const fields = [
      payload.deviceId,
      payload.sessionId,
      payload.agentIdentityPublicKey,
      String(payload.timestamp),
      payload.nonce,
    ];
    // 带注册码的首次登记用 v2：版本标签不同，v1 和 v2 的签名不能互相顶替。
    return this.buildLengthPrefixedTranscript(
      payload.enrollmentCode
        ? ['cicada-agent-registration-v2', ...fields, payload.enrollmentCode]
        : ['cicada-agent-registration-v1', ...fields]
    );
  }

  private async verifyPairingApproval(
    publicKey: string,
    registrationSignature: string,
    approval: string,
    now: number
  ): Promise<boolean> {
    const parts = /^(grant-[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12})\.(\d{13})\.([A-Za-z0-9+/]{86}==)$/.exec(approval);
    if (!parts) {
      return false;
    }
    const [, grantId, expiry, signature] = parts;
    // 与 Mac 的 ClientGrantStore.maxTtlMs 一致。
    if (Number(expiry) <= now || Number(expiry) > now + 180 * 24 * 60 * 60 * 1000) {
      return false;
    }
    return this.verifyEd25519Signature(
      publicKey,
      this.buildLengthPrefixedTranscript(['cicada-agent-pairing-v1', registrationSignature, grantId, expiry]),
      signature
    );
  }

  private buildLengthPrefixedTranscript(fields: string[]): Uint8Array {
    const chunks: Uint8Array[] = [];
    let totalLength = 0;
    for (const field of fields) {
      const data = TEXT_ENCODER.encode(field);
      const length = new Uint8Array(4);
      new DataView(length.buffer).setUint32(0, data.byteLength, false);
      chunks.push(length, data);
      totalLength += length.byteLength + data.byteLength;
    }

    const transcript = new Uint8Array(totalLength);
    let offset = 0;
    for (const chunk of chunks) {
      transcript.set(chunk, offset);
      offset += chunk.byteLength;
    }
    return transcript;
  }

  private async verifyEd25519Signature(
    publicKeyBase64: string,
    transcript: Uint8Array,
    signatureBase64: string
  ): Promise<boolean> {
    try {
      const key = await crypto.subtle.importKey(
        'raw',
        this.base64Decode(publicKeyBase64),
        { name: 'Ed25519' } as AlgorithmIdentifier,
        false,
        ['verify']
      );
      return await crypto.subtle.verify(
        { name: 'Ed25519' } as AlgorithmIdentifier,
        key,
        this.base64Decode(signatureBase64),
        this.toArrayBuffer(transcript)
      );
    } catch {
      return false;
    }
  }

  private toArrayBuffer(bytes: Uint8Array): ArrayBuffer {
    const copy = new ArrayBuffer(bytes.byteLength);
    new Uint8Array(copy).set(bytes);
    return copy;
  }

  private base64Decode(value: string): ArrayBuffer {
    const binary = globalThis.atob(value);
    const bytes = Uint8Array.from(binary, char => char.charCodeAt(0));
    const copy = new ArrayBuffer(bytes.byteLength);
    new Uint8Array(copy).set(bytes);
    return copy;
  }

  /// 运维解绑：删除设备的身份绑定，之后设备可以用新密钥重新登记。
  /// worker 侧已校验管理员令牌；DO 不对公网暴露，无需二次鉴权。
  private async handleRegistryAdminResetDevice(request: Request, requestId?: string): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    let payload: { deviceId?: string };
    try {
      payload = (await request.json()) as { deviceId?: string };
    } catch {
      return this.jsonResponse(
        { ok: false, error: 'Request body must be JSON', code: 'invalid_body' },
        { status: 400 }
      );
    }
    const normalizedId = typeof payload.deviceId === 'string' ? normalizeDeviceId(payload.deviceId) : '';
    if (!normalizedId || !isValidDeviceId(normalizedId)) {
      return this.jsonResponse(
        { ok: false, error: 'Valid deviceId is required.', code: 'invalid_device_id' },
        { status: 400 }
      );
    }

    const existed = this.deleteRegistryDeviceRecord(normalizedId);
    if (existed) {
      await this.deleteRegistryDevice(normalizedId);
    }

    // 同步断开目标设备房间 DO 中可能仍存活的 WebSocket 连接，避免旧会话在重置后继续保留控制通路。
    if (
      typeof this.env?.CICADA_SESSIONS?.idFromName === 'function' &&
      typeof this.env?.CICADA_SESSIONS?.get === 'function'
    ) {
      try {
        const room = this.env.CICADA_SESSIONS.get(
          this.env.CICADA_SESSIONS.idFromName(normalizedId)
        );
        const disconnectHeaders: Record<string, string> = { 'Content-Type': 'application/json' };
        if (requestId) {
          disconnectHeaders['X-Request-ID'] = requestId;
        }
        await room.fetch(
          toDurableObjectRequest(
            new Request('http://session/room/disconnect', {
              method: 'POST',
              headers: disconnectHeaders,
              body: JSON.stringify({
                deviceId: normalizedId,
                reason: 'Device reset by administrator',
                clearGrants: true,
              }),
            })
          )
        );
      } catch (error) {
        this.logStructured('warn', 'Failed to disconnect room during admin device reset', {
          error,
          request_id: requestId,
          do_operation: 'registry_admin_reset_device',
        });
      }
    }

    return this.jsonResponse({ ok: true, deviceId: normalizedId, existed });
  }

  private async handleRoomDisconnect(request: Request): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    const payload = (await readJsonObject(request)) ?? {};
    const reason =
      typeof payload.reason === 'string' && payload.reason.trim()
        ? payload.reason.trim()
        : 'Session disconnected by administrator';
    const active = this.resolveActiveAgentSocket();
    this.clearAgentAbsenceTimer();
    this.rejectPendingControlCommands(ErrorCode.AGENT_UNAVAILABLE, reason);
    this.relaySockets.delete('agent');
    this.relayRoomInfo = null;
    if (payload.clearGrants === true) {
      this.clearRoomClientGrants();
      await this.state.storage.delete(ROOM_GRANTS_STORAGE_KEY);
    }

    let disconnected = false;
    if (active) {
      this.suppressedCloseSockets.add(active);
      try {
        active.close(RELAY_CLOSE_CODES.AGENT_REPLACED, reason);
        disconnected = true;
      } catch {
        // Ignore already-closed sockets.
      }
    }

    return this.jsonResponse({ ok: true, disconnected });
  }

  /// 签发一次性注册码：注册表只存哈希，明文只在这次响应里返回。
  /// 与 admin-reset-device 相同，管理员令牌已在 worker 侧校验。
  private async handleRegistryAdminEnrollmentCode(request: Request): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    await this.ensureEnrollmentCodesLoaded();
    const now = Date.now();
    const expiresAt = now + SESSION_CONSTANTS.ENROLLMENT_CODE_TTL_MS;
    const enrollmentCode = `cicada_enroll_${this.createRandomToken(16)}`;
    const codeHash = await this.sha256Base64Url(enrollmentCode);
    this.enrollmentCodes.push({ codeHash, createdAt: now, expiresAt });
    this.pruneEnrollmentCodes(now);
    await this.saveEnrollmentCodes();
    return this.jsonResponse({ ok: true, enrollmentCode, expiresAt }, { status: 201 });
  }

  /** 删掉过期超过保留期的记录，并且只留最新的若干条，控制注册表存储大小。 */
  private pruneEnrollmentCodes(now: number): void {
    this.enrollmentCodes = this.enrollmentCodes
      .filter(record => now <= record.expiresAt + SESSION_CONSTANTS.ENROLLMENT_CODE_RETENTION_MS)
      .slice(-SESSION_CONSTANTS.MAX_ENROLLMENT_CODES);
  }

  private toPublicDeviceSummary(device: DeviceRegistryRecord, now: number) {
    return {
      deviceId: device.deviceId,
      ...(device.displayName ? { displayName: device.displayName } : {}),
      connected: device.connected,
      connectedAt: device.connectedAt,
      lastPing: device.lastPing ?? device.lastSeen,
      uptime: device.connected && device.connectedAt ? now - device.connectedAt : undefined,
    };
  }

  private handleRegistryDevice(request: Request, url: URL): Response {
    if (request.method !== 'GET') {
      return methodNotAllowed(['GET']);
    }

    const rawDeviceId = url.searchParams.get('device_id');
    const deviceId = rawDeviceId?.trim() ? normalizeDeviceId(rawDeviceId) : '';
    if (!deviceId) {
      return this.jsonResponse(
        {
          ok: false,
          success: false,
          code: 'invalid_device_id',
          error: 'device_id query parameter is required.',
        },
        { status: 400 }
      );
    }

    const device = this.registryDevices.get(deviceId);
    if (!device) {
      return this.jsonResponse({
        success: true,
        found: false,
        device: {
          deviceId,
          connected: false,
        },
      });
    }

    return this.jsonResponse({
      success: true,
      found: true,
      device: this.toPublicDeviceSummary(device, Date.now()),
    });
  }

  private handleRegistryDevices(request: Request): Response {
    if (request.method !== 'GET') {
      return methodNotAllowed(['GET']);
    }

    const now = Date.now();
    // H8: 默认从对外响应中移除 ipAddress/userAgent 等敏感字段，仅暴露
    // deviceId/在线状态/最后心跳时间等非敏感字段。对外的 /devices 由 worker 校验管理员令牌。
    const devices = Array.from(this.registryDevices.values())
      .sort((left, right) => right.lastSeen - left.lastSeen)
      .map(device => this.toPublicDeviceSummary(device, now));
    return this.jsonResponse({
      success: true,
      devices,
      total: devices.length,
      active: this.activeDeviceCount,
    });
  }

  private async handleRegistryMcpAuthorizedDevices(request: Request): Promise<Response> {
    if (request.method !== 'POST') {
      return methodNotAllowed(['POST']);
    }

    const token = extractCapabilityToken(request);
    if (!token) {
      return this.jsonResponse(
        {
          ok: false,
          code: ErrorCode.INVALID_TOKEN,
          error: 'Capability token is missing or malformed.',
        },
        { status: 401 }
      );
    }

    const now = Date.now();
    const tokenHash = await this.sha256Base64Url(token);
    const candidateDeviceIds = this.tokenHashToDeviceIds.get(tokenHash);
    if (!candidateDeviceIds || candidateDeviceIds.size === 0) {
      return this.jsonResponse(
        {
          ok: false,
          code: ErrorCode.INVALID_TOKEN,
          error: 'Capability token is not authorized for any device.',
        },
        { status: 401 }
      );
    }

    const candidateDevices: DeviceRegistryRecord[] = [];
    for (const candidateId of candidateDeviceIds) {
      const record = this.registryDevices.get(candidateId);
      if (record) {
        candidateDevices.push(record);
      }
    }
    candidateDevices.sort((left, right) => right.lastSeen - left.lastSeen);

    let sawRevokedMatch = false;
    let sawExpiredMatch = false;
    const authorized: Array<{
      device_id: string;
      display_name?: string;
      connected: boolean;
      last_seen: number;
      grant_id: string;
      allowed_commands: string[];
      expires_at: number;
    }> = [];

    for (const device of candidateDevices) {
      const indexedGrants = this.deviceGrantIndexes.get(device.deviceId)?.get(tokenHash) ?? [];
      const matching = indexedGrants.filter(
        candidate =>
          candidate.tokenHash.length === tokenHash.length &&
          constantTimeStringEqual(candidate.tokenHash, tokenHash)
      );
      if (matching.length === 0) {
        continue;
      }
      const active = matching.filter(
        candidate => !candidate.revokedAt && candidate.expiresAt > now
      );
      const latestGrant = active[active.length - 1];
      if (!latestGrant) {
        if (matching.some(candidate => Boolean(candidate.revokedAt))) {
          sawRevokedMatch = true;
        } else if (matching.some(candidate => candidate.expiresAt <= now)) {
          sawExpiredMatch = true;
        }
        continue;
      }
      // 共享同一 token 存在多条有效授权时，合并允许指令并取最晚过期时间，与 handleControlCommand 鉴权语义一致。
      const mergedCommands = Array.from(new Set(active.flatMap(g => g.allowedCommands)));
      const maxExpiresAt = active.reduce(
        (max, g) => (g.expiresAt > max ? g.expiresAt : max),
        latestGrant.expiresAt
      );
      authorized.push({
        device_id: device.deviceId,
        ...(device.displayName ? { display_name: device.displayName } : {}),
        connected: device.connected,
        last_seen: device.lastPing ?? device.lastSeen,
        grant_id: latestGrant.grantId,
        allowed_commands: mergedCommands,
        expires_at: maxExpiresAt,
      });
    }

    if (authorized.length === 0) {
      if (sawRevokedMatch) {
        return this.jsonResponse(
          {
            ok: false,
            code: ErrorCode.GRANT_REVOKED,
            error: 'Client grant has been revoked.',
          },
          { status: 403 }
        );
      }
      if (sawExpiredMatch) {
        return this.jsonResponse(
          {
            ok: false,
            code: ErrorCode.GRANT_EXPIRED,
            error: 'Client grant has expired.',
          },
          { status: 403 }
        );
      }
      return this.jsonResponse(
        {
          ok: false,
          code: ErrorCode.INVALID_TOKEN,
          error: 'Capability token is not authorized for any device.',
        },
        { status: 401 }
      );
    }

    return this.jsonResponse({
      ok: true,
      devices: authorized,
      total: authorized.length,
    });
  }

  private handleRegistryStatus(request: Request): Response {
    if (request.method !== 'GET') {
      return methodNotAllowed(['GET']);
    }

    const totalDevices = this.registryDevices.size;
    const activeDevices = this.activeDeviceCount;
    return this.jsonResponse({
      success: true,
      totalDevices,
      activeDevices,
      totalSessions: totalDevices,
      activeConnections: activeDevices,
    });
  }

  private handleOptions(): Response {
    return new Response(null, { status: 204 });
  }

  private async handleWebSocketUpgrade(request: Request, requestId: string): Promise<Response> {
    try {
      // Create WebSocketPair in Durable Object
      // eslint-disable-next-line no-undef
      const pair = new WebSocketPair();
      const [client, server] = [pair[0], pair[1]];

      const supportsHibernation = this.supportsWebSocketHibernation();

      const sessionId = request.headers.get('X-Session-ID') ?? this.getDeviceId();
      const rawDisplayName = request.headers.get('X-Device-Name');
      let displayName: string | undefined;
      if (rawDisplayName) {
        try {
          displayName = decodeURIComponent(rawDisplayName).trim() || undefined;
        } catch {
          displayName = rawDisplayName.trim() || undefined;
        }
      }

      const result = await this.addRelaySocket(sessionId, server, {
        deviceId: request.headers.get('X-Device-ID') ?? undefined,
        displayName,
        agentIdentityPublicKey: request.headers.get('X-Agent-Identity-Public-Key') ?? undefined,
        enrollmentCode: request.headers.get('X-Agent-Enrollment-Code') ?? undefined,
        pairingApproval: request.headers.get('X-Agent-Pairing') ?? undefined,
        registrationTimestamp: this.parseOptionalNumber(
          request.headers.get('X-Agent-Registration-Timestamp')
        ),
        registrationNonce: request.headers.get('X-Agent-Registration-Nonce') ?? undefined,
        registrationSignature: request.headers.get('X-Agent-Registration-Signature') ?? undefined,
        hibernated: supportsHibernation,
        requestId,
      });

      if (!result.success) {
        const closeCode =
          result.error === 'Agent session not available'
            ? RELAY_CLOSE_CODES.AGENT_UNAVAILABLE
            : 1013;
        try {
          server.close(closeCode, result.error ?? 'Agent registration rejected');
        } catch {
          // Ignore close errors on unaccepted server socket.
        }
        const status =
          typeof result.status === 'number' && result.status >= 400 && result.status < 600
            ? result.status
            : 403;
        const headers: Record<string, string> = {};
        if (status >= 500) {
          headers[PUBLIC_CONTROL_ERROR_HEADER] = '1';
        }
        return this.jsonResponse(
          {
            ok: false,
            success: false,
            error: result.error ?? 'Failed to add session',
            code: result.code,
          },
          { status, headers }
        );
      }

      // 仅在非 Hibernation 运行时（如单测 mock）调用 server.accept()；
      // Hibernation 模式下已在 addRelaySocket 内先调用 acceptWebSocket 再调用 serializeAttachment，满足 Cloudflare 契约。
      if (!supportsHibernation) {
        server.accept();
      }

      // Return the client WebSocket to the original requester
      return this.createWebSocketResponse(client);
    } catch (error) {
      this.logServerError('WebSocket upgrade failed', requestId, 'websocket_upgrade', error);
      return createPublicServerErrorResponse(requestId);
    }
  }

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const requestId = request.headers.get('X-Request-ID') ?? generateRequestId();

    if (request.method === 'OPTIONS') {
      return this.handleOptions();
    }

    // Check if this is a WebSocket upgrade request
    const upgrade = request.headers.get('Upgrade');
    if (upgrade && upgrade.toLowerCase().includes('websocket')) {
      if (
        !url.pathname.startsWith('/relay/') ||
        this.getDeviceId() === SESSION_CONSTANTS.REGISTRY_DO_NAME
      ) {
        return this.jsonResponse(
          {
            success: false,
            error: 'Not found',
            path: url.pathname,
          },
          { status: 404 }
        );
      }
      return await this.handleWebSocketUpgrade(request, requestId);
    }

    try {
      let response: Response;
      switch (url.pathname) {
        case '/control/command':
          response = await this.handleRoomControlCommand(request);
          break;
        case '/control/direct':
          response = await this.handleRoomDirectControlCommand(request);
          break;
        case '/room/disconnect':
          response = await this.handleRoomDisconnect(request);
          break;
        case '/registry/agent-online':
          await this.ensureRegistryLoaded();
          response = await this.handleRegistryAgentOnline(request, requestId);
          break;
        case '/registry/agent-offline':
          await this.ensureRegistryLoaded();
          response = await this.handleRegistryAgentOffline(request);
          break;
        case '/registry/grant-update':
          await this.ensureRegistryLoaded();
          response = await this.handleRegistryClientGrantUpdate(request);
          break;
        case '/registry/device':
          await this.ensureRegistryLoaded();
          response = this.handleRegistryDevice(request, url);
          break;
        case '/registry/devices':
          await this.ensureRegistryLoaded();
          response = this.handleRegistryDevices(request);
          break;
        case '/registry/mcp/authorized-devices':
          await this.ensureRegistryLoaded();
          response = await this.handleRegistryMcpAuthorizedDevices(request);
          break;
        case '/registry/admin-reset-device':
          await this.ensureRegistryLoaded();
          response = await this.handleRegistryAdminResetDevice(request, requestId);
          break;
        case '/registry/admin-enrollment-code':
          await this.ensureRegistryLoaded();
          response = await this.handleRegistryAdminEnrollmentCode(request);
          break;
        case '/registry/status':
          await this.ensureRegistryLoaded();
          response = this.handleRegistryStatus(request);
          break;
        case '/v1/control/command':
          await this.ensureRegistryLoaded();
          response = await this.handleControlCommand(request, requestId);
          break;
        default:
          response = this.jsonResponse(
            {
              success: false,
              error: 'Not found',
              path: url.pathname,
            },
            { status: 404 }
          );
      }
      return enforcePublicServerErrorResponse(response, requestId, {
        preservePublicErrorMarker: true,
      });
    } catch (error) {
      this.logServerError('SessionManagerDO fetch error', requestId, url.pathname, error);
      if (url.pathname.startsWith('/registry/') || url.pathname === '/v1/control/command') {
        return this.jsonResponse(
          {
            ok: false,
            code: 'registry_unavailable',
            error: 'Session registry storage is temporarily unavailable.',
            request_id: requestId,
          },
          {
            status: 503,
            headers: { [PUBLIC_CONTROL_ERROR_HEADER]: '1' },
          }
        );
      }
      return createPublicServerErrorResponse(requestId);
    }
  }

  private logServerError(
    message: string,
    requestId: string,
    operation: string,
    error: unknown
  ): void {
    const normalizedError = error instanceof Error ? error : new Error(String(error));
    const sanitizedError = sanitizeError(normalizedError);
    // L2: 保留 snake_case 字段名以兼容现有日志聚合与测试契约。
    this.logStructured('error', message, {
      request_id: requestId,
      error_type: sanitizedError.name,
      do_operation: operation,
      ...(operation === 'websocket_upgrade' ? { websocket_outcome: 'upgrade_failed' } : {}),
      error: {
        name: sanitizedError.name,
        message: sanitizedError.message,
        stack: sanitizedError.stack,
      },
    });
  }

  /**
   * L2: DO 内统一的结构化日志输出。
   *
   * DO 运行在独立 isolate，无法复用 Worker 侧的 Logger 实例，这里以
   * console 输出 JSON 结构化日志，便于外部聚合。仅透传调用方提供的
   * 字段（保持现有 snake_case 契约），error 字段会被 sanitizeError
   * 处理后再序列化。
   */
  private logStructured(
    level: 'error' | 'warn' | 'info',
    message: string,
    context: Record<string, unknown> = {}
  ): void {
    const payload: Record<string, unknown> = { level, message };
    for (const [key, value] of Object.entries(context)) {
      if (key === 'error' && value instanceof Error) {
        const sanitized = sanitizeError(value);
        payload.error = {
          name: sanitized.name,
          message: sanitized.message,
          stack: sanitized.stack,
        };
      } else {
        payload[key] = value;
      }
    }
    const text = JSON.stringify(payload);
    if (level === 'error') {
      console.error(text);
    } else if (level === 'warn') {
      console.warn(text);
    } else {
      console.info(text);
    }
  }
}
