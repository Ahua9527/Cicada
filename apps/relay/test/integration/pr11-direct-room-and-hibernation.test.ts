/**
 * PR-11 Integration Tests:
 * 1. 1-Hop Direct-to-Room-DO Control Routing & Worker Edge Bearer Pre-Validation
 * 2. Reconnect grant_update Storm Elimination & 7d/30d Pruning Mismatch
 * 3. Cloudflare DO WebSocket Hibernation Fixes (Alarm-only absence, acceptWebSocket order, idle setInterval)
 */

import {
  createHash,
  createPublicKey,
  generateKeyPairSync,
  randomUUID,
  sign as signBytes,
  verify as verifyBytes,
  type KeyObject,
} from 'node:crypto';
import { SessionManagerDO } from '../../src/infrastructure/persistence';
import { SESSION_CONSTANTS } from '../../src/config/constants';
import { CicadaRelayApp } from '../../src/presentation/app';
import {
  isKnownDirectDevice,
  rememberDirectDevice,
  forgetDirectDevice,
} from '../../src/presentation/routes/control.route';
import {
  REGISTRY_FALLBACK_HEADER,
  ROOM_DIRECT_HEADER,
} from '../../src/infrastructure/persistence/durable-objects/session-manager.logic';
import type { ClientGrantRecord, Env } from '../../src/types';

const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');
const deviceIdA = 'MAC_0123456789ABCDEF0123456789ABCDEF';
const deviceIdB = 'MAC_FEDCBA9876543210FEDCBA9876543210';
const ADMIN_TOKEN = 'pr11-test-admin-token';

type Identity = { publicKey: string; privateKey: KeyObject };

function createIdentity(): Identity {
  const pair = generateKeyPairSync('ed25519');
  return {
    privateKey: pair.privateKey,
    publicKey: pair.publicKey
      .export({ format: 'der', type: 'spki' })
      .subarray(ED25519_SPKI_PREFIX.byteLength)
      .toString('base64'),
  };
}

function sha256Base64Url(value: string): string {
  return createHash('sha256').update(value).digest('base64url');
}

function buildTranscript(fields: string[]): Buffer {
  return Buffer.concat(
    fields.flatMap(field => {
      const data = Buffer.from(field, 'utf8');
      const len = Buffer.alloc(4);
      len.writeUInt32BE(data.byteLength);
      return [len, data];
    })
  );
}

function signRegistration(
  identity: Identity,
  fields: {
    deviceId: string;
    sessionId: string;
    timestamp: number;
    nonce: string;
    enrollmentCode?: string;
  }
): string {
  return signBytes(
    null,
    buildTranscript([
      fields.enrollmentCode ? 'cicada-agent-registration-v2' : 'cicada-agent-registration-v1',
      fields.deviceId,
      fields.sessionId,
      identity.publicKey,
      String(fields.timestamp),
      fields.nonce,
      ...(fields.enrollmentCode ? [fields.enrollmentCode] : []),
    ]),
    identity.privateKey
  ).toString('base64');
}

const tick = (ms = 5) => new Promise(resolve => setTimeout(resolve, ms));

type MockSocket = {
  accept: jest.Mock;
  send: jest.Mock;
  close: jest.Mock;
  addEventListener: jest.Mock;
  serializeAttachment: jest.Mock;
  deserializeAttachment: jest.Mock;
  readyState: number;
  emit: (type: string, event?: unknown) => void;
  sent: () => any[];
};

function createMockSocket(callOrderLog?: string[]): MockSocket {
  const listeners = new Map<string, Array<(event: any) => void>>();
  let attachment: unknown = null;
  const socket: MockSocket = {
    readyState: 1,
    accept: jest.fn(),
    send: jest.fn(),
    close: jest.fn(() => {
      socket.readyState = 3;
    }),
    addEventListener: jest.fn((type: string, listener: (event: any) => void) => {
      listeners.set(type, [...(listeners.get(type) ?? []), listener]);
    }),
    serializeAttachment: jest.fn((val: unknown) => {
      callOrderLog?.push('serializeAttachment');
      attachment = val;
    }),
    deserializeAttachment: jest.fn(() => attachment),
    emit(type: string, event: any = {}) {
      for (const listener of listeners.get(type) ?? []) {
        listener(event);
      }
    },
    sent() {
      return socket.send.mock.calls.map(([raw]: [string]) => JSON.parse(raw));
    },
  };
  return socket;
}

