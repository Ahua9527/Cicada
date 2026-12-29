import { readFileSync } from 'node:fs';
import { CicadaRelayApp } from '../../src/presentation/app';
import { SessionManagerDO } from '../../src/infrastructure/persistence';
import { SESSION_CONSTANTS } from '../../src/config/constants';
import type { Env } from '../../src/types';

describe('Controls-only relay transport', () => {
  const token = 'cicada_tk_test_token';
  const tokenHash = Buffer.from('token-hash').toString('base64url');
  const deviceId = 'MAC_1234567890ABCDEF1234567890ABCDEF';
  const digestBytes = (value: string): ArrayBuffer => {
    const buffer = Buffer.from(value);
    return buffer.buffer.slice(buffer.byteOffset, buffer.byteOffset + buffer.byteLength);
  };

  const createMockState = (name?: string, storedValues: Record<string, unknown> = {}): DurableObjectState =>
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
    const socket = {
      accept: jest.fn(),
      send: jest.fn(),
      close: jest.fn(),
      addEventListener: jest.fn((type: string, listener: (event: any) => void) => {
        const current = listeners.get(type) ?? [];
        current.push(listener);
        listeners.set(type, current);
      }),
      emit(type: string, event: any = {}) {
        for (const listener of listeners.get(type) ?? []) {
          listener(event);
        }
      },
    };

    return socket;
  };

  const createEnv = (
    registry?: SessionManagerDO | (() => SessionManagerDO | undefined),
    rooms = new Map<string, SessionManagerDO>()
  ): Env => ({
    ENABLE_CORS: 'false',
    RATE_LIMIT_ENABLED: 'false',
    DEBUG_MODE: 'false',
    CICADA_SESSIONS: {
      idFromName: jest.fn((name: string) => ({ name })),
      get: jest.fn((id: { name: string }) => {
        const registryInstance = typeof registry === 'function' ? registry() : registry;
        if (id.name === SESSION_CONSTANTS.REGISTRY_DO_NAME && registryInstance) {
          return registryInstance;
        }
        if (!rooms.has(id.name)) {
          rooms.set(id.name, new SessionManagerDO(createMockState(id.name), {} as Env));
        }
        return rooms.get(id.name);
      }),
    } as any,
  });

  beforeEach(() => {
    (global.crypto.subtle.digest as jest.Mock).mockResolvedValue(digestBytes('token-hash'));
  });

  /** 一台已登记且在线的设备：登记流程由 session-manager-do 测试覆盖，这里只测快捷指令转发。 */
  const createOnlineRegistry = async (
    env: Env,
    liveSessionId: string,
    storedValues: Record<string, unknown> = {}
  ) => {
    storedValues[SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY] = [
      {
        deviceId,
        connected: true,
        liveSessionId,
        agentIdentityPublicKey: 'agent-public-key',
        lastSeen: Date.now(),
      },
    ];
    const registry = new SessionManagerDO(
      createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, storedValues),
      env
    );
    await new Promise(resolve => setTimeout(resolve, 0));
    return registry;
  };

  const loadTransportFixture = (name: string): any =>
    JSON.parse(
      readFileSync(
        new URL(`../../../../packages/shared/protocol/fixtures/${name}.json`, import.meta.url),
        'utf8'
      )
    );

  const expectKeys = (value: Record<string, unknown>, keys: string[]) => {
    expect(Object.keys(value).sort()).toEqual([...keys].sort());
  };

  const executeFixtureResult = async (result: any) => {
    const session = new SessionManagerDO(createMockState('fixture-session'), {} as Env);
    const agent = createMockSocket();
    await session.addRelaySocket('fixture-session', agent as unknown as WebSocket, {
      deviceId,
      agentIdentityPublicKey: 'fixture-public-key',
    });
    const responsePromise = session.fetch(
      new Request('http://session/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({
          requestId: 'fixture-request-1',
          grantId: 'fixture-grant-1',
          command: 'ping',
          params: { value: 'fixture-input' },
        }),
      })
    );
    await new Promise((resolve) => setTimeout(resolve, 0));
    const command = agent.send.mock.calls
      .map(([raw]) => JSON.parse(raw as string))
      .find((message) => message.type === 'control_command');
    agent.emit('message', {
      data: JSON.stringify({
        ...result,
        id: command.id,
        data: { ...result.data, requestId: command.data.requestId },
      }),
    });
    return { command, response: await responsePromise };
  };

  it('emits the shared control_command wire shape', async () => {
    const fixture = loadTransportFixture('control_command');
    const { command, response } = await executeFixtureResult(
      loadTransportFixture('control_result_success')
    );
    expect(response.status).toBe(200);
    expect(command.id).toEqual(expect.any(String));
    expect(command.id).not.toBe('fixture-request-1');
    expect(command.data.requestId).toBe(command.id);
    expect(command.sent_at).toEqual(expect.any(Number));
    expect({
      ...command,
      id: 'fixture-request-1',
      sent_at: 1704067200000,
      data: { ...command.data, requestId: 'fixture-request-1' },
    }).toEqual(fixture);
  });

  for (const [name, status] of [
    ['success', 200],
    ['failure', 403],
  ] as const) {
    it(`maps the shared control_result ${name} to HTTP`, async () => {
      const fixture = loadTransportFixture(`control_result_${name}`);
      expectKeys(fixture, ['type', 'id', 'from', 'sent_at', 'data']);
      expect(fixture.type).toBe('control_result');
      expect(fixture.id).toBe(fixture.data.requestId);
      expect(fixture.from).toBe('agent');
      expect(fixture.sent_at).toEqual(expect.any(Number));
      expectKeys(fixture.data, [
        'requestId',
        'command',
        'ok',
        'success',
        'message',
        'data',
        ...(name === 'failure' ? ['code', 'error'] : []),
      ]);
      expectKeys(fixture.data.data, [name === 'success' ? 'value' : 'reason']);
      const { response } = await executeFixtureResult(fixture);
      expect(response.status).toBe(status);
      const body = (await response.json()) as any;
      expect(body).toEqual({
        ok: fixture.data.ok,
        success: fixture.data.success,
        request_id: fixture.data.requestId,
        command: fixture.data.command,
        message: fixture.data.message,
        data: fixture.data.data,
        latency_ms: expect.any(Number),
        timestamp: expect.any(Number),
        ...(name === 'failure' ? { code: fixture.data.code, error: fixture.data.error } : {}),
      });
      expect(body.data.latency_ms).toBeUndefined();
    });
  }

  it('fails a control_result without an explicit ok field', async () => {
    const fixture = loadTransportFixture('control_result_success');
    delete fixture.data.ok;
    const { response } = await executeFixtureResult(fixture);
    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({ ok: false, success: true, message: 'pong' });
  });

  it('accepts the shared grant_update and emits the shared ack', async () => {
    const fixture = loadTransportFixture('grant_update');
    const ackFixture = loadTransportFixture('grant_update_ack');
    expectKeys(fixture, ['type', 'from', 'sent_at', 'data']);
    expect(fixture.type).toBe('grant_update');
    expect(fixture.from).toBe('agent');
    expect(fixture.sent_at).toEqual(expect.any(Number));
    expectKeys(fixture.data, ['state', 'grant']);
    expectKeys(fixture.data.grant, [
      'grantId',
      'deviceId',
      'name',
      'tokenHash',
      'tokenPreview',
      'allowedCommands',
      'expiresAt',
      'createdAt',
      'updatedAt',
    ]);
    const storedValues: Record<string, any> = {};
    const registryRef: { current?: SessionManagerDO } = {};
    const env = createEnv(() => registryRef.current);
    registryRef.current = await createOnlineRegistry(env, 'fixture-session', storedValues);
    const session = new SessionManagerDO(createMockState('fixture-session'), env);
    const agent = createMockSocket();
    await session.addRelaySocket('fixture-session', agent as unknown as WebSocket, { deviceId });
    agent.emit('message', { data: JSON.stringify(fixture) });
    await new Promise((resolve) => setTimeout(resolve, 0));
    const ack = agent.send.mock.calls
      .map(([raw]) => JSON.parse(raw as string))
      .find((message) => message.type === 'grant_update_ack');
    expect(ack.sent_at).toEqual(expect.any(Number));
    expect({ ...ack, sent_at: 1704067200000 }).toEqual(ackFixture);
    const record =
      storedValues[`${SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY_PREFIX}${deviceId}`];
    expect(record.clientGrants).toEqual([fixture.data.grant]);
    expect(storedValues[SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY]).toBeUndefined();
  });

  it('does not register removed legacy public routes', async () => {
    const env = createEnv();
    const app = new CicadaRelayApp(env);
    const ctx = {
      waitUntil: jest.fn(),
      passThroughOnException: jest.fn(),
    } as any;

    for (const path of [
      '/send',
      '/api/command',
      '/v1/pairing/code/resolve',
      '/v1/trusted/device/connect',
      '/ws',
      '/api/devices',
      '/api/sessions',
    ]) {
      const response = await app.handle(
        new Request(`http://localhost${path}`, {
          method: path === '/ws' || path.includes('devices') || path.includes('sessions') ? 'GET' : 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: path === '/ws' || path.includes('devices') || path.includes('sessions') ? undefined : '{}',
        }),
        env,
        ctx
      );
      const body = (await response.json()) as any;

      expect(response.status).toBe(404);
      expect(body).toMatchObject({
        ok: false,
        error: 'API endpoint not found',
        path,
      });
    }
  });

  it('accepts agent relay sockets without x-role', async () => {
    const env = createEnv();
    const app = new CicadaRelayApp(env);
    const ctx = { waitUntil: jest.fn(), passThroughOnException: jest.fn() } as any;

    const wsResponse = await app.handle(
      new Request('http://localhost/relay/session-live-1', {
        method: 'GET',
        headers: {
          Upgrade: 'websocket',
          'x-device-id': deviceId,
          'x-agent-identity-public-key': 'agent-public-key',
        },
      }),
      env,
      ctx
    );

    // 与 Workers 一致返回 101；只有 Node 拒绝 101 时 createWebSocketResponse 才退回 200
    expect(wsResponse.status).toBe(101);
  });

  it('rejects agent relay sockets addressed to the registry room', async () => {
    const registry = new SessionManagerDO(
      createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME),
      {} as Env
    );
    const env = createEnv(registry);
    const app = new CicadaRelayApp(env);
    const ctx = { waitUntil: jest.fn(), passThroughOnException: jest.fn() } as any;
    const request = new Request(`http://localhost/relay/${SESSION_CONSTANTS.REGISTRY_DO_NAME}`, {
      method: 'GET',
      headers: {
        Upgrade: 'websocket',
        'x-device-id': deviceId,
        'x-agent-identity-public-key': 'agent-public-key',
      },
    });

    expect((await app.handle(request, env, ctx)).status).toBe(400);
    expect((await registry.fetch(request)).status).toBe(404);
  });

  it('executes a valid Controls token through the online agent session', async () => {
    const rooms = new Map<string, SessionManagerDO>();
    const registryRef: { current?: SessionManagerDO } = {};
    const env = createEnv(() => registryRef.current!, rooms);
    registryRef.current = await createOnlineRegistry(env, 'session-live-1');
    const session = new SessionManagerDO(createMockState('session-live-1'), env);
    rooms.set(deviceId, session);
    const agent = createMockSocket();

    await session.addRelaySocket('session-live-1', agent as unknown as WebSocket, { deviceId });

    agent.emit('message', {
      data: JSON.stringify({
        type: 'grant_update',
        from: 'agent',
        data: {
          state: 'active',
          grant: {
            grantId: 'grant-1',
            deviceId,
            name: 'iPhone Control',
            tokenHash,
            tokenPreview: 'cicada_tk_te...oken',
            allowedCommands: ['ping', 'status'],
            expiresAt: Date.now() + 60_000,
            createdAt: Date.now(),
            updatedAt: Date.now(),
          },
        },
      }),
    });
    await new Promise(resolve => setTimeout(resolve, 0));

    const app = new CicadaRelayApp(env);
    const requestPromise = app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${token}`,
        },
        body: JSON.stringify({
          device_id: deviceId,
          command: 'ping',
          request_id: 'req-1',
        }),
      }),
      env,
      { waitUntil: jest.fn(), passThroughOnException: jest.fn() } as any
    );
    await new Promise(resolve => setTimeout(resolve, 0));

    const [sentCommand] = agent.send.mock.calls
      .map(([raw]) => JSON.parse(raw as string))
      .filter(message => message.type === 'control_command');
    const internalRequestId = sentCommand.data.requestId;
    expect(internalRequestId).not.toBe('req-1');
    agent.emit('message', {
      data: JSON.stringify({
        type: 'control_result',
        id: internalRequestId,
        data: {
          requestId: internalRequestId,
          command: 'ping',
          ok: true,
          success: true,
          message: 'pong',
        },
      }),
    });

    const response = await requestPromise;
    expect(response.status).toBe(200);
    expect(await response.json()).toMatchObject({
      ok: true,
      request_id: 'req-1',
      command: 'ping',
      success: true,
      message: 'pong',
    });
  });

  it('keeps concurrent Controls commands independent when clients reuse request_id', async () => {
    const rooms = new Map<string, SessionManagerDO>();
    const registryRef: { current?: SessionManagerDO } = {};
    const env = createEnv(() => registryRef.current!, rooms);
    registryRef.current = await createOnlineRegistry(env, 'session-live-1');
    const session = new SessionManagerDO(createMockState('session-live-1'), env);
    rooms.set(deviceId, session);
    const agent = createMockSocket();

    await session.addRelaySocket('session-live-1', agent as unknown as WebSocket, { deviceId });

    agent.emit('message', {
      data: JSON.stringify({
        type: 'grant_update',
        from: 'agent',
        data: {
          state: 'active',
          grant: {
            grantId: 'grant-1',
            deviceId,
            name: 'iPhone Control',
            tokenHash,
            tokenPreview: 'cicada_tk_te...oken',
            allowedCommands: ['ping', 'status'],
            expiresAt: Date.now() + 60_000,
            createdAt: Date.now(),
            updatedAt: Date.now(),
          },
        },
      }),
    });
    await new Promise(resolve => setTimeout(resolve, 0));

    const app = new CicadaRelayApp(env);
    const postControl = (command: string) =>
      app.handle(
        new Request('http://localhost/v1/control/command', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token}`,
          },
          body: JSON.stringify({
            device_id: deviceId,
            command,
            request_id: 'req-shared',
          }),
        }),
        env,
        { waitUntil: jest.fn(), passThroughOnException: jest.fn() } as any
      );

    const firstRequest = postControl('ping');
    const secondRequest = postControl('status');
    await new Promise(resolve => setTimeout(resolve, 0));

    const sentCommands = agent.send.mock.calls
      .map(([raw]) => JSON.parse(raw as string))
      .filter(message => message.type === 'control_command');
    expect(sentCommands).toHaveLength(2);
    const firstInternalId = sentCommands[0].data.requestId;
    const secondInternalId = sentCommands[1].data.requestId;
    expect(firstInternalId).not.toBe('req-shared');
    expect(secondInternalId).not.toBe('req-shared');
    expect(firstInternalId).not.toBe(secondInternalId);

    agent.emit('message', {
      data: JSON.stringify({
        type: 'control_result',
        id: secondInternalId,
        data: {
          requestId: secondInternalId,
          command: 'status',
          ok: true,
          success: true,
          message: 'ready',
        },
      }),
    });
    agent.emit('message', {
      data: JSON.stringify({
        type: 'control_result',
        id: firstInternalId,
        data: {
          requestId: firstInternalId,
          command: 'ping',
          ok: true,
          success: true,
          message: 'pong',
        },
      }),
    });

    const firstResponse = await firstRequest;
    const secondResponse = await secondRequest;
    expect(firstResponse.status).toBe(200);
    expect(secondResponse.status).toBe(200);
    expect(await firstResponse.json()).toMatchObject({
      ok: true,
      request_id: 'req-shared',
      command: 'ping',
      message: 'pong',
    });
    expect(await secondResponse.json()).toMatchObject({
      ok: true,
      request_id: 'req-shared',
      command: 'status',
      message: 'ready',
    });
  });

  it('rejects malformed public Controls JSON as an invalid control command', async () => {
    const env = createEnv();
    const app = new CicadaRelayApp(env);
    const response = await app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${token}`,
        },
        body: '{',
      }),
      env,
      { waitUntil: jest.fn(), passThroughOnException: jest.fn() } as any
    );

    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({
      ok: false,
      code: 'invalid_control_command',
    });
  });

  it('rejects malformed internal control dispatch JSON as an invalid control command', async () => {
    const session = new SessionManagerDO(createMockState('session-live-1'), {} as Env);
    const response = await session.fetch(
      new Request('http://session/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: '{',
      })
    );

    expect(response.status).toBe(400);
    expect(await response.json()).toMatchObject({
      ok: false,
      code: 'invalid_control_command',
    });
  });

  it('returns 504 when the online agent does not answer a control command', async () => {
    const rooms = new Map<string, SessionManagerDO>();
    const registryRef: { current?: SessionManagerDO } = {};
    const env = createEnv(() => registryRef.current!, rooms);
    registryRef.current = await createOnlineRegistry(env, 'session-live-1');
    const session = new SessionManagerDO(createMockState('session-live-1'), env, {
      controlCommandTimeoutMs: 1,
    });
    rooms.set(deviceId, session);
    const agent = createMockSocket();
    await session.addRelaySocket('session-live-1', agent as unknown as WebSocket, { deviceId });
    agent.emit('message', {
      data: JSON.stringify({
        type: 'grant_update',
        from: 'agent',
        data: {
          state: 'active',
          grant: {
            grantId: 'grant-1',
            deviceId,
            name: 'iPhone Control',
            tokenHash,
            tokenPreview: 'cicada_tk_te...oken',
            allowedCommands: ['ping'],
            expiresAt: Date.now() + 60_000,
            createdAt: Date.now(),
            updatedAt: Date.now(),
          },
        },
      }),
    });
    await new Promise(resolve => setTimeout(resolve, 0));

    const app = new CicadaRelayApp(env);
    const response = await app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Authorization: `Bearer ${token}`,
        },
        body: JSON.stringify({ device_id: deviceId, command: 'ping', request_id: 'req-timeout' }),
      }),
      env,
      { waitUntil: jest.fn(), passThroughOnException: jest.fn() } as any
    );

    expect(agent.send).toHaveBeenCalledWith(expect.stringContaining('"type":"control_command"'));
    expect(response.status).toBe(504);
    expect(response.headers.get('X-Cicada-Public-Control-Error')).toBeNull();
    expect((await response.json()) as any).toMatchObject({
      ok: false,
      code: 'command_timeout',
      request_id: 'req-timeout',
    });
  });

  it('rejects invalid, expired, revoked, unauthorized, and offline control commands', async () => {
    const now = Date.now();
    const registryRef: { current?: SessionManagerDO } = {};
    const env = createEnv(() => registryRef.current!);
    const registry = new SessionManagerDO(
      createMockState(SESSION_CONSTANTS.REGISTRY_DO_NAME, {
        [SESSION_CONSTANTS.STORAGE_KEYS.DEVICE_REGISTRY]: [
          {
            deviceId,
            connected: false,
            liveSessionId: 'session-live-1',
            lastSeen: now,
            clientGrants: [
              {
                grantId: 'grant-1',
                deviceId,
                name: 'active',
                tokenHash,
                tokenPreview: 'preview',
                allowedCommands: ['ping'],
                expiresAt: now + 60_000,
                createdAt: now,
                updatedAt: now,
              },
              {
                grantId: 'grant-expired',
                deviceId,
                name: 'expired',
                tokenHash: Buffer.from('expired-hash').toString('base64url'),
                tokenPreview: 'preview',
                allowedCommands: ['ping'],
                expiresAt: now - 1,
                createdAt: now,
                updatedAt: now,
              },
              {
                grantId: 'grant-revoked',
                deviceId,
                name: 'revoked',
                tokenHash: Buffer.from('revoked-hash').toString('base64url'),
                tokenPreview: 'preview',
                allowedCommands: ['ping'],
                expiresAt: now + 60_000,
                revokedAt: now,
                createdAt: now,
                updatedAt: now,
              },
            ],
          },
        ],
      }),
      env,
      { agentAbsenceGraceMs: 1 }
    );
    registryRef.current = registry;
    const app = new CicadaRelayApp(env);
    const ctx = { waitUntil: jest.fn(), passThroughOnException: jest.fn() } as any;

    const post = async (hashBytes: string, command = 'ping') => {
      (global.crypto.subtle.digest as jest.Mock).mockResolvedValueOnce(digestBytes(hashBytes));
      return app.handle(
        new Request('http://localhost/v1/control/command', {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token}`,
          },
          body: JSON.stringify({ device_id: deviceId, command, request_id: hashBytes }),
        }),
        env,
        ctx
      );
    };

    expect(((await (await post('unknown')).json()) as any).code).toBe('invalid_token');
    expect(((await (await post('expired-hash')).json()) as any).code).toBe('grant_expired');
    expect(((await (await post('revoked-hash')).json()) as any).code).toBe('grant_revoked');
    expect(((await (await post('token-hash', 'lock')).json()) as any).code).toBe('command_not_allowed');
    const offline = await post('token-hash');
    expect(offline.status).toBe(503);
    expect(offline.headers.get('X-Cicada-Public-Control-Error')).toBeNull();
    expect((await offline.json()) as any).toMatchObject({
      ok: false,
      code: 'agent_unavailable',
      request_id: 'token-hash',
    });
  });
});
