/**
 * SessionManagerDO 真实入口测试：只走 fetch()、agent WebSocket 消息和 worker 入口。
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
import { readFileSync } from 'node:fs';
import { SessionManagerDO } from '../../src/infrastructure/persistence';
import { SESSION_CONSTANTS } from '../../src/config/constants';
import { CicadaRelayApp } from '../../src/presentation/app';
import type { Env } from '../../src/types';

// Ed25519 公钥 raw 字节前面加上固定的 SPKI DER 头，才能交给 node:crypto 校验。
const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');
const deviceId = 'MAC_1234567890ABCDEF1234567890ABCDEF';
const otherDeviceId = 'MAC_FEDCBA0987654321FEDCBA0987654321';
const registryKey = SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY;
const registryPrefix = SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY_PREFIX;
const deviceStorageKey = (id: string) => `${registryPrefix}${id}`;
const enrollmentCodesKey = SESSION_CONSTANTS.STORAGE_KEYS.ENROLLMENT_CODES;

type Identity = { publicKey: string; privateKey: KeyObject };

const createIdentity = (): Identity => {
  const pair = generateKeyPairSync('ed25519');
  return {
    privateKey: pair.privateKey,
    publicKey: pair.publicKey
      .export({ format: 'der', type: 'spki' })
      .subarray(ED25519_SPKI_PREFIX.byteLength)
      .toString('base64'),
  };
};

const createMockState = (
  name?: string,
  storedValues: Record<string, any> = {}
): DurableObjectState =>
  ({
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
        const existed = Object.prototype.hasOwnProperty.call(storedValues, key);
        delete storedValues[key];
        return Promise.resolve(existed);
      }),
      list: jest.fn((options?: { prefix?: string }) => {
        const prefix = options?.prefix ?? '';
        const entries = new Map<string, unknown>();
        for (const [k, v] of Object.entries(storedValues)) {
          if (!prefix || k.startsWith(prefix)) {
            entries.set(k, v);
          }
        }
        return Promise.resolve(entries);
      }),
      transaction: jest.fn(),
      getAlarm: jest.fn(),
      setAlarm: jest.fn(),
      deleteAlarm: jest.fn(),
      sync: jest.fn(),
    },
    blockConcurrencyWhile: jest.fn(async (callback: () => Promise<void>) => {
      await callback();
    }),
    waitUntil: jest.fn(),
  }) as any;

const createMockSocket = () => {
  const listeners = new Map<string, Array<(event: any) => void>>();
  return {
    accept: jest.fn(),
    send: jest.fn(),
    close: jest.fn(),
    addEventListener: jest.fn((type: string, listener: (event: any) => void) => {
      listeners.set(type, [...(listeners.get(type) ?? []), listener]);
    }),
    emit(type: string, event: any = {}) {
      for (const listener of listeners.get(type) ?? []) {
        listener(event);
      }
    },
    sent(): any[] {
      return this.send.mock.calls.map(([raw]: [string]) => JSON.parse(raw));
    },
  };
};

const tick = (ms = 0) => new Promise(resolve => setTimeout(resolve, ms));

const post = (target: SessionManagerDO, path: string, body: unknown, headers = {}) =>
  target.fetch(
    new Request(`http://session${path}`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', ...headers },
      body: typeof body === 'string' ? body : JSON.stringify(body),
    })
  );

const createRegistry = (storedValues: Record<string, any> = {}, env = {} as Env) =>
  new SessionManagerDO(createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, storedValues), env);

/** 让会话房间把注册表和其他房间解析到给定实例。 */
const createNamespaceEnv = (resolve: (name: string) => SessionManagerDO | { fetch: () => never }) =>
  ({
    CICADA_SESSIONS: {
      idFromName: jest.fn((name: string) => ({ name })),
      get: jest.fn((id: { name: string }) => resolve(id.name)),
    },
  }) as unknown as Env;

const transcript = (fields: string[]) =>
  Buffer.concat(
    fields.flatMap(field => {
      const data = Buffer.from(field, 'utf8');
      const length = Buffer.alloc(4);
      length.writeUInt32BE(data.byteLength);
      return [length, data];
    })
  );

const activeGrant = (overrides: Record<string, unknown> = {}) => ({
  grantId: 'grant-1',
  deviceId,
  name: 'iPhone Control',
  tokenHash: 'token-hash',
  tokenPreview: 'cicada_tk_te...oken',
  allowedCommands: ['ping'],
  expiresAt: Date.now() + 60_000,
  createdAt: Date.now(),
  updatedAt: Date.now(),
  ...overrides,
});