function createMockState(
  name?: string,
  storedValues: Record<string, any> = {},
  options: { hibernatable?: boolean; callOrderLog?: string[] } = {}
) {
  const waitUntilPromises: Promise<unknown>[] = [];
  const acceptedSockets = new Map<string, WebSocket[]>();
  const state: any = {
    id: {
      toString: () => name ?? 'anonymous-id',
      equals: jest.fn(),
      name,
    },
    storage: {
      get: jest.fn((key: string) => Promise.resolve(storedValues[key] ?? null)),
      put: jest.fn((key: string | Record<string, unknown>, value?: unknown) => {
        if (typeof key === 'string') {
          storedValues[key] = value;
        } else {
          Object.assign(storedValues, key);
        }
        return Promise.resolve();
      }),
      delete: jest.fn((key: string) => {
        delete storedValues[key];
        return Promise.resolve(true);
      }),
      list: jest.fn().mockResolvedValue(new Map()),
      transaction: jest.fn(),
      getAlarm: jest.fn(),
      setAlarm: jest.fn().mockResolvedValue(undefined),
      deleteAlarm: jest.fn().mockResolvedValue(undefined),
      sync: jest.fn(),
    },
    blockConcurrencyWhile: jest.fn(async (callback: () => Promise<void>) => {
      await callback();
    }),
    waitUntil: jest.fn((promise: Promise<unknown>) => {
      waitUntilPromises.push(promise);
    }),
    _waitUntilPromises: waitUntilPromises,
    _storedValues: storedValues,
  };
  if (options.hibernatable) {
    state.acceptWebSocket = jest.fn((ws: WebSocket, tags: string[] = []) => {
      options.callOrderLog?.push('acceptWebSocket');
      for (const tag of tags) {
        const list = acceptedSockets.get(tag) ?? [];
        list.push(ws);
        acceptedSockets.set(tag, list);
      }
    });
    state.getWebSockets = jest.fn((tag?: string) => {
      if (!tag) {
        return Array.from(acceptedSockets.values()).flat();
      }
      return (acceptedSockets.get(tag) ?? []).filter(
        ws => (ws as { readyState?: number }).readyState !== 3
      );
    });
    state.setWebSocketAutoResponse = jest.fn();
  }
  return state;
}

