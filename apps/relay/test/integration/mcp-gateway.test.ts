/**
 * Streamable HTTP MCP Gateway 集成测试
 * 验证多设备授权隔离、10 个受控能力工具、禁止任意 Shell 与离线 fail-fast。
 */

import { CicadaRelayApp } from '../../src/presentation/app';
import { MCP_TOOL_DEFINITIONS } from '../../src/presentation/mcp/mcp-gateway';
import type { Env } from '../../src/types';

describe('MCP Gateway Integration Tests', () => {
  const validDeviceA = 'MAC_0123456789ABCDEF0123456789ABCDEF';
  const validDeviceB = 'MAC_FEDCBA9876543210FEDCBA9876543210';
  const validToken = 'Bearer cicada_tk_test_token_123456';

  let app: CicadaRelayApp;
  let mockCtx: ExecutionContext;

  beforeEach(() => {
    app = new CicadaRelayApp({
      ENABLE_CORS: 'false',
      RATE_LIMIT_ENABLED: 'false',
      DEBUG_MODE: 'false',
      CICADA_SESSIONS: {} as any,
    });
    mockCtx = {
      waitUntil: () => {},
      passThroughOnException: () => {},
    } as any;
  });

  const makeEnv = (handler: (request: Request) => Promise<Response> | Response): Env => {
    const registryStub = {
      fetch: (input: RequestInfo) => {
        const req = typeof input === 'string' ? new Request(input) : input;
        return Promise.resolve(handler(req));
      },
    };
    return {
      ENABLE_CORS: 'false',
      RATE_LIMIT_ENABLED: 'false',
      DEBUG_MODE: 'false',
      CICADA_SESSIONS: {
        idFromName: (name: string) => ({ name }),
        get: () => registryStub,
      } as any,
    };
  };

  const postMcp = (
    env: Env,
    body: unknown,
    authorization?: string
  ): Promise<Response> => {
    const headers: Record<string, string> = { 'Content-Type': 'application/json' };
    if (authorization) {
      headers.Authorization = authorization;
    }
    return app.handle(
      new Request('http://localhost/mcp', {
        method: 'POST',
        headers,
        body: JSON.stringify(body),
      }),
      env,
      mockCtx
    );
  };

  it('handles initialize and tools/list returning the exact 10 capability-scoped tools', async () => {
    const env = makeEnv(() => Response.json({ ok: true }));

    const initRes = await postMcp(env, { jsonrpc: '2.0', id: 1, method: 'initialize', params: {} });
    expect(initRes.status).toBe(200);
    const initJson = (await initRes.json()) as any;
    expect(initJson.result.serverInfo.name).toBe('cicada-relay-mcp');

    const listRes = await postMcp(env, { jsonrpc: '2.0', id: 2, method: 'tools/list' });
    expect(listRes.status).toBe(200);
    const listJson = (await listRes.json()) as any;
    expect(listJson.result.tools).toHaveLength(10);
    expect(listJson.result.tools.map((t: any) => t.name)).toEqual(
      MCP_TOOL_DEFINITIONS.map(t => t.name)
    );
  });

  it('rejects unauthenticated tools/call and rejects missing device_id on device tools', async () => {
    const env = makeEnv(() => Response.json({ ok: true }));

    const unauth = await postMcp(env, {
      jsonrpc: '2.0',
      id: 3,
      method: 'tools/call',
      params: { name: 'device.list', arguments: {} },
    });
    expect(unauth.status).toBe(401);

    const missingDevice = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 4,
        method: 'tools/call',
        params: { name: 'work_session.start', arguments: { lease_minutes: 120 } },
      },
      validToken
    );
    expect(missingDevice.status).toBe(400);
    const missingBody = (await missingDevice.json()) as any;
    expect(missingBody.error.data.code).toBe('invalid_device_id');
  });

  it('rejects arbitrary shell tools and invalid test_run profiles', async () => {
    const env = makeEnv(() => Response.json({ ok: true }));

    const unknownTool = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 5,
        method: 'tools/call',
        params: { name: 'shell.exec', arguments: { device_id: validDeviceA, cmd: 'whoami' } },
      },
      validToken
    );
    expect(unknownTool.status).toBe(400);
    const unknownBody = (await unknownTool.json()) as any;
    expect(unknownBody.error.data.code).toBe('tool_not_allowed');

    const badProfile = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 6,
        method: 'tools/call',
        params: {
          name: 'test_run.start',
          arguments: { device_id: validDeviceA, profile: 'bash' },
        },
      },
      validToken
    );
    expect(badProfile.status).toBe(400);
    const badProfileBody = (await badProfile.json()) as any;
    expect(badProfileBody.error.data.code).toBe('invalid_test_profile');
  });

  it('lists only authorized devices and dispatches work_session/test_run to target device', async () => {
    const dispatched: Array<{ pathname: string; body: any }> = [];
    const env = makeEnv(async req => {
      const url = new URL(req.url);
      if (url.pathname === '/registry/mcp/authorized-devices') {
        return Response.json({
          ok: true,
          devices: [
            {
              device_id: validDeviceA,
              connected: true,
              last_seen: Date.now(),
              grant_id: 'g-1',
              allowed_commands: ['status', 'work_session_start', 'test_run_start'],
              expires_at: Date.now() + 60_000,
            },
          ],
        });
      }
      if (url.pathname === '/v1/control/command') {
        const body = await req.json();
        dispatched.push({ pathname: url.pathname, body });
        if ((body as any).device_id === validDeviceB) {
          return Response.json(
            { ok: false, code: 'agent_unavailable', error: 'Agent is not online.' },
            { status: 503 }
          );
        }
        return Response.json({
          ok: true,
          command: (body as any).command,
          message: 'ok',
          data: { test_session_id: 'tst_12345678', state: 'running' },
          latency_ms: 14,
        });
      }
      return Response.json({ ok: false }, { status: 404 });
    });

    const listRes = await postMcp(
      env,
      { jsonrpc: '2.0', id: 7, method: 'tools/call', params: { name: 'device.list', arguments: {} } },
      validToken
    );
    expect(listRes.status).toBe(200);
    const listBody = (await listRes.json()) as any;
    expect(listBody.result.isError).toBe(false);
    expect(listBody.result.structuredContent.devices).toHaveLength(1);
    expect(listBody.result.structuredContent.devices[0].device_id).toBe(validDeviceA);

    const runRes = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 8,
        method: 'tools/call',
        params: {
          name: 'test_run.start',
          arguments: { device_id: validDeviceA, profile: 'swiftpm', filter: 'PrivacyShieldTests' },
        },
      },
      validToken
    );
    expect(runRes.status).toBe(200);
    const runBody = (await runRes.json()) as any;
    expect(runBody.result.isError).toBe(false);
    expect(dispatched[0].body.command).toBe('test_run_start');
    expect(dispatched[0].body.params).toEqual({
      profile: 'swiftpm',
      filter: 'PrivacyShieldTests',
    });

    const offlineRes = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 9,
        method: 'tools/call',
        params: {
          name: 'device.status',
          arguments: { device_id: validDeviceB },
        },
      },
      validToken
    );
    expect(offlineRes.status).toBe(200);
    const offlineBody = (await offlineRes.json()) as any;
    expect(offlineBody.result.isError).toBe(true);
    expect(offlineBody.result.structuredContent.code).toBe('agent_unavailable');
  });

  it('handles unified POST /v1/control/command with action/arguments, scope checks, and fail-fast deadlines', async () => {
    const dispatched: any[] = [];
    const env = makeEnv(async req => {
      const url = new URL(req.url);
      if (url.pathname === '/v1/control/command') {
        const body = await req.json();
        dispatched.push(body);
        return Response.json({
          ok: true,
          command: (body as any).command,
          message: 'ok',
          data: { status: 'running' },
        });
      }
      return Response.json({ ok: false }, { status: 404 });
    });

    // Reject expired deadline immediately (no offline queueing).
    const expiredRes = await app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: validToken },
        body: JSON.stringify({
          device_id: validDeviceA,
          action: 'test_run_status',
          test_session_id: 'tst_expired',
          deadline: Date.now() - 1000,
        }),
      }),
      env,
      mockCtx
    );
    expect(expiredRes.status).toBe(408);
    expect(((await expiredRes.json()) as any).code).toBe('request_deadline_exceeded');

    // Reject mismatched scope.
    const badScopeRes = await app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: validToken },
        body: JSON.stringify({
          device_id: validDeviceA,
          action: 'lock',
          scope: 'read:status',
        }),
      }),
      env,
      mockCtx
    );
    expect(badScopeRes.status).toBe(403);
    expect(((await badScopeRes.json()) as any).code).toBe('scope_mismatch');

    // Forward valid unified ControlRequest cleanly.
    const okRes = await app.handle(
      new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Authorization: validToken },
        body: JSON.stringify({
          request_id: 'req-ctrl-1',
          client_id: 'ios-16-pro',
          device_id: validDeviceA,
          action: 'test_run_logs',
          scope: 'read:test_logs',
          arguments: { cursor: 10, limit: 40 },
          test_session_id: 'tst_abc123',
          deadline: Date.now() + 30_000,
        }),
      }),
      env,
      mockCtx
    );
    expect(okRes.status).toBe(200);
    expect(dispatched).toHaveLength(1);
    expect(dispatched[0]).toEqual({
      device_id: validDeviceA,
      command: 'test_run_logs',
      request_id: 'req-ctrl-1',
      client_id: 'ios-16-pro',
      scope: 'read:test_logs',
      params: { cursor: 10, limit: 40, test_session_id: 'tst_abc123' },
    });
  });
});