describe('SessionManagerDO real entry points', () => {
  const identity = createIdentity();
  const publicKey = identity.publicKey;

  beforeEach(() => {
    // setup.ts 把 crypto.subtle 换成了空 mock；这里接到 node:crypto，签名校验和哈希都走真实算法。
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

  const signRegistration = (
    fields: {
      deviceId: string;
      sessionId: string;
      timestamp: number;
      nonce: string;
      enrollmentCode?: string;
    },
    signer: Identity = identity
  ) =>
    signBytes(
      null,
      transcript([
        fields.enrollmentCode ? 'cicada-agent-registration-v2' : 'cicada-agent-registration-v1',
        fields.deviceId,
        fields.sessionId,
        signer.publicKey,
        String(fields.timestamp),
        fields.nonce,
        ...(fields.enrollmentCode ? [fields.enrollmentCode] : []),
      ]),
      signer.privateKey
    ).toString('base64');

  const registerOnline = (registry: SessionManagerDO, body: Record<string, unknown>) =>
    post(registry, '/registry/agent-online', {
      deviceId,
      sessionId: 'session-1',
      agentIdentityPublicKey: publicKey,
      ...body,
    });

  const signedRegistration = async (sessionId: string, nonce: string, timestamp = Date.now()) => ({
    sessionId,
    registrationTimestamp: timestamp,
    registrationNonce: nonce,
    registrationSignature: signRegistration({ deviceId, sessionId, timestamp, nonce }),
  });

  const issueEnrollmentCode = async (registry: SessionManagerDO) => {
    const response = await post(registry, '/registry/admin-enrollment-code', {});
    return ((await response.json()) as { enrollmentCode: string }).enrollmentCode;
  };

  /** 带注册码的首次登记（v2 签名）；换 signer 或 signedDeviceId 可以造出别的设备的签名。 */
  const enrollmentRegistration = (
    enrollmentCode: string,
    {
      sessionId = 'session-1',
      nonce = randomUUID(),
      signer = identity,
      signedDeviceId = deviceId,
    }: { sessionId?: string; nonce?: string; signer?: Identity; signedDeviceId?: string } = {}
  ) => {
    const timestamp = Date.now();
    return {
      sessionId,
      agentIdentityPublicKey: signer.publicKey,
      enrollmentCode,
      registrationTimestamp: timestamp,
      registrationNonce: nonce,
      registrationSignature: signRegistration(
        { deviceId: signedDeviceId, sessionId, timestamp, nonce, enrollmentCode },
        signer
      ),
    };
  };

  /** 签发注册码并完成首次登记，得到一台已绑定且在线的设备。 */
  const enroll = async (registry: SessionManagerDO, sessionId = 'session-1') => {
    const code = await issueEnrollmentCode(registry);
    const response = await registerOnline(registry, enrollmentRegistration(code, { sessionId }));
    expect(response.status).toBe(200);
  };

  describe('routing', () => {
    it('answers OPTIONS and unknown paths', async () => {
      const room = new SessionManagerDO(createMockState('room'), {} as Env);

      const options = await room.fetch(
        new Request('http://session/anything', { method: 'OPTIONS' })
      );
      expect(options.status).toBe(204);

      const unknown = await room.fetch(new Request('http://session/registry/unknown'));
      expect(unknown.status).toBe(404);
      expect(await unknown.json()).toEqual({
        success: false,
        error: 'Not found',
        path: '/registry/unknown',
      });
    });

    it.each([
      ['/control/command', 'GET', 'POST'],
      ['/registry/agent-online', 'GET', 'POST'],
      ['/registry/agent-offline', 'GET', 'POST'],
      ['/registry/grant-update', 'GET', 'POST'],
      ['/registry/admin-reset-device', 'GET', 'POST'],
      ['/registry/admin-enrollment-code', 'GET', 'POST'],
      ['/v1/control/command', 'GET', 'POST'],
      ['/registry/device', 'POST', 'GET'],
      ['/registry/devices', 'POST', 'GET'],
    ])('rejects %s with %s', async (path, method, allowed) => {
      const response = await createRegistry().fetch(
        new Request(`http://session${path}`, { method })
      );

      expect(response.status).toBe(405);
      expect(response.headers.get('Allow')).toBe(allowed);
    });
  });

  describe('registry agent-online', () => {
    it('binds a paired Mac once, without issuing control grants or allowing a key change', async () => {
      const stored: Record<string, any> = {};
      const registry = createRegistry(stored, { CICADA_PAIRED_ENROLLMENT: 'true' } as Env);
      const registration = await signedRegistration('paired', randomUUID());
      const grantId = `grant-${randomUUID()}`;
      const approve = (expires: number) => {
        const signature = signBytes(
          null,
          transcript(['cicada-agent-pairing-v1', registration.registrationSignature, grantId, String(expires)]),
          identity.privateKey
        );
        return `${grantId}.${expires}.${signature.toString('base64')}`;
      };
      const paired = { ...registration, pairingApproval: approve(Date.now() + 60_000) };
      expect((await registerOnline(createRegistry(), paired)).status).toBe(401);
      expect((await registerOnline(registry, registration)).status).toBe(401);
      for (const invalid of [
        { ...registration, pairingApproval: approve(Date.now() - 1) },
        { ...paired, ...await signedRegistration('other', randomUUID()) },
      ]) {
        const rejected = await registerOnline(registry, invalid);
        expect(rejected.status).toBe(403);
        expect(await rejected.json()).toMatchObject({ code: 'invalid_pairing_approval' });
      }
      expect(stored[deviceStorageKey(deviceId)]).toBeUndefined();
      expect((await registerOnline(registry, paired)).status).toBe(200);
      expect(stored[deviceStorageKey(deviceId)].agentIdentityPublicKey).toBe(publicKey);
      expect(stored[deviceStorageKey(deviceId)].clientGrants).toBeUndefined();
      expect(stored[registryKey]).toBeUndefined();
      expect((await registerOnline(registry, paired)).status).toBe(409);
      const reconnect = await signedRegistration('reconnect', randomUUID());
      expect((await registerOnline(registry, reconnect)).status).toBe(200);
      const mismatch = await registerOnline(registry, { ...paired, agentIdentityPublicKey: createIdentity().publicKey });
      expect(await mismatch.json()).toMatchObject({ code: 'agent_identity_mismatch' });
    });

    it('binds the identity key with an enrollment code and consumes the code', async () => {
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);
      const code = await issueEnrollmentCode(registry);

      const response = await registerOnline(registry, enrollmentRegistration(code));

      expect(response.status).toBe(200);
      expect(await response.json()).toMatchObject({
        ok: true,
        device: {
          deviceId,
          connected: true,
          liveSessionId: 'session-1',
          agentIdentityPublicKey: publicKey,
        },
      });
      expect(storedValues[deviceStorageKey(deviceId)]).toEqual(
        expect.objectContaining({ deviceId, connected: true, agentIdentityPublicKey: publicKey })
      );
      expect(storedValues[registryKey]).toBeUndefined();
      expect(storedValues[enrollmentCodesKey]).toEqual([
        expect.objectContaining({ usedAt: Date.now() }),
      ]);

      // 码已作废：另一台未绑定的设备拿同一个码登记会被拒。
      const reused = await registerOnline(registry, {
        ...enrollmentRegistration(code, { signedDeviceId: otherDeviceId }),
        deviceId: otherDeviceId,
      });
      expect(reused.status).toBe(409);
      expect(await reused.json()).toMatchObject({ code: 'agent_enrollment_code_used' });
    });

    it('requires an enrollment code and a signature before binding an unbound device', async () => {
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);

      const unsigned = await registerOnline(registry, {});
      expect(unsigned.status).toBe(401);
      expect(await unsigned.json()).toMatchObject({ code: 'agent_enrollment_code_required' });

      // 只有 v1 签名、没有注册码，同样不能首次登记。
      const signedV1 = await registerOnline(
        registry,
        await signedRegistration('session-1', 'nonce-v1')
      );
      expect(signedV1.status).toBe(401);
      expect(await signedV1.json()).toMatchObject({ code: 'agent_enrollment_code_required' });

      const codeOnly = await registerOnline(registry, {
        enrollmentCode: await issueEnrollmentCode(registry),
      });
      expect(codeOnly.status).toBe(401);
      expect(await codeOnly.json()).toMatchObject({
        code: 'agent_registration_signature_required',
      });
      expect(storedValues[deviceStorageKey(deviceId)]).toBeUndefined();
    });

    it('rejects unknown and expired enrollment codes', async () => {
      const registry = createRegistry();

      const unknown = await registerOnline(
        registry,
        enrollmentRegistration('cicada_enroll_never-issued')
      );
      expect(unknown.status).toBe(403);
      expect(await unknown.json()).toMatchObject({ code: 'agent_enrollment_code_invalid' });

      const code = await issueEnrollmentCode(registry);
      (Date.now as unknown as jest.Mock).mockReturnValue(
        Date.now() + SESSION_CONSTANTS.ENROLLMENT_CODE_TTL_MS
      );
      const expired = await registerOnline(registry, enrollmentRegistration(code));
      expect(expired.status).toBe(401);
      expect(await expired.json()).toMatchObject({ code: 'agent_enrollment_code_expired' });
    });

    it('rejects enrollment signed by another key or for another device and keeps the code', async () => {
      const registry = createRegistry();
      const code = await issueEnrollmentCode(registry);

      for (const forged of [
        // 声明的是本机公钥，签名却出自另一把私钥。
        {
          ...enrollmentRegistration(code, { signer: createIdentity() }),
          agentIdentityPublicKey: publicKey,
        },
        // 签名内容里写的是另一台设备。
        enrollmentRegistration(code, { signedDeviceId: otherDeviceId }),
      ]) {
        const response = await registerOnline(registry, forged);
        expect(response.status).toBe(403);
        expect(await response.json()).toMatchObject({
          code: 'invalid_agent_registration_signature',
        });
      }

      const accepted = await registerOnline(registry, enrollmentRegistration(code));
      expect(accepted.status).toBe(200);
    });

    it('accepts a retry with the used code once the device is bound to the same key', async () => {
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);
      const code = await issueEnrollmentCode(registry);
      await registerOnline(registry, enrollmentRegistration(code));

      // Mac 没收到上次登记成功的响应：同一把钥匙带同一个码重连，不再核销注册码。
      const retry = await registerOnline(
        registry,
        enrollmentRegistration(code, { sessionId: 'session-2' })
      );

      expect(retry.status).toBe(200);
      expect(storedValues[deviceStorageKey(deviceId)]).toMatchObject({ liveSessionId: 'session-2' });
    });

    it('logs rejected enrollment codes without the code or the device id', async () => {
      const warn = jest.spyOn(console, 'warn').mockImplementation(() => undefined);
      const guessedCode = 'cicada_enroll_guessed-code';

      const response = await post(
        createRegistry(),
        '/registry/agent-online',
        { deviceId, ...enrollmentRegistration(guessedCode) },
        { 'X-Request-ID': 'req-enroll' }
      );

      expect(response.status).toBe(403);
      expect(warn).toHaveBeenCalledTimes(1);
      const eventText = String(warn.mock.calls[0]?.[0]);
      expect(JSON.parse(eventText)).toEqual({
        level: 'warn',
        message: 'Agent enrollment rejected',
        request_id: 'req-enroll',
        security_event: 'agent_enrollment_rejected',
        reason: 'agent_enrollment_code_invalid',
        status: 403,
        do_operation: 'registry_agent_online',
      });
      expect(eventText).not.toContain(guessedCode);
      expect(eventText).not.toContain(deviceId);
    });

    it('rejects a different identity key after the first-seen binding', async () => {
      const registry = createRegistry();
      await enroll(registry);

      const response = await registerOnline(registry, { agentIdentityPublicKey: 'other-key' });

      expect(response.status).toBe(403);
      expect(await response.json()).toMatchObject({ ok: false, code: 'agent_identity_mismatch' });
    });

    it('requires a signature once the device is bound', async () => {
      const registry = createRegistry();
      await enroll(registry);

      const response = await registerOnline(registry, { sessionId: 'session-2' });

      expect(response.status).toBe(401);
      expect(await response.json()).toMatchObject({
        code: 'agent_registration_signature_required',
      });
    });

    it('rejects registration timestamps outside the allowed skew', async () => {
      const registry = createRegistry();
      await enroll(registry);

      const response = await registerOnline(
        registry,
        await signedRegistration(
          'session-2',
          'nonce-old',
          Date.now() - SESSION_CONSTANTS.AGENT_REGISTRATION_SKEW - 1
        )
      );

      expect(response.status).toBe(401);
      expect(await response.json()).toMatchObject({ code: 'agent_registration_expired' });
    });

    it('rejects a signature over a different transcript', async () => {
      const registry = createRegistry();
      await enroll(registry);
      const signed = await signedRegistration('session-signed', 'nonce-1');

      const response = await registerOnline(registry, { ...signed, sessionId: 'session-other' });

      expect(response.status).toBe(403);
      expect(await response.json()).toMatchObject({ code: 'invalid_agent_registration_signature' });
    });

    it('accepts a valid signature once and rejects the replayed nonce', async () => {
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);
      await enroll(registry);
      const signed = await signedRegistration('session-2', 'nonce-1');

      const accepted = await registerOnline(registry, signed);
      expect(accepted.status).toBe(200);
      expect(storedValues[deviceStorageKey(deviceId)]).toMatchObject({ liveSessionId: 'session-2' });

      const replayed = await registerOnline(registry, signed);
      expect(replayed.status).toBe(409);
      expect(await replayed.json()).toMatchObject({ code: 'agent_registration_replayed' });

      const fresh = await registerOnline(
        registry,
        await signedRegistration('session-3', 'nonce-2')
      );
      expect(fresh.status).toBe(200);
      expect(storedValues[deviceStorageKey(deviceId)]).toMatchObject({ liveSessionId: 'session-3' });
    });
  });

  describe('registry admin-enrollment-code', () => {
    it('returns the code once, stores only its hash and drops stale codes', async () => {
      const stale = {
        codeHash: 'stale-hash',
        createdAt: 0,
        expiresAt: Date.now() - SESSION_CONSTANTS.ENROLLMENT_CODE_RETENTION_MS - 1,
      };
      const storedValues: Record<string, any> = { [enrollmentCodesKey]: [stale] };
      const registry = createRegistry(storedValues);
      await tick();

      const response = await post(registry, '/registry/admin-enrollment-code', {});

      expect(response.status).toBe(201);
      const body = (await response.json()) as { enrollmentCode: string; expiresAt: number };
      expect(body).toEqual({
        ok: true,
        enrollmentCode: expect.stringMatching(/^cicada_enroll_[\w-]{22}$/),
        expiresAt: Date.now() + SESSION_CONSTANTS.ENROLLMENT_CODE_TTL_MS,
      });
      expect(storedValues[enrollmentCodesKey]).toEqual([
        {
          codeHash: createHash('sha256').update(body.enrollmentCode).digest('base64url'),
          createdAt: Date.now(),
          expiresAt: body.expiresAt,
        },
      ]);
      expect(JSON.stringify(storedValues)).not.toContain(body.enrollmentCode);
    });
  });

  describe('registry agent-offline', () => {
    it('validates the body and only marks the matching live session offline', async () => {
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);
      await enroll(registry);

      const missing = await post(registry, '/registry/agent-offline', {});
      expect(missing.status).toBe(400);

      await post(registry, '/registry/agent-offline', { deviceId, sessionId: 'session-old' });
      expect(storedValues[deviceStorageKey(deviceId)]).toMatchObject({ connected: true });

      const offline = await post(registry, '/registry/agent-offline', {
        deviceId,
        sessionId: 'session-1',
      });
      expect(await offline.json()).toEqual({ ok: true, success: true });
      expect(storedValues[deviceStorageKey(deviceId)]).toMatchObject({ connected: false });
    });
  });

  describe('registry control-grant-update', () => {
    const update = (registry: SessionManagerDO, body: Record<string, unknown>) =>
      post(registry, '/registry/grant-update', {
        deviceId,
        sessionId: 'session-1',
        state: 'active',
        grant: activeGrant(),
        ...body,
      });

    it('rejects missing fields, offline targets and invalid grants', async () => {
      const registry = createRegistry();

      const missing = await update(registry, { grant: {} });
      expect(missing.status).toBe(400);
      expect(await missing.json()).toMatchObject({ code: 'invalid_grant_update' });

      const offline = await update(registry, {});
      expect(offline.status).toBe(404);
      expect(await offline.json()).toMatchObject({ code: 'device_unavailable' });

      await enroll(registry);
      const staleSession = await update(registry, { sessionId: 'session-old' });
      expect(staleSession.status).toBe(404);

      const expired = await update(registry, { grant: activeGrant({ expiresAt: Date.now() }) });
      expect(expired.status).toBe(400);
      expect(await expired.json()).toMatchObject({ code: 'invalid_grant_update' });
    });

    it('replaces grants by id and records revocation', async () => {
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);
      await enroll(registry);

      expect(await (await update(registry, {})).json()).toEqual({
        ok: true,
        success: true,
        grantId: 'grant-1',
        state: 'active',
      });
      await update(registry, { grant: activeGrant({ name: 'Renamed' }) });
      expect(storedValues[deviceStorageKey(deviceId)].clientGrants).toEqual([
        expect.objectContaining({ grantId: 'grant-1', name: 'Renamed' }),
      ]);

      const revoked = await update(registry, { state: 'revoked', grant: { grantId: 'grant-1' } });
      expect(await revoked.json()).toMatchObject({
        ok: true,
        grantId: 'grant-1',
        state: 'revoked',
      });
      expect(storedValues[deviceStorageKey(deviceId)].clientGrants).toEqual([
        expect.objectContaining({ grantId: 'grant-1', revokedAt: Date.now() }),
      ]);
    });
  });

  describe('registry admin-reset-device', () => {
    it('validates the body and removes the first-seen binding', async () => {
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);
      await enroll(registry);

      const invalidJson = await post(registry, '/registry/admin-reset-device', '{');
      expect(invalidJson.status).toBe(400);
      expect(await invalidJson.json()).toMatchObject({ code: 'invalid_body' });

      const invalidId = await post(registry, '/registry/admin-reset-device', { deviceId: 'bad' });
      expect(invalidId.status).toBe(400);
      expect(await invalidId.json()).toMatchObject({ code: 'invalid_device_id' });

      const reset = await post(registry, '/registry/admin-reset-device', { deviceId });
      expect(await reset.json()).toEqual({ ok: true, deviceId, existed: true });
      expect(storedValues[deviceStorageKey(deviceId)]).toBeUndefined();

      // 解绑后可以换一把新密钥、用新注册码重新登记。
      const rebound = await registerOnline(
        registry,
        enrollmentRegistration(await issueEnrollmentCode(registry), { signer: createIdentity() })
      );
      expect(rebound.status).toBe(200);
    });

    it('reports a missing device without writing storage', async () => {
      const state = createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME);
      const registry = new SessionManagerDO(state, {} as Env);

      const response = await post(registry, '/registry/admin-reset-device', {
        deviceId: otherDeviceId,
      });

      expect(await response.json()).toEqual({ ok: true, deviceId: otherDeviceId, existed: false });
      expect(state.storage.put).not.toHaveBeenCalled();
    });

    it('disconnects an active room WebSocket on admin device reset and skips registry SQLite loads in room DOs', async () => {
      const roomState = createMockState(deviceId);
      const room = new SessionManagerDO(roomState, {} as Env);
      // Room DOs keyed by MAC_<32 hex> skip registry/session SQLite storage reads on Hibernation wakeup.
      expect(roomState.storage.get).not.toHaveBeenCalled();

      let closedCode: number | undefined;
      let socketReadyState = 1;
      const fakeSocket = {
        get readyState() {
          return socketReadyState;
        },
        send: () => undefined,
        close: (code?: number) => {
          closedCode = code;
          socketReadyState = 3;
        },
        addEventListener: () => undefined,
      } as unknown as WebSocket;

      const added = await room.addRelaySocket('sess-active', fakeSocket, {
        deviceId,
        hibernated: true,
      });
      expect(added.success).toBe(true);

      const storedValues: Record<string, any> = {};
      const registryEnv = {
        CICADA_SESSIONS: {
          idFromName: (name: string) => ({ name, toString: () => name }),
          get: (id: { name?: string }) =>
            id.name === deviceId
              ? { fetch: (req: Request) => room.fetch(req) }
              : { fetch: async () => new Response('not found', { status: 404 }) },
        },
      } as unknown as Env;
      const registry = new SessionManagerDO(
        createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, storedValues),
        registryEnv
      );
      await enroll(registry);

      const resetRes = await post(registry, '/registry/admin-reset-device', { deviceId });
      expect(resetRes.status).toBe(200);
      expect(closedCode).toBe(4001);

      // Room rejects further control commands immediately after reset.
      const cmdRes = await post(room, '/control/command', {
        requestId: 'req-after-reset',
        deviceId,
        grantId: 'grant-1',
        command: 'status',
      });
      expect(cmdRes.status).toBe(503);
    });
  });

  describe('registry Controls command', () => {
    const token = 'cicada_tk_real_token';
    const tokenHash = createHash('sha256').update(token).digest('base64url');
    const command = (
      registry: SessionManagerDO,
      body: unknown,
      authorization = `Bearer ${token}`
    ) => post(registry, '/v1/control/command', body, { Authorization: authorization });

    const registryWithGrant = (env = {} as Env, record: Record<string, unknown> = {}) =>
      createRegistry(
        {
          [registryKey]: [
            {
              deviceId,
              connected: true,
              liveSessionId: 'session-1',
              lastSeen: Date.now(),
              clientGrants: [activeGrant({ tokenHash, allowedCommands: ['ping', 'status'] })],
              ...record,
            },
          ],
        },
        env
      );

    it('rejects missing tokens and malformed bodies', async () => {
      const registry = registryWithGrant();

      const noToken = await command(
        registry,
        { device_id: deviceId, command: 'ping' },
        'Bearer nope'
      );
      expect(noToken.status).toBe(401);
      expect(await noToken.json()).toMatchObject({ code: 'invalid_token' });

      const invalidJson = await command(registry, '[]');
      expect(invalidJson.status).toBe(400);
      expect(await invalidJson.json()).toMatchObject({ code: 'invalid_control_command' });

      const missingDevice = await command(registry, { command: 'ping', request_id: 'req-1' });
      expect(missingDevice.status).toBe(400);
      expect(await missingDevice.json()).toMatchObject({
        code: 'invalid_control_command',
        request_id: 'req-1',
        command: 'ping',
      });
    });

    it('fails closed when agent routing is unavailable', async () => {
      await tick();
      const response = await command(registryWithGrant(), { device_id: deviceId, command: 'ping' });

      expect(response.status).toBe(503);
    });

    it('routes an authorized command with its params to the live agent room', async () => {
      const agent = createMockSocket();
      const env = createNamespaceEnv(() => room);
      const room = new SessionManagerDO(createMockState('session-1'), env);
      await room.addRelaySocket('session-1', agent as unknown as WebSocket);
      const registry = registryWithGrant(env);
      await tick();

      const pending = command(registry, {
        device_id: deviceId,
        command: 'status',
        request_id: 'req-status',
        params: { verbose: true },
      });
      await tick();
      const [dispatched] = agent.sent();
      expect(dispatched).toMatchObject({
        type: 'control_command',
        data: { grantId: 'grant-1', command: 'status', params: { verbose: true } },
      });
      agent.emit('message', {
        data: JSON.stringify({
          type: 'control_result',
          id: dispatched.id,
          data: {
            requestId: dispatched.id,
            ok: true,
            success: true,
            resultData: { uptime: 42 },
          },
        }),
      });

      const response = await pending;
      expect(response.status).toBe(200);
      expect(await response.json()).toMatchObject({
        ok: true,
        request_id: 'req-status',
        command: 'status',
        latency_ms: expect.any(Number),
        data: { uptime: 42 },
      });
    });

    it('surfaces command execution failures (ok: true, success: false) as non-200 failure', async () => {
      const agent = createMockSocket();
      const env = createNamespaceEnv(() => room);
      const room = new SessionManagerDO(createMockState('session-1'), env);
      await room.addRelaySocket('session-1', agent as unknown as WebSocket);
      const registry = registryWithGrant(env);
      await tick();

      const pending = command(registry, {
        device_id: deviceId,
        command: 'status',
        request_id: 'req-fail',
      });
      await tick();
      const [dispatched] = agent.sent();
      agent.emit('message', {
        data: JSON.stringify({
          type: 'control_result',
          id: dispatched.id,
          data: {
            requestId: dispatched.id,
            ok: true,
            success: false,
            message: 'Sentinel unavailable',
          },
        }),
      });

      const response = await pending;
      expect(response.status).toBe(400);
      expect(await response.json()).toMatchObject({
        ok: false,
        success: false,
        code: 'command_execution_failed',
        error: 'Sentinel unavailable',
      });
    });
  });

  describe('room Controls dispatch', () => {
    const dispatch = (room: SessionManagerDO, body: Record<string, unknown> = {}) =>
      post(room, '/control/command', {
        requestId: 'req-1',
        deviceId,
        grantId: 'grant-1',
        command: 'ping',
        ...body,
      });

    const roomWithAgent = async (options = {}) => {
      const agent = createMockSocket();
      const room = new SessionManagerDO(createMockState('session-1'), {} as Env, options);
      await room.addRelaySocket('session-1', agent as unknown as WebSocket, {
        deviceId,
        agentIdentityPublicKey: publicKey,
      });
      return { room, agent };
    };

    it('rejects incomplete dispatches, other devices and offline agents', async () => {
      const { room } = await roomWithAgent();

      const missing = await dispatch(room, { grantId: '' });
      expect(missing.status).toBe(400);
      expect(await missing.json()).toMatchObject({
        code: 'invalid_control_command',
        request_id: 'req-1',
      });

      expect((await dispatch(room, { deviceId: otherDeviceId })).status).toBe(503);

      const empty = new SessionManagerDO(createMockState('session-2'), {} as Env);
      expect((await dispatch(empty)).status).toBe(503);
    });

    it('maps agent failures to their HTTP status and ignores unknown results', async () => {
      const { room, agent } = await roomWithAgent();

      const pending = dispatch(room);
      await tick();
      const [dispatched] = agent.sent();
      agent.emit('message', { data: JSON.stringify({ type: 'control_result', data: {} }) });
      agent.emit('message', {
        data: JSON.stringify({ type: 'control_result', id: 'control-unknown', data: {} }),
      });
      agent.emit('message', {
        data: JSON.stringify({
          type: 'control_result',
          id: dispatched.id,
          data: {
            ok: false,
            success: false,
            code: 'command_not_allowed',
            error: 'Not allowed on this Mac.',
          },
        }),
      });

      const response = await pending;
      expect(response.status).toBe(403);
      expect(await response.json()).toMatchObject({
        ok: false,
        request_id: 'req-1',
        command: 'ping',
        code: 'command_not_allowed',
        error: 'Not allowed on this Mac.',
      });
    });

    it('fails pending commands when the agent disconnects', async () => {
      const { room, agent } = await roomWithAgent({ agentAbsenceGraceMs: 60_000 });

      const pending = dispatch(room);
      await tick();
      agent.emit('close');

      expect((await pending).status).toBe(503);
    });

    it('times out when the agent never answers', async () => {
      const { room } = await roomWithAgent({ controlCommandTimeoutMs: 1 });

      expect((await dispatch(room)).status).toBe(504);
    });
  });

  describe('agent relay socket', () => {
    const upgrade = (room: SessionManagerDO, headers: Record<string, string>) =>
      room.fetch(
        new Request('http://session/relay/session-2', {
          headers: {
            Upgrade: 'websocket',
            'X-Session-ID': 'session-2',
            'X-Device-ID': deviceId,
            'X-Agent-Identity-Public-Key': publicKey,
            ...headers,
          },
        })
      );
    const lastServerSocket = () =>
      ((globalThis as any).WebSocketPair as jest.Mock).mock.results.at(-1)?.value[1];

    it('forwards signed registration headers to the registry', async () => {
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);
      await enroll(registry);
      const room = new SessionManagerDO(
        createMockState('session-2'),
        createNamespaceEnv(() => registry)
      );
      const signed = await signedRegistration('session-2', 'nonce-ws');

      const response = await upgrade(room, {
        'X-Agent-Registration-Timestamp': String(signed.registrationTimestamp),
        'X-Agent-Registration-Nonce': signed.registrationNonce,
        'X-Agent-Registration-Signature': signed.registrationSignature,
      });

      expect(response.status).toBe(101);
      expect(storedValues[deviceStorageKey(deviceId)]).toMatchObject({
        connected: true,
        liveSessionId: 'session-2',
      });
    });

    it('closes the socket when the registry rejects the agent', async () => {
      const registry = createRegistry();
      await enroll(registry);
      const room = new SessionManagerDO(
        createMockState('session-2'),
        createNamespaceEnv(() => registry)
      );

      const response = await upgrade(room, { 'X-Agent-Identity-Public-Key': 'other-key' });

      expect(response.status).toBe(403);
      expect(await response.json()).toEqual({
        ok: false,
        success: false,
        error: 'Agent identity key does not match first-seen binding.',
        code: 'agent_identity_mismatch',
      });
      expect(lastServerSocket().close).toHaveBeenCalledWith(
        1013,
        'Agent identity key does not match first-seen binding.'
      );
    });

    it('rejects the agent when the registry cannot be reached', async () => {
      const room = new SessionManagerDO(
        createMockState('session-2'),
        createNamespaceEnv(() => ({
          fetch: () => {
            throw new Error('registry down');
          },
        }))
      );

      const response = await upgrade(room, {});

      expect(response.status).toBe(503);
      expect(await response.json()).toMatchObject({
        code: 'agent_registry_sync_failed',
        error: 'Agent registry is temporarily unavailable.',
      });
    });

    it('keeps the registry online when the agent reconnects within the grace period', async () => {
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);
      const room = new SessionManagerDO(
        createMockState('session-1'),
        createNamespaceEnv(() => registry),
        { agentAbsenceGraceMs: 5 }
      );
      const first = createMockSocket();
      await room.addRelaySocket('session-1', first as unknown as WebSocket, {
        deviceId,
        ...enrollmentRegistration(await issueEnrollmentCode(registry)),
      });

      first.emit('close');
      await room.addRelaySocket('session-1', createMockSocket() as unknown as WebSocket);
      await tick(15);

      expect(storedValues[deviceStorageKey(deviceId)]).toMatchObject({ connected: true });
    });

    it('enrolls a new Mac with a code issued through the worker admin API', async () => {
      const adminToken = 'test-admin-token';
      const storedValues: Record<string, any> = {};
      const registry = createRegistry(storedValues);
      const rooms = new Map<string, SessionManagerDO>();
      const env: Env = {
        ...createNamespaceEnv(name => {
          if (name === SESSION_CONSTANTS.REGISTRY_DO_NAME) {
            return registry;
          }
          if (!rooms.has(name)) {
            rooms.set(name, new SessionManagerDO(createMockState(name), env));
          }
          return rooms.get(name)!;
        }),
        RATE_LIMIT_ENABLED: 'false',
        CICADA_ADMIN_TOKEN: adminToken,
      };
      const app = new CicadaRelayApp(env);
      const ctx = { waitUntil: jest.fn(), passThroughOnException: jest.fn() } as any;
      const upgradeThroughWorker = (
        agentDeviceId: string,
        enrollment: ReturnType<typeof enrollmentRegistration>
      ) =>
        app.handle(
          new Request(`http://localhost/relay/${enrollment.sessionId}`, {
            headers: {
              Upgrade: 'websocket',
              'x-device-id': agentDeviceId,
              'x-agent-identity-public-key': enrollment.agentIdentityPublicKey,
              'x-agent-enrollment-code': enrollment.enrollmentCode,
              'x-agent-registration-timestamp': String(enrollment.registrationTimestamp),
              'x-agent-registration-nonce': enrollment.registrationNonce,
              'x-agent-registration-signature': enrollment.registrationSignature,
            },
          }),
          env,
          ctx
        );

      const issued = await app.handle(
        new Request('http://localhost/v1/admin/enrollment-codes', {
          method: 'POST',
          headers: { Authorization: `Bearer ${adminToken}` },
        }),
        env,
        ctx
      );
      expect(issued.status).toBe(201);
      expect(issued.headers.get('Cache-Control')).toBe('no-store');
      const { enrollmentCode } = (await issued.json()) as { enrollmentCode: string };

      const enrolled = await upgradeThroughWorker(
        deviceId,
        enrollmentRegistration(enrollmentCode, { sessionId: 'live-enroll-1' })
      );
      expect(enrolled.status).toBe(101);
      expect(storedValues[deviceStorageKey(deviceId)]).toEqual(
        expect.objectContaining({
          deviceId,
          connected: true,
          liveSessionId: 'live-enroll-1',
          agentIdentityPublicKey: publicKey,
        })
      );

      // 同一个码不能再给别的设备用；失败的升级响应里带着具体错误码与语义状态码。
      const reused = await upgradeThroughWorker(
        otherDeviceId,
        enrollmentRegistration(enrollmentCode, {
          sessionId: 'live-enroll-2',
          signedDeviceId: otherDeviceId,
        })
      );
      expect(reused.status).toBe(409);
      expect(await reused.json()).toMatchObject({ code: 'agent_enrollment_code_used' });
    });

    it('resolves renewed/upgraded shared-token grant instead of shadowing with older revoked grant', async () => {
      const token = 'cicada_tk_shared_renewed_token';
      const digest = createHash('sha256').update(token).digest();
      const tokenHash = digest
        .toString('base64')
        .replace(/\+/g, '-')
        .replace(/\//g, '_')
        .replace(/=+$/g, '');
      const now = Date.now();
      const room = new SessionManagerDO(createMockState(deviceId), {} as Env);
      const agent = createMockSocket();
      await room.addRelaySocket('session-renew', agent as unknown as WebSocket, { deviceId });

      const env = createNamespaceEnv(() => room);
      const registry = createRegistry(
        {
          [registryKey]: [
            {
              deviceId,
              connected: true,
              liveSessionId: 'session-renew',
              lastSeen: now,
              clientGrants: [
                activeGrant({
                  grantId: 'grant-old-revoked',
                  tokenHash,
                  allowedCommands: ['ping'],
                  revokedAt: now - 10_000,
                  updatedAt: now - 10_000,
                }),
                activeGrant({
                  grantId: 'grant-new-active',
                  tokenHash,
                  allowedCommands: ['ping', 'work_session_start'],
                  updatedAt: now,
                }),
              ],
            },
          ],
        },
        env
      );

      const pending = post(
        registry,
        '/v1/control/command',
        { device_id: deviceId, command: 'work_session_start', request_id: 'req-renew' },
        { Authorization: `Bearer ${token}` }
      );
      await tick();
      const dispatched = agent.sent().find(msg => msg.type === 'control_command');
      expect(dispatched?.data?.grantId).toBe('grant-new-active');
      agent.emit('message', {
        data: JSON.stringify({
          type: 'control_result',
          data: {
            requestId: dispatched.data.requestId,
            command: 'work_session_start',
            ok: true,
            success: true,
            message: 'ok',
          },
        }),
      });
      const resp = await pending;
      expect(resp.status).toBe(200);
    });

    it('returns 401/403 from /registry/mcp/authorized-devices when token is unknown or revoked', async () => {
      const now = Date.now();
      const revokedToken = 'cicada_tk_revoked_mcp_token';
      const revokedHash = createHash('sha256')
        .update(revokedToken)
        .digest()
        .toString('base64')
        .replace(/\+/g, '-')
        .replace(/\//g, '_')
        .replace(/=+$/g, '');

      const registry = createRegistry({
        [registryKey]: [
          {
            deviceId,
            connected: true,
            lastSeen: now,
            clientGrants: [
              activeGrant({
                grantId: 'grant-revoked',
                tokenHash: revokedHash,
                revokedAt: now - 1000,
              }),
            ],
          },
        ],
      });

      const unknownResp = await post(
        registry,
        '/registry/mcp/authorized-devices',
        {},
        { Authorization: 'Bearer cicada_tk_unknown_token' }
      );
      expect(unknownResp.status).toBe(401);

      const revokedResp = await post(
        registry,
        '/registry/mcp/authorized-devices',
        {},
        { Authorization: `Bearer ${revokedToken}` }
      );
      expect(revokedResp.status).toBe(403);
      expect(await revokedResp.json()).toMatchObject({ code: 'grant_revoked' });
    });

    it('self-heals ghost-online registry state when room returns 503 and supports DO alarm offline sync', async () => {
      const storedValues: Record<string, any> = {};
      const emptyRoom = new SessionManagerDO(createMockState(deviceId), {} as Env);
      const token = 'cicada_tk_ghost_test';
      const tokenHash = createHash('sha256')
        .update(token)
        .digest()
        .toString('base64')
        .replace(/\+/g, '-')
        .replace(/\//g, '_')
        .replace(/=+$/g, '');
      storedValues[registryKey] = [
        {
          deviceId,
          connected: true,
          liveSessionId: 'stale-session',
          lastSeen: Date.now(),
          clientGrants: [activeGrant({ tokenHash, allowedCommands: ['ping'] })],
        },
      ];
      const registry = createRegistry(storedValues, createNamespaceEnv(() => emptyRoom));

      const res = await post(
        registry,
        '/v1/control/command',
        { device_id: deviceId, command: 'ping', request_id: 'req-ghost' },
        { Authorization: `Bearer ${token}` }
      );
      expect(res.status).toBe(503);
      expect(storedValues[deviceStorageKey(deviceId)].connected).toBe(false);
      expect(storedValues[registryKey]).toBeUndefined();

      // Alarm flushes persisted pending offline state after DO eviction.
      const roomStorage: Record<string, any> = {
        pending_agent_offline: { deviceId, sessionId: 'session-alarm' },
      };
      storedValues[deviceStorageKey(deviceId)].connected = true;
      storedValues[deviceStorageKey(deviceId)].liveSessionId = 'session-alarm';
      const freshRegistry = createRegistry(storedValues, createNamespaceEnv(() => emptyRoom));
      const alarmRoom = new SessionManagerDO(
        createMockState(deviceId, roomStorage),
        createNamespaceEnv(() => freshRegistry)
      );
      await alarmRoom.alarm();
      expect(storedValues[deviceStorageKey(deviceId)].connected).toBe(false);
    });

    describe('grant_update', () => {
      const sendUpdate = async (agent: ReturnType<typeof createMockSocket>, data: unknown) => {
        agent.emit('message', {
          data: JSON.stringify({ type: 'grant_update', from: 'agent', data }),
        });
        await tick();
        return agent.sent().find(message => message.type === 'grant_update_ack');
      };

      it('requires agent room metadata and a complete update', async () => {
        const room = new SessionManagerDO(createMockState('session-1'), {} as Env);
        const anonymous = createMockSocket();
        await room.addRelaySocket('session-1', anonymous as unknown as WebSocket);
        expect(
          await sendUpdate(anonymous, { state: 'active', grant: activeGrant() })
        ).toMatchObject({
          ok: false,
          code: 'agent_room_unavailable',
        });

        const agent = createMockSocket();
        await room.addRelaySocket('session-1', agent as unknown as WebSocket, {
          deviceId,
          agentIdentityPublicKey: publicKey,
        });
        expect(await sendUpdate(agent, { state: 'paused', grant: activeGrant() })).toMatchObject({
          ok: false,
          code: 'invalid_grant_update',
        });
      });

      it('relays registry rejections and failures in the ack', async () => {
        const registry = createRegistry();
        const target: { current: SessionManagerDO | { fetch: () => never } } = {
          current: registry,
        };
        const room = new SessionManagerDO(
          createMockState('session-1'),
          createNamespaceEnv(() => target.current)
        );
        const agent = createMockSocket();
        await room.addRelaySocket('session-1', agent as unknown as WebSocket, {
          deviceId,
          ...enrollmentRegistration(await issueEnrollmentCode(registry)),
        });
        await post(registry, '/registry/agent-offline', { deviceId, sessionId: 'session-1' });

        expect(await sendUpdate(agent, { state: 'active', grant: activeGrant() })).toMatchObject({
          ok: false,
          code: 'device_unavailable',
        });

        agent.send.mockClear();
        target.current = {
          fetch: () => {
            throw new Error('registry down');
          },
        };
        expect(await sendUpdate(agent, { state: 'active', grant: activeGrant() })).toMatchObject({
          ok: false,
          code: 'grant_update_sync_failed',
          error: 'registry down',
        });
      });
    });
  });

  describe('shared enrollment fixture', () => {
    const fixture = JSON.parse(
      readFileSync(
        new URL(
          '../../../../packages/shared/protocol/fixtures/agent_enrollment.json',
          import.meta.url
        ),
        'utf8'
      )
    );
    const headers: Record<string, string> = fixture.headers;
    const sessionId: string = fixture.path.slice('/relay/'.length);

    it('lists the v2 transcript fields in order and signs exactly those bytes', () => {
      expect(fixture.transcript.fields).toEqual([
        'cicada-agent-registration-v2',
        headers['x-device-id'],
        sessionId,
        headers['x-agent-identity-public-key'],
        headers['x-agent-registration-timestamp'],
        headers['x-agent-registration-nonce'],
        headers['x-agent-enrollment-code'],
      ]);
      const bytes = transcript(fixture.transcript.fields);
      expect(bytes.toString('base64')).toBe(fixture.transcript.base64);
      const key = createPublicKey({
        key: Buffer.concat([
          ED25519_SPKI_PREFIX,
          Buffer.from(headers['x-agent-identity-public-key'], 'base64'),
        ]),
        format: 'der',
        type: 'spki',
      });
      const signature = Buffer.from(headers['x-agent-registration-signature'], 'base64');
      expect(verifyBytes(null, bytes, key, signature)).toBe(true);
    });

    it('is accepted by the relay as a first registration', async () => {
      const timestamp = Number(headers['x-agent-registration-timestamp']);
      (Date.now as unknown as jest.Mock).mockReturnValue(timestamp);
      const storedValues: Record<string, any> = {
        [enrollmentCodesKey]: [
          {
            codeHash: createHash('sha256')
              .update(headers['x-agent-enrollment-code'])
              .digest('base64url'),
            createdAt: timestamp,
            expiresAt: timestamp + SESSION_CONSTANTS.ENROLLMENT_CODE_TTL_MS,
          },
        ],
      };
      const registry = createRegistry(storedValues);
      await tick();
      const room = new SessionManagerDO(
        createMockState(sessionId),
        createNamespaceEnv(() => registry)
      );

      const response = await room.fetch(
        new Request(`http://session${fixture.path}`, {
          headers: { Upgrade: 'websocket', 'X-Session-ID': sessionId, ...headers },
        })
      );

      expect(response.status).toBe(101);
      expect(storedValues[deviceStorageKey(headers['x-device-id'])]).toEqual(
        expect.objectContaining({
          deviceId: headers['x-device-id'],
          agentIdentityPublicKey: headers['x-agent-identity-public-key'],
        })
      );
      expect(storedValues[enrollmentCodesKey][0].usedAt).toBe(timestamp);
    });
  });

  describe('per-device sharding, lazy migration, indexes, O(1) lookup, and bounded nonces', () => {
    it('shards mutations per device without rewriting other devices or legacy key', async () => {
      const storedValues: Record<string, any> = {};
      const state = createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, storedValues);
      const registry = new SessionManagerDO(state, {} as Env);
      await tick();

      const codeA = await issueEnrollmentCode(registry);
      expect((await registerOnline(registry, enrollmentRegistration(codeA))).status).toBe(200);
      const codeB = await issueEnrollmentCode(registry);
      expect(
        (
          await post(registry, '/registry/agent-online', {
            deviceId: otherDeviceId,
            ...enrollmentRegistration(codeB, {
              sessionId: 'session-other',
              signedDeviceId: otherDeviceId,
            }),
          })
        ).status
      ).toBe(200);

      (state.storage.put as jest.Mock).mockClear();
      const grantRes = await post(registry, '/registry/grant-update', {
        deviceId,
        sessionId: 'session-1',
        state: 'active',
        grant: activeGrant(),
      });
      expect(grantRes.status).toBe(200);
      expect(state.storage.put).toHaveBeenCalledTimes(1);
      expect((state.storage.put as jest.Mock).mock.calls[0]?.[0]).toBe(deviceStorageKey(deviceId));
      expect(storedValues[registryKey]).toBeUndefined();
      expect(storedValues[deviceStorageKey(otherDeviceId)]).toMatchObject({
        deviceId: otherDeviceId,
        connected: true,
      });

      (state.storage.delete as jest.Mock).mockClear();
      const resetRes = await post(registry, '/registry/admin-reset-device', { deviceId });
      expect(resetRes.status).toBe(200);
      expect(state.storage.delete).toHaveBeenCalledWith(deviceStorageKey(deviceId));
      expect(storedValues[deviceStorageKey(deviceId)]).toBeUndefined();
      expect(storedValues[deviceStorageKey(otherDeviceId)]).toBeDefined();
    });

    it('lazily migrates legacy device_registry in 128-key chunks, preserves newer sharded entries, and stays idempotent', async () => {
      const now = Date.now();
      const legacyDevices = Array.from({ length: 260 }, (_, idx) => {
        const id = `MAC_${idx.toString(16).toUpperCase().padStart(32, '0')}`;
        return {
          deviceId: id,
          displayName: `Legacy Mac ${idx}`,
          connected: idx % 2 === 0,
          liveSessionId: `legacy-${idx}`,
          lastSeen: now - idx,
          clientGrants: [
            activeGrant({
              grantId: `grant-${idx}`,
              deviceId: id,
              tokenHash: `hash-${idx}`,
            }),
          ],
        };
      });
      const firstId = legacyDevices[0]!.deviceId;
      // Simulate partial prior migration where device 0 already has a newer sharded record.
      const storedValues: Record<string, any> = {
        [registryKey]: legacyDevices,
        [deviceStorageKey(firstId)]: {
          ...legacyDevices[0],
          displayName: 'Newer Sharded Mac 0',
          connected: false,
        },
      };

      const state = createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, storedValues);
      const registry = new SessionManagerDO(state, {} as Env);
      await tick();

      const statusRes = await registry.fetch(new Request('http://session/registry/status'));
      expect(statusRes.status).toBe(200);
      expect(await statusRes.json()).toEqual({
        success: true,
        totalDevices: 260,
        activeDevices: 129,
        totalSessions: 260,
        activeConnections: 129,
      });

      // Legacy key deleted; 259 missing devices migrated in 3 chunks (128 + 128 + 3).
      expect(storedValues[registryKey]).toBeUndefined();
      expect(state.storage.delete).toHaveBeenCalledWith(registryKey);
      const putCalls = (state.storage.put as jest.Mock).mock.calls;
      expect(putCalls).toHaveLength(3);
      for (const [arg] of putCalls) {
        expect(Object.keys(arg).length).toBeLessThanOrEqual(
          SESSION_CONSTANTS.STORAGE_PUT_BATCH_SIZE
        );
      }
      // Newer sharded entry was NOT overwritten by stale legacy entry.
      expect(storedValues[deviceStorageKey(firstId)].displayName).toBe('Newer Sharded Mac 0');
      expect(storedValues[deviceStorageKey(legacyDevices[259]!.deviceId)].displayName).toBe(
        'Legacy Mac 259'
      );

      // Re-instantiating DO after migration performs zero migration writes or deletes.
      const reloadState = createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, storedValues);
      const reloaded = new SessionManagerDO(reloadState, {} as Env);
      await tick();
      const reloadedDevice = await reloaded.fetch(
        new Request(`http://session/registry/device?device_id=${firstId}`)
      );
      expect(reloadedDevice.status).toBe(200);
      expect(await reloadedDevice.json()).toMatchObject({
        success: true,
        found: true,
        device: {
          deviceId: firstId,
          displayName: 'Newer Sharded Mac 0',
          connected: false,
        },
      });
      expect(reloadState.storage.put).not.toHaveBeenCalled();
      expect(reloadState.storage.delete).not.toHaveBeenCalled();
    });

    it('keeps MCP and control command secondary indexes consistent across grant issue, revoke, expiry, re-issue, and reset', async () => {
      const now = Date.now();
      const sharedToken = 'cicada_tk_indexed_shared_token';
      const sharedHash = createHash('sha256').update(sharedToken).digest('base64url');
      const expiredToken = 'cicada_tk_indexed_expired_token';
      const expiredHash = createHash('sha256').update(expiredToken).digest('base64url');

      const storedValues: Record<string, any> = {
        [deviceStorageKey(deviceId)]: {
          deviceId,
          displayName: 'Alpha Mac',
          connected: true,
          liveSessionId: 'sess-a',
          agentIdentityPublicKey: publicKey,
          lastSeen: now - 1000,
          clientGrants: [
            activeGrant({
              grantId: 'g-a-expired',
              deviceId,
              tokenHash: expiredHash,
              expiresAt: now - 10,
              allowedCommands: ['ping'],
            }),
          ],
        },
        [deviceStorageKey(otherDeviceId)]: {
          deviceId: otherDeviceId,
          displayName: 'Beta Mac',
          connected: true,
          liveSessionId: 'sess-b',
          agentIdentityPublicKey: publicKey,
          lastSeen: now,
          clientGrants: [],
        },
      };
      const registry = createRegistry(storedValues);
      await tick();

      // Expired grant indexed on load returns 403 grant_expired on both MCP and control command.
      const mcpExpired = await post(
        registry,
        '/registry/mcp/authorized-devices',
        {},
        { Authorization: `Bearer ${expiredToken}` }
      );
      expect(mcpExpired.status).toBe(403);
      expect(await mcpExpired.json()).toMatchObject({ code: 'grant_expired' });

      const cmdExpired = await post(
        registry,
        '/v1/control/command',
        { device_id: deviceId, command: 'ping', request_id: 'req-exp' },
        { Authorization: `Bearer ${expiredToken}` }
      );
      expect(cmdExpired.status).toBe(403);
      expect(await cmdExpired.json()).toMatchObject({ code: 'grant_expired' });

      // Grant shared token on both devices (with two active grants on device A to verify command merging).
      expect(
        (
          await post(registry, '/registry/grant-update', {
            deviceId,
            sessionId: 'sess-a',
            state: 'active',
            grant: activeGrant({
              grantId: 'g-a-1',
              deviceId,
              tokenHash: sharedHash,
              allowedCommands: ['ping'],
              expiresAt: now + 60_000,
            }),
          })
        ).status
      ).toBe(200);
      expect(
        (
          await post(registry, '/registry/grant-update', {
            deviceId,
            sessionId: 'sess-a',
            state: 'active',
            grant: activeGrant({
              grantId: 'g-a-2',
              deviceId,
              tokenHash: sharedHash,
              allowedCommands: ['status'],
              expiresAt: now + 120_000,
            }),
          })
        ).status
      ).toBe(200);
      expect(
        (
          await post(registry, '/registry/grant-update', {
            deviceId: otherDeviceId,
            sessionId: 'sess-b',
            state: 'active',
            grant: activeGrant({
              grantId: 'g-b-1',
              deviceId: otherDeviceId,
              tokenHash: sharedHash,
              allowedCommands: ['ping'],
              expiresAt: now + 60_000,
            }),
          })
        ).status
      ).toBe(200);

      // MCP returns both devices sorted by lastSeen descending, with merged commands and max expiresAt.
      const mcpList = await post(
        registry,
        '/registry/mcp/authorized-devices',
        {},
        { Authorization: `Bearer ${sharedToken}` }
      );
      expect(mcpList.status).toBe(200);
      const mcpListBody = (await mcpList.json()) as { ok: boolean; total: number; devices: any[] };
      expect(mcpListBody.total).toBe(2);
      expect(mcpListBody.devices.map(d => d.device_id)).toEqual([deviceId, otherDeviceId]);
      expect(mcpListBody.devices[0]).toMatchObject({
        device_id: deviceId,
        allowed_commands: ['ping', 'status'],
        expires_at: now + 120_000,
      });

      // Revoke all grants for sharedToken on device A -> MCP returns only device B.
      await post(registry, '/registry/grant-update', {
        deviceId,
        sessionId: 'sess-a',
        state: 'revoked',
        grant: { grantId: 'g-a-1' },
      });
      await post(registry, '/registry/grant-update', {
        deviceId,
        sessionId: 'sess-a',
        state: 'revoked',
        grant: { grantId: 'g-a-2' },
      });
      const mcpAfterRevokeA = await post(
        registry,
        '/registry/mcp/authorized-devices',
        {},
        { Authorization: `Bearer ${sharedToken}` }
      );
      expect(mcpAfterRevokeA.status).toBe(200);
      expect(((await mcpAfterRevokeA.json()) as any).devices.map((d: any) => d.device_id)).toEqual([
        otherDeviceId,
      ]);

      // Control command against device A sees grant_revoked (403).
      const cmdRevokedA = await post(
        registry,
        '/v1/control/command',
        { device_id: deviceId, command: 'ping', request_id: 'req-rev-a' },
        { Authorization: `Bearer ${sharedToken}` }
      );
      expect(cmdRevokedA.status).toBe(403);
      expect(await cmdRevokedA.json()).toMatchObject({ code: 'grant_revoked' });

      // Reset device B -> secondary index removes device B; MCP now sees only revoked device A -> 403 grant_revoked.
      await post(registry, '/registry/admin-reset-device', { deviceId: otherDeviceId });
      const mcpAfterResetB = await post(
        registry,
        '/registry/mcp/authorized-devices',
        {},
        { Authorization: `Bearer ${sharedToken}` }
      );
      expect(mcpAfterResetB.status).toBe(403);
      expect(await mcpAfterResetB.json()).toMatchObject({ code: 'grant_revoked' });

      // Re-issuing a new active grant for the same sharedToken on device A immediately restores access.
      await post(registry, '/registry/grant-update', {
        deviceId,
        sessionId: 'sess-a',
        state: 'active',
        grant: activeGrant({
          grantId: 'g-a-reissued',
          deviceId,
          tokenHash: sharedHash,
          allowedCommands: ['ping'],
          expiresAt: now + 180_000,
        }),
      });
      const mcpReissued = await post(
        registry,
        '/registry/mcp/authorized-devices',
        {},
        { Authorization: `Bearer ${sharedToken}` }
      );
      expect(mcpReissued.status).toBe(200);
      expect(((await mcpReissued.json()) as any).devices).toEqual([
        expect.objectContaining({
          device_id: deviceId,
          grant_id: 'g-a-reissued',
        }),
      ]);

      // Resetting device A clears its token index entries completely -> 401 invalid_token.
      await post(registry, '/registry/admin-reset-device', { deviceId });
      const mcpAfterResetAll = await post(
        registry,
        '/registry/mcp/authorized-devices',
        {},
        { Authorization: `Bearer ${sharedToken}` }
      );
      expect(mcpAfterResetAll.status).toBe(401);
      expect(await mcpAfterResetAll.json()).toMatchObject({ code: 'invalid_token' });
    });

    it('serves GET /registry/device?device_id=X directly without leaking sensitive fields', async () => {
      const now = Date.now();
      const registry = createRegistry({
        [deviceStorageKey(deviceId)]: {
          deviceId,
          displayName: 'Studio Mac',
          connected: true,
          connectedAt: now - 5_000,
          lastPing: now - 100,
          lastSeen: now - 100,
          agentIdentityPublicKey: publicKey,
          clientGrants: [activeGrant()],
          ipAddress: '203.0.113.10',
          userAgent: 'SecretAgent/1.0',
        },
      });
      await tick();

      const missing = await registry.fetch(new Request('http://session/registry/device'));
      expect(missing.status).toBe(400);

      // Normalizes lowercase device_id and strips sensitive fields.
      const hit = await registry.fetch(
        new Request(`http://session/registry/device?device_id=${deviceId.toLowerCase()}`)
      );
      expect(hit.status).toBe(200);
      const hitBody = (await hit.json()) as any;
      expect(hitBody).toEqual({
        success: true,
        found: true,
        device: {
          deviceId,
          displayName: 'Studio Mac',
          connected: true,
          connectedAt: now - 5_000,
          lastPing: now - 100,
          uptime: 5_000,
        },
      });
      expect(hitBody.device).not.toHaveProperty('clientGrants');
      expect(hitBody.device).not.toHaveProperty('agentIdentityPublicKey');
      expect(hitBody.device).not.toHaveProperty('ipAddress');
      expect(hitBody.device).not.toHaveProperty('userAgent');

      const miss = await registry.fetch(
        new Request(`http://session/registry/device?device_id=${otherDeviceId}`)
      );
      expect(miss.status).toBe(200);
      expect(await miss.json()).toEqual({
        success: true,
        found: false,
        device: { deviceId: otherDeviceId, connected: false },
      });
    });

    it('caps usedRegistrationNonces with oldest-first eviction and throttles full sweeps while honoring lazy expiry', async () => {
      const baseNow = Date.now();
      const registry = new SessionManagerDO(
        createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, {
          [deviceStorageKey(deviceId)]: {
            deviceId,
            connected: false,
            agentIdentityPublicKey: publicKey,
            lastSeen: baseNow,
          },
        }),
        {} as Env,
        {
          maxUsedRegistrationNonces: 3,
          noncePruneIntervalMs: 5_000,
        }
      );
      await tick();

      const nonceMap = (registry as unknown as { usedRegistrationNonces: Map<string, number> })
        .usedRegistrationNonces;

      // Register 4 distinct nonces at baseNow: cap=3 must evict nonce-1 (oldest) and retain 2, 3, 4.
      for (const n of ['nonce-1', 'nonce-2', 'nonce-3', 'nonce-4']) {
        const res = await registerOnline(registry, await signedRegistration(`s-${n}`, n, baseNow));
        expect(res.status).toBe(200);
      }
      expect(nonceMap.size).toBe(3);
      expect(nonceMap.has(`${deviceId}|agent|nonce-1`)).toBe(false);
      expect(nonceMap.has(`${deviceId}|agent|nonce-2`)).toBe(true);
      expect(nonceMap.has(`${deviceId}|agent|nonce-3`)).toBe(true);
      expect(nonceMap.has(`${deviceId}|agent|nonce-4`)).toBe(true);

      // Replaying retained nonce-4 is rejected with 409.
      const replay = await registerOnline(
        registry,
        await signedRegistration('s-nonce-4', 'nonce-4', baseNow)
      );
      expect(replay.status).toBe(409);

      // Seed an already-expired nonce and check within the 5s throttle window:
      // full sweep is throttled, yet lazy per-key expiry allows reusing the expired nonce key cleanly.
      const nearNow = baseNow + 1_000;
      (Date.now as unknown as jest.Mock).mockReturnValue(nearNow);
      nonceMap.delete(`${deviceId}|agent|nonce-2`);
      nonceMap.set(`${deviceId}|agent|expired-lazy`, nearNow - 1);
      const lazyReuse = await registerOnline(
        registry,
        await signedRegistration('s-lazy', 'expired-lazy', nearNow)
      );
      expect(lazyReuse.status).toBe(200);

      // Advance past nonce expiry AND past 5s prune interval -> full sweep drops expired nonces.
      const farNow = baseNow + SESSION_CONSTANTS.AGENT_REGISTRATION_SKEW + 10_000;
      (Date.now as unknown as jest.Mock).mockReturnValue(farNow);
      const afterSweep = await registerOnline(
        registry,
        await signedRegistration('s-fresh', 'nonce-fresh', farNow)
      );
      expect(afterSweep.status).toBe(200);
      expect(nonceMap.size).toBe(1);
      expect(nonceMap.has(`${deviceId}|agent|nonce-fresh`)).toBe(true);
    });
  });
});