describe('PR-11: 1-hop direct Room DO routing, grant_update storm elimination, and Hibernation fixes', () => {
  beforeEach(() => {
    jest.spyOn(crypto.subtle, 'importKey').mockImplementation((async (
      _format: string,
      keyData: ArrayBuffer
    ) =>
      createPublicKey({
        key: Buffer.concat([ED25519_SPKI_PREFIX, Buffer.from(keyData)]),
        format: 'der',
        type: 'spki',
      })) as any);
    jest
      .spyOn(crypto.subtle, 'verify')
      .mockImplementation((async (
        _algorithm: unknown,
        key: any,
        signature: ArrayBuffer,
        data: ArrayBuffer
      ) => verifyBytes(null, Buffer.from(data), key, Buffer.from(signature))) as any);
    jest.spyOn(crypto.subtle, 'digest').mockImplementation((async (
      _algorithm: string,
      data: Uint8Array
    ) => {
      const digest = createHash('sha256').update(data).digest();
      return digest.buffer.slice(digest.byteOffset, digest.byteOffset + digest.byteLength);
    }) as any);
  });

  function createRelayHarness() {
    const registryStorage: Record<string, any> = {};
    const roomStorages = new Map<string, Record<string, any>>();
    const roomStates = new Map<string, ReturnType<typeof createMockState>>();
    const rooms = new Map<string, SessionManagerDO>();
    const fetchLog: Array<{ target: string; pathname: string }> = [];
    const createdRoomNames = new Set<string>();
    const registryState = createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, registryStorage);
    const registryRef: { current?: SessionManagerDO } = {};

    const env: Env = {
      ENABLE_CORS: 'false',
      RATE_LIMIT_ENABLED: 'false',
      DEBUG_MODE: 'false',
      CICADA_ADMIN_TOKEN: ADMIN_TOKEN,
      CICADA_SESSIONS: {
        idFromName: jest.fn((name: string) => ({ name })),
        get: jest.fn((id: { name: string }) => {
          const target = id.name;
          if (target === SESSION_CONSTANTS.REGISTRY_DO_NAME) {
            return {
              fetch: (req: Request) => {
                fetchLog.push({ target, pathname: new URL(req.url).pathname });
                return registryRef.current!.fetch(req);
              },
            };
          }
          createdRoomNames.add(target);
          if (!rooms.has(target)) {
            const storage = roomStorages.get(target) ?? {};
            roomStorages.set(target, storage);
            const state = createMockState(target, storage);
            roomStates.set(target, state);
            rooms.set(target, new SessionManagerDO(state, env));
          }
          const room = rooms.get(target)!;
          return {
            fetch: (req: Request) => {
              fetchLog.push({ target, pathname: new URL(req.url).pathname });
              return room.fetch(req);
            },
          };
        }),
      } as any,
    };

    const registry = new SessionManagerDO(registryState, env);
    registryRef.current = registry;
    const app = new CicadaRelayApp(env);
    const ctx = { waitUntil: jest.fn(), passThroughOnException: jest.fn() } as any;

    const issueCode = async (): Promise<string> => {
      const res = await app.handle(
        new Request('http://localhost/v1/admin/enrollment-codes', {
          method: 'POST',
          headers: { Authorization: `Bearer ${ADMIN_TOKEN}` },
        }),
        env,
        ctx
      );
      expect(res.status).toBe(201);
      return ((await res.json()) as { enrollmentCode: string }).enrollmentCode;
    };

    const connectAgent = async (
      deviceId: string,
      identity: Identity,
      sessionId: string,
      enrollmentCode?: string
    ): Promise<MockSocket> => {
      const mockServerSocket = createMockSocket();
      const mockClientSocket = createMockSocket();
      ((globalThis as any).WebSocketPair as jest.Mock).mockImplementationOnce(() => ({
        0: mockClientSocket,
        1: mockServerSocket,
      }));
      const timestamp = Date.now();
      const nonce = randomUUID();
      const signature = signRegistration(identity, {
        deviceId,
        sessionId,
        timestamp,
        nonce,
        enrollmentCode,
      });
      const headers: Record<string, string> = {
        Upgrade: 'websocket',
        'x-device-id': deviceId,
        'x-agent-identity-public-key': identity.publicKey,
        'x-agent-registration-timestamp': String(timestamp),
        'x-agent-registration-nonce': nonce,
        'x-agent-registration-signature': signature,
      };
      if (enrollmentCode) {
        headers['x-agent-enrollment-code'] = enrollmentCode;
      }
      const res = await app.handle(
        new Request(`http://localhost/relay/${sessionId}`, { headers }),
        env,
        ctx
      );
      expect(res.status).toBe(101);
      return mockServerSocket;
    };

    const attachAutoResponder = (socket: MockSocket) => {
      socket.send.mockImplementation((raw: string) => {
        const msg = JSON.parse(raw);
        if (msg.type === 'control_command') {
          queueMicrotask(() => {
            socket.emit('message', {
              data: JSON.stringify({
                type: 'control_result',
                id: msg.id,
                from: 'agent',
                sent_at: Date.now(),
                data: {
                  requestId: msg.data.requestId,
                  command: msg.data.command,
                  ok: true,
                  success: true,
                  message: `executed:${msg.data.command}`,
                  data: { ok: true },
                },
              }),
            });
          });
        }
      });
    };

    const syncGrant = async (
      socket: MockSocket,
      state: 'active' | 'revoked',
      grant: Partial<ClientGrantRecord>
    ) => {
      const beforeCount = socket.send.mock.calls.length;
      socket.emit('message', {
        data: JSON.stringify({
          type: 'grant_update',
          from: 'agent',
          sent_at: Date.now(),
          data: { state, grant },
        }),
      });
      await tick(10);
      return socket.sent().slice(beforeCount).find(m => m.type === 'grant_update_ack');
    };

    return {
      env,
      app,
      ctx,
      registry,
      registryState,
      registryStorage,
      rooms,
      roomStates,
      roomStorages,
      fetchLog,
      createdRoomNames,
      issueCode,
      connectAgent,
      attachAutoResponder,
      syncGrant,
    };
  }

  it('rejects missing/malformed Bearer tokens at Worker edge with 0 DO RPCs and exact 401 body', async () => {
    const h = createRelayHarness();

    for (const authHeader of [undefined, '', 'Basic dXNlcjpwYXNz', 'Bearer bad_prefix', 'Bearer ']) {
      const headers: Record<string, string> = { 'Content-Type': 'application/json' };
      if (authHeader !== undefined) {
        headers.Authorization = authHeader;
      }
      const res = await h.app.handle(
        new Request('http://localhost/v1/control/command', {
          method: 'POST',
          headers,
          body: JSON.stringify({ device_id: deviceIdA, command: 'ping', request_id: 'req-edge-401' }),
        }),
        h.env,
        h.ctx
      );
      expect(res.status).toBe(401);
      expect(await res.json()).toEqual({
        ok: false,
        request_id: '',
        command: '',
        code: 'invalid_token',
        error: 'Capability token is missing or malformed.',
        timestamp: Date.now(),
      });
    }

    // Zero DO RPCs for all malformed/missing auth attempts
    expect(h.fetchLog).toHaveLength(0);
    expect(h.createdRoomNames.size).toBe(0);
  });

  it('routes /v1/control/command and MCP device tools in 1 hop directly to Room DO with 0 Registry RPCs', async () => {
    const h = createRelayHarness();
    const identity = createIdentity();
    const code = await h.issueCode();
    const agent = await h.connectAgent(deviceIdA, identity, 'live-1hop-1', code);
    const token = 'cicada_tk_1hop_direct_secret';
    const grant: ClientGrantRecord = {
      grantId: 'grant-1hop-1',
      deviceId: deviceIdA,
      name: 'iPhone',
      tokenHash: sha256Base64Url(token),
      tokenPreview: 'cicada_tk_1h...et',
      allowedCommands: ['ping', 'status'],
      expiresAt: Date.now() + 60_000,
      createdAt: Date.now(),
      updatedAt: Date.now(),
    };
    const ack = await h.syncGrant(agent, 'active', grant);
    expect(ack).toMatchObject({ ok: true, grantId: 'grant-1hop-1', state: 'active' });
    h.attachAutoResponder(agent);

    h.fetchLog.length = 0;

    // 1. Direct POST /v1/control/command -> 1 hop to Room DO /control/direct, 0 Registry RPCs
    const ctrlRes = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping', request_id: 'req-direct-1' }),
      }),
      h.env,
      h.ctx
    );
    expect(ctrlRes.status).toBe(200);
    expect(ctrlRes.headers.get(ROOM_DIRECT_HEADER)).toBeNull();
    expect(ctrlRes.headers.get(REGISTRY_FALLBACK_HEADER)).toBeNull();
    expect(await ctrlRes.json()).toMatchObject({
      ok: true,
      request_id: 'req-direct-1',
      command: 'ping',
      message: 'executed:ping',
    });

    // 2. Direct MCP tools/call (device.status) -> 1 hop to Room DO /control/direct, 0 Registry RPCs
    const mcpRes = await h.app.handle(
      new Request('http://localhost/mcp', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        body: JSON.stringify({
          jsonrpc: '2.0',
          id: 1,
          method: 'tools/call',
          params: { name: 'device.status', arguments: { device_id: deviceIdA } },
        }),
      }),
      h.env,
      h.ctx
    );
    expect(mcpRes.status).toBe(200);
    const mcpBody = (await mcpRes.json()) as any;
    expect(mcpBody.result.isError).toBe(false);
    expect(mcpBody.result.structuredContent.command).toBe('status');

    // Verify ZERO Registry DO RPCs and ONLY /control/direct Room DO RPCs!
    expect(h.fetchLog).toEqual([
      { target: deviceIdA, pathname: '/control/direct' },
      { target: deviceIdA, pathname: '/control/direct' },
    ]);
  });

  it('prevents forged random device_id empty-DO creation DoS and promotes real devices via X-Cicada-Room-Direct', async () => {
    const h = createRelayHarness();
    const identity = createIdentity();
    const code = await h.issueCode();
    const agent = await h.connectAgent(deviceIdA, identity, 'live-promote-1', code);
    const token = 'cicada_tk_promote_secret';
    await h.syncGrant(agent, 'active', {
      grantId: 'grant-promote',
      deviceId: deviceIdA,
      name: 'Mac Client',
      tokenHash: sha256Base64Url(token),
      tokenPreview: 'cicada_tk_pr...et',
      allowedCommands: ['ping'],
      expiresAt: Date.now() + 60_000,
      createdAt: Date.now(),
      updatedAt: Date.now(),
    });
    h.attachAutoResponder(agent);

    // Simulate cold Worker isolate (evict knownDirectDevices for deviceIdA)
    forgetDirectDevice(h.env.CICADA_SESSIONS, deviceIdA);
    h.createdRoomNames.clear();
    h.fetchLog.length = 0;

    // 1. Flood 50 forged random device_ids -> 0 empty Room DOs created!
    for (let i = 0; i < 50; i += 1) {
      const forgedId = `MAC_BAD0000000000000000000000000${i.toString(16).padStart(4, '0').toUpperCase()}`;
      const res = await h.app.handle(
        new Request('http://localhost/v1/control/command', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: 'Bearer cicada_tk_forged_123' },
          body: JSON.stringify({ device_id: forgedId, command: 'ping' }),
        }),
        h.env,
        h.ctx
      );
      expect(res.status).toBe(401);
      expect(res.headers.get(ROOM_DIRECT_HEADER)).toBeNull();
    }
    expect(h.createdRoomNames.size).toBe(0);
    expect(h.fetchLog.every(entry => entry.target === SESSION_CONSTANTS.REGISTRY_DO_NAME)).toBe(true);

    // 2. First command to real device on cold isolate goes through Registry, receives X-Cicada-Room-Direct: 1 (stripped!)
    h.fetchLog.length = 0;
    const firstRes = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping', request_id: 'cold-1' }),
      }),
      h.env,
      h.ctx
    );
    expect(firstRes.status).toBe(200);
    expect(firstRes.headers.get(ROOM_DIRECT_HEADER)).toBeNull();
    expect(isKnownDirectDevice(h.env.CICADA_SESSIONS, deviceIdA)).toBe(true);

    // 3. Second command goes 1-hop directly to Room DO with 0 Registry RPCs!
    h.fetchLog.length = 0;
    const secondRes = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping', request_id: 'cold-2' }),
      }),
      h.env,
      h.ctx
    );
    expect(secondRes.status).toBe(200);
    expect(h.fetchLog).toEqual([{ target: deviceIdA, pathname: '/control/direct' }]);
  });

  it('enforces zero-lag revocation, admin-reset-device invalidation, cold Room fallback, and 401/403 before 503', async () => {
    const h = createRelayHarness();
    const identity = createIdentity();
    const code = await h.issueCode();
    const agent = await h.connectAgent(deviceIdA, identity, 'live-sec-1', code);
    const activeToken = 'cicada_tk_sec_active_token';
    const revokedToken = 'cicada_tk_sec_revoked_token';
    const expiredToken = 'cicada_tk_sec_expired_token';

    const activeGrantRec: ClientGrantRecord = {
      grantId: 'g-sec-active',
      deviceId: deviceIdA,
      name: 'Active',
      tokenHash: sha256Base64Url(activeToken),
      tokenPreview: 'cicada_tk_se...en',
      allowedCommands: ['ping'],
      expiresAt: Date.now() + 60_000,
      createdAt: Date.now(),
      updatedAt: Date.now(),
    };
    const revGrantRec: ClientGrantRecord = {
      grantId: 'g-sec-rev',
      deviceId: deviceIdA,
      name: 'Revocable',
      tokenHash: sha256Base64Url(revokedToken),
      tokenPreview: 'cicada_tk_se...en',
      allowedCommands: ['ping'],
      expiresAt: Date.now() + 60_000,
      createdAt: Date.now(),
      updatedAt: Date.now(),
    };
    const expGrantRec: ClientGrantRecord = {
      grantId: 'g-sec-exp',
      deviceId: deviceIdA,
      name: 'Expiring',
      tokenHash: sha256Base64Url(expiredToken),
      tokenPreview: 'cicada_tk_se...en',
      allowedCommands: ['ping'],
      expiresAt: Date.now() + 10_000,
      createdAt: Date.now(),
      updatedAt: Date.now(),
    };

    await h.syncGrant(agent, 'active', activeGrantRec);
    await h.syncGrant(agent, 'active', revGrantRec);
    await h.syncGrant(agent, 'active', expGrantRec);
    h.attachAutoResponder(agent);

    // 1. Immediate revocation via grant_update -> 0 lag 403 grant_revoked on 1-hop direct route
    const preRev = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${revokedToken}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping' }),
      }),
      h.env,
      h.ctx
    );
    expect(preRev.status).toBe(200);

    await h.syncGrant(agent, 'revoked', { ...revGrantRec, revokedAt: Date.now() });
    h.fetchLog.length = 0;
    const postRev = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${revokedToken}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping' }),
      }),
      h.env,
      h.ctx
    );
    expect(postRev.status).toBe(403);
    expect(await postRev.json()).toMatchObject({ code: 'grant_revoked' });
    expect(h.fetchLog).toEqual([{ target: deviceIdA, pathname: '/control/direct' }]);

    // 2. Cold/unhydrated Room DO fallback: simulate unhydrated Room DO (e.g. legacy room without room_grants)
    const roomStorage = h.roomStorages.get(deviceIdA)!;
    const savedSnapshot = roomStorage.room_grants;
    delete roomStorage.room_grants;
    const unhydratedRoom = new SessionManagerDO(createMockState(deviceIdA, roomStorage), h.env);
    const freshAgent = createMockSocket();
    h.attachAutoResponder(freshAgent);
    await unhydratedRoom.addRelaySocket('live-sec-1', freshAgent as unknown as WebSocket, { deviceId: deviceIdA });
    h.rooms.set(deviceIdA, unhydratedRoom);
    rememberDirectDevice(h.env.CICADA_SESSIONS, deviceIdA);

    h.fetchLog.length = 0;
    const fallbackRes = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${activeToken}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping', request_id: 'fallback-1' }),
      }),
      h.env,
      h.ctx
    );
    expect(fallbackRes.status).toBe(200);
    expect(fallbackRes.headers.get(REGISTRY_FALLBACK_HEADER)).toBeNull();
    expect(isKnownDirectDevice(h.env.CICADA_SESSIONS, deviceIdA)).toBe(false);
    // Tried Room /control/direct -> fell back to Registry /v1/control/command -> Room /control/command
    expect(h.fetchLog).toEqual([
      { target: deviceIdA, pathname: '/control/direct' },
      { target: SESSION_CONSTANTS.REGISTRY_DO_NAME, pathname: '/v1/control/command' },
      { target: deviceIdA, pathname: '/control/command' },
    ]);

    // 3. Cold-evicted Room DO WITH persisted room_grants restores grants from storage,
    //    enforces strict 401/403 precedence BEFORE 503 when offline, and self-heals Registry!
    roomStorage.room_grants = savedSnapshot;
    const evictedOfflineRoom = new SessionManagerDO(createMockState(deviceIdA, roomStorage), h.env);
    h.rooms.set(deviceIdA, evictedOfflineRoom);
    rememberDirectDevice(h.env.CICADA_SESSIONS, deviceIdA);

    // Advance mock clock past expGrantRec.expiresAt (+15s) while activeGrantRec (+60s) is still valid
    (Date.now as unknown as jest.Mock).mockReturnValue(Date.now() + 15_000);

    const offInvalid = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: 'Bearer cicada_tk_unknown_off' },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping' }),
      }),
      h.env,
      h.ctx
    );
    expect(offInvalid.status).toBe(401);
    expect(await offInvalid.json()).toMatchObject({ code: 'invalid_token' });

    const offRevoked = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${revokedToken}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping' }),
      }),
      h.env,
      h.ctx
    );
    expect(offRevoked.status).toBe(403);
    expect(await offRevoked.json()).toMatchObject({ code: 'grant_revoked' });

    const offExpired = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${expiredToken}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping' }),
      }),
      h.env,
      h.ctx
    );
    expect(offExpired.status).toBe(403);
    expect(await offExpired.json()).toMatchObject({ code: 'grant_expired' });

    const offDisallowed = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${activeToken}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'lock' }),
      }),
      h.env,
      h.ctx
    );
    expect(offDisallowed.status).toBe(403);
    expect(await offDisallowed.json()).toMatchObject({ code: 'command_not_allowed' });

    // Valid token against offline room -> 503 agent_unavailable AND self-heals Registry!
    h.fetchLog.length = 0;
    const offValid = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${activeToken}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping', request_id: 'off-503' }),
      }),
      h.env,
      h.ctx
    );
    expect(offValid.status).toBe(503);
    expect(await offValid.json()).toMatchObject({ code: 'agent_unavailable', request_id: 'off-503' });
    await tick(10);
    expect(
      h.registryStorage[`${SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY_PREFIX}${deviceIdA}`]
        .connected
    ).toBe(false);

    // 4. Non-reset /room/disconnect preserves room_grants; admin-reset-device (clearGrants: true) clears them!
    await evictedOfflineRoom.fetch(
      new Request('http://session/room/disconnect', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ deviceId: deviceIdA, reason: 'Temporary disconnect' }),
      })
    );
    expect(roomStorage.room_grants).toBeDefined();

    const resetRes = await h.app.handle(
      new Request('http://localhost/v1/admin/device-reset', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${ADMIN_TOKEN}` },
        body: JSON.stringify({ device_id: deviceIdA }),
      }),
      h.env,
      h.ctx
    );
    expect(resetRes.status).toBe(200);
    expect(roomStorage.room_grants).toBeUndefined();

    // Subsequent command falls back to Registry, evicts knownDirectDevices, and immediately gets 401
    const afterReset = await h.app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${activeToken}` },
        body: JSON.stringify({ device_id: deviceIdA, command: 'ping' }),
      }),
      h.env,
      h.ctx
    );
    expect(afterReset.status).toBe(401);
    expect(await afterReset.json()).toMatchObject({ code: 'invalid_token' });
    expect(isKnownDirectDevice(h.env.CICADA_SESSIONS, deviceIdA)).toBe(false);
  });

  it('eliminates reconnect grant_update storms (active, recent revoked, and >7d old revoked) with 0 Registry RPCs and 0 SQLite writes', async () => {
    const h = createRelayHarness();
    const identity = createIdentity();
    const code = await h.issueCode();
    const now = Date.now();
    let agent = await h.connectAgent(deviceIdA, identity, 'live-storm-0', code);

    const activeGrants: ClientGrantRecord[] = Array.from({ length: 10 }, (_, i) => ({
      grantId: `g-active-${i}`,
      deviceId: deviceIdA,
      name: `Client ${i}`,
      tokenHash: sha256Base64Url(`cicada_tk_storm_a_${i}`),
      tokenPreview: 'cicada_tk_st...aa',
      allowedCommands: ['ping', 'status'],
      expiresAt: now + 86400_000 * 30,
      createdAt: now - 5000,
      updatedAt: now - 5000,
    }));
    const recentRevoked: ClientGrantRecord[] = Array.from({ length: 5 }, (_, i) => ({
      grantId: `g-rev-recent-${i}`,
      deviceId: deviceIdA,
      name: `RevRecent ${i}`,
      tokenHash: sha256Base64Url(`cicada_tk_storm_r_${i}`),
      tokenPreview: 'cicada_tk_st...rr',
      allowedCommands: ['ping'],
      expiresAt: now + 86400_000 * 30,
      createdAt: now - 86400_000 * 4,
      updatedAt: now - 86400_000 * 4,
    }));
    const oldRevoked: ClientGrantRecord[] = Array.from({ length: 5 }, (_, i) => ({
      grantId: `g-rev-old-${i}`,
      deviceId: deviceIdA,
      name: `RevOld ${i}`,
      tokenHash: sha256Base64Url(`cicada_tk_storm_o_${i}`),
      tokenPreview: 'cicada_tk_st...oo',
      allowedCommands: ['ping'],
      expiresAt: now + 86400_000 * 30,
      revokedAt: now - 86400_000 * 15,
      createdAt: now - 86400_000 * 20,
      updatedAt: now - 86400_000 * 15,
    }));

    // Initial sync of active + recent revoked grants
    for (const g of activeGrants) {
      expect((await h.syncGrant(agent, 'active', g))?.ok).toBe(true);
    }
    for (const g of recentRevoked) {
      expect((await h.syncGrant(agent, 'active', g))?.ok).toBe(true);
      expect(
        (await h.syncGrant(agent, 'revoked', { ...g, revokedAt: now - 86400_000 * 2 }))?.ok
      ).toBe(true);
    }

    // Reconnect and replay all 20 grants (10 unchanged active, 5 already revoked <7d, 5 pruned >7d revoked)
    agent = await h.connectAgent(deviceIdA, identity, 'live-storm-1');
    h.fetchLog.length = 0;
    const registryPutBefore = (h.registryState.storage.put as jest.Mock).mock.calls.length;

    for (const g of activeGrants) {
      expect(await h.syncGrant(agent, 'active', g)).toMatchObject({
        ok: true,
        grantId: g.grantId,
        state: 'active',
      });
    }
    for (const g of recentRevoked) {
      expect(
        await h.syncGrant(agent, 'revoked', { ...g, revokedAt: now - 86400_000 * 2 })
      ).toMatchObject({
        ok: true,
        grantId: g.grantId,
        state: 'revoked',
      });
    }
    for (const g of oldRevoked) {
      expect(await h.syncGrant(agent, 'revoked', g)).toMatchObject({
        ok: true,
        grantId: g.grantId,
        state: 'revoked',
      });
    }

    // ZERO Registry RPCs & ZERO Registry storage.put calls!
    expect(h.fetchLog).toHaveLength(0);
    expect((h.registryState.storage.put as jest.Mock).mock.calls.length).toBe(registryPutBefore);

    // Real mutation (expanded allowedCommands) DOES sync to Registry & immediately updates Room DO!
    const expanded: ClientGrantRecord = {
      ...activeGrants[0],
      allowedCommands: ['ping', 'status', 'lock'],
      updatedAt: now + 1000,
    };
    expect(await h.syncGrant(agent, 'active', expanded)).toMatchObject({
      ok: true,
      grantId: expanded.grantId,
      state: 'active',
    });
    expect(h.fetchLog).toEqual([
      { target: SESSION_CONSTANTS.REGISTRY_DO_NAME, pathname: '/registry/grant-update' },
    ]);
    expect((h.registryState.storage.put as jest.Mock).mock.calls.length).toBe(registryPutBefore + 1);

    // Registry DO itself also short-circuits identical duplicate updates without storage.put!
    const putsAfterMutation = (h.registryState.storage.put as jest.Mock).mock.calls.length;
    const dupRegRes = await h.registry.fetch(
      new Request('http://registry/registry/grant-update', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          deviceId: deviceIdA,
          sessionId: 'live-storm-1',
          state: 'active',
          grant: expanded,
          lastSeen: now + 2000,
        }),
      })
    );
    expect(dupRegRes.status).toBe(200);
    expect((h.registryState.storage.put as jest.Mock).mock.calls.length).toBe(putsAfterMutation);
  });

  it('fixes Cloudflare DO Hibernation bugs: acceptWebSocket before serializeAttachment, Alarm-only disconnect (0 setTimeout), deleteAlarm on fallback, and 0 idle setInterval', async () => {
    const callOrderLog: string[] = [];
    const setIntervalSpy = jest.spyOn(globalThis, 'setInterval');
    const setTimeoutSpy = jest.spyOn(globalThis, 'setTimeout');

    // Bug C: idle Registry DO & Room DO must NOT start setInterval when sessionInfo is empty
    const regStorage: Record<string, any> = {};
    const regState = createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, regStorage);
    const registry = new SessionManagerDO(regState, {} as Env);
    await tick(0);
    expect(setIntervalSpy).not.toHaveBeenCalled();

    const roomStorage: Record<string, any> = {};
    const roomState = createMockState(deviceIdB, roomStorage, {
      hibernatable: true,
      callOrderLog,
    });
    const env = {
      CICADA_SESSIONS: {
        idFromName: jest.fn((name: string) => ({ name })),
        get: jest.fn(() => registry),
      },
    } as unknown as Env;
    const room = new SessionManagerDO(roomState, env, { agentAbsenceGraceMs: 45_000 });
    expect(setIntervalSpy).not.toHaveBeenCalled();

    // Enroll device so WebSocket upgrade succeeds
    const identity = createIdentity();
    const codeRes = await registry.fetch(
      new Request('http://registry/registry/admin-enrollment-code', { method: 'POST' })
    );
    const { enrollmentCode } = (await codeRes.json()) as { enrollmentCode: string };

    // Bug B: verify acceptWebSocket is called BEFORE serializeAttachment
    const serverSocket = createMockSocket(callOrderLog);
    const clientSocket = createMockSocket();
    ((globalThis as any).WebSocketPair as jest.Mock).mockImplementationOnce(() => ({
      0: clientSocket,
      1: serverSocket,
    }));
    const ts = Date.now();
    const nonce = randomUUID();
    const sig = signRegistration(identity, {
      deviceId: deviceIdB,
      sessionId: 'hib-sess-1',
      timestamp: ts,
      nonce,
      enrollmentCode,
    });
    const upgradeRes = await room.fetch(
      new Request('http://session/relay/hib-sess-1', {
        headers: {
          Upgrade: 'websocket',
          'X-Session-ID': 'hib-sess-1',
          'X-Device-ID': deviceIdB,
          'X-Agent-Identity-Public-Key': identity.publicKey,
          'X-Agent-Enrollment-Code': enrollmentCode,
          'X-Agent-Registration-Timestamp': String(ts),
          'X-Agent-Registration-Nonce': nonce,
          'X-Agent-Registration-Signature': sig,
        },
      })
    );
    expect(upgradeRes.status).toBe(101);
    expect(callOrderLog).toEqual(['acceptWebSocket', 'serializeAttachment']);
    expect(serverSocket.accept).not.toHaveBeenCalled();

    // Bug A (Hibernation runtime): disconnect sets DO Alarm ONLY — ZERO setTimeout timers!
    setTimeoutSpy.mockClear();
    await room.webSocketClose(serverSocket as unknown as WebSocket, 1000, 'bye');
    await Promise.all(roomState._waitUntilPromises);

    expect(setTimeoutSpy).not.toHaveBeenCalled();
    expect(roomState.storage.setAlarm).toHaveBeenCalledTimes(1);
    expect(roomStorage.pending_agent_offline).toMatchObject({
      deviceId: deviceIdB,
      sessionId: 'hib-sess-1',
    });

    // Alarm fires once and marks device offline cleanly
    await room.alarm();
    expect(
      regStorage[`${SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY_PREFIX}${deviceIdB}`].connected
    ).toBe(false);
    expect(roomStorage.pending_agent_offline).toBeUndefined();

    // Bug A (Non-Hibernation mock runtime): setTimeout fallback calls deleteAlarm() to prevent double wakeup
    const nonHibState = createMockState('non-hib-room', {});
    const nonHibRoom = new SessionManagerDO(nonHibState, env, { agentAbsenceGraceMs: 5 });
    const mockSock = createMockSocket();
    await nonHibRoom.addRelaySocket('non-hib-sess', mockSock as unknown as WebSocket, {
      deviceId: deviceIdB,
    });
    mockSock.emit('close');
    await tick(20);
    expect(nonHibState.storage.deleteAlarm).toHaveBeenCalledTimes(1);
  });
});
