/**
 * Streamable HTTP MCP Gateway 集成测试
 * 验证多设备授权隔离、6 个受控能力工具、禁止任意 Shell 与离线 fail-fast。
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

  it('handles initialize and tools/list returning the exact 6 capability-scoped tools', async () => {
    const env = makeEnv(() => Response.json({ ok: true }));

    const initRes = await postMcp(env, { jsonrpc: '2.0', id: 1, method: 'initialize', params: {} });
    expect(initRes.status).toBe(200);
    const initJson = (await initRes.json()) as any;
    expect(initJson.result.serverInfo.name).toBe('cicada-relay-mcp');

    const listRes = await postMcp(env, { jsonrpc: '2.0', id: 2, method: 'tools/list' });
    expect(listRes.status).toBe(200);
    const listJson = (await listRes.json()) as any;
    expect(listJson.result.tools).toHaveLength(6);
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
    expect(missingDevice.status).toBe(200);
    const missingBody = (await missingDevice.json()) as any;
    expect(missingBody.error.code).toBe(-32602);
    expect(missingBody.error.data.code).toBe('invalid_device_id');
  });

  it('rejects arbitrary shell tools and invalid privacy_shield theme', async () => {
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
    expect(unknownTool.status).toBe(200);
    const unknownBody = (await unknownTool.json()) as any;
    expect(unknownBody.error.code).toBe(-32602);
    expect(unknownBody.error.data.code).toBe('tool_not_allowed');

    const badTheme = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 6,
        method: 'tools/call',
        params: {
          name: 'privacy_shield.enable',
          arguments: { device_id: validDeviceA, theme: 'invalid_theme' },
        },
      },
      validToken
    );
    expect(badTheme.status).toBe(200);
    const badThemeBody = (await badTheme.json()) as any;
    expect(badThemeBody.error.code).toBe(-32602);
    expect(badThemeBody.error.data.code).toBe('invalid_theme');
  });

  it('lists only authorized devices and dispatches work_session to target device', async () => {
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
              allowed_commands: ['status', 'work_session_start', 'privacy_shield_enable'],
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
          success: true,
          command: (body as any).command,
          message: 'ok',
          data: { session_id: 'ws_12345678', lease_minutes: '120' },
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
          name: 'work_session.start',
          arguments: { device_id: validDeviceA, lease_minutes: 120, privacy_shield: true, theme: 'fluted_glass' },
        },
      },
      validToken
    );
    expect(runRes.status).toBe(200);
    const runBody = (await runRes.json()) as any;
    expect(runBody.result.isError).toBe(false);
    expect(dispatched[0].body.command).toBe('work_session_start');
    expect(dispatched[0].body.params).toEqual({
      lease_minutes: 120,
      privacy_shield: true,
      theme: 'fluted_glass',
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
          action: 'status',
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
          action: 'work_session_start',
          scope: 'control:work_session',
          arguments: { lease_minutes: 120, privacy_shield: true },
          deadline: Date.now() + 30_000,
        }),
      }),
      env,
      mockCtx
    );
    expect(okRes.status).toBe(200);
    expect(dispatched).toHaveLength(1);
    expect(dispatched[0]).toEqual({
      request_id: 'req-ctrl-1',
      client_id: 'ios-16-pro',
      device_id: validDeviceA,
      command: 'work_session_start',
      scope: 'control:work_session',
      deadline: expect.any(Number),
      params: { lease_minutes: 120, privacy_shield: true },
    });
  });

  it('supports Streamable HTTP MCP 405 on GET/DELETE, 202 on notifications/*, 200/-32601 on unknown method, and treats success:false as error', async () => {
    const env = makeEnv(async req => {
      const url = new URL(req.url);
      if (url.pathname === '/v1/control/command') {
        return Response.json({
          ok: true,
          success: false,
          command: 'privacy_shield_enable',
          message: 'Sentinel unavailable',
        });
      }
      return Response.json({ ok: false }, { status: 404 });
    });

    const getRes = await app.handle(new Request('http://localhost/mcp', { method: 'GET' }), env, mockCtx);
    expect(getRes.status).toBe(405);
    expect(getRes.headers.get('Allow')).toContain('POST');

    const delRes = await app.handle(new Request('http://localhost/mcp', { method: 'DELETE' }), env, mockCtx);
    expect(delRes.status).toBe(405);

    const notifRes = await postMcp(env, { jsonrpc: '2.0', method: 'notifications/cancelled', params: {} });
    expect(notifRes.status).toBe(202);

    const unknownMethod = await postMcp(env, { jsonrpc: '2.0', id: 20, method: 'resources/list' });
    expect(unknownMethod.status).toBe(200);
    expect(((await unknownMethod.json()) as any).error.code).toBe(-32601);

    const failedCmd = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 21,
        method: 'tools/call',
        params: { name: 'privacy_shield.enable', arguments: { device_id: validDeviceA } },
      },
      validToken
    );
    expect(failedCmd.status).toBe(200);
    const failedBody = (await failedCmd.json()) as any;
    expect(failedBody.result.isError).toBe(true);
  });

  it('exposes MCP tool annotations and preserves JSON-RPC 2.0 envelope on 503 upstream errors', async () => {
    const env = makeEnv(async req => {
      const url = new URL(req.url);
      if (url.pathname === '/registry/mcp/authorized-devices') {
        return Response.json(
          { ok: false, code: 'registry_unavailable', error: 'Registry is temporarily unavailable.' },
          { status: 503 }
        );
      }
      return Response.json({ ok: false }, { status: 404 });
    });

    const listRes = await postMcp(env, { jsonrpc: '2.0', id: 30, method: 'tools/list' });
    expect(listRes.status).toBe(200);
    const listBody = (await listRes.json()) as any;
    const tools = listBody.result.tools as Array<{ name: string; annotations?: Record<string, unknown> }>;
    const deviceListTool = tools.find(t => t.name === 'device.list');
    const workSessionTool = tools.find(t => t.name === 'work_session.start');
    expect(deviceListTool?.annotations).toMatchObject({ readOnlyHint: true, destructiveHint: false });
    expect(workSessionTool?.annotations).toMatchObject({ readOnlyHint: false, destructiveHint: false });

    const errorRes = await postMcp(
      env,
      { jsonrpc: '2.0', id: 31, method: 'tools/call', params: { name: 'device.list', arguments: {} } },
      validToken
    );
    expect(errorRes.status).toBe(503);
    expect(errorRes.headers.get('MCP-Protocol-Version')).toBe('2025-03-26');
    const errorBody = (await errorRes.json()) as any;
    expect(errorBody).toMatchObject({
      jsonrpc: '2.0',
      id: 31,
      error: {
        code: -32002,
        data: { code: 'registry_unavailable' },
      },
    });
  });

  it('handles OPTIONS /mcp, normalizes lowercase device_id, and returns 426 on non-WebSocket /relay requests', async () => {
    const dispatchedIds: string[] = [];
    const env = makeEnv(async req => {
      const url = new URL(req.url);
      if (url.pathname === '/registry/mcp/authorized-devices') {
        return Response.json(
          { ok: false, code: 'grant_revoked', error: 'Client grant has been revoked.' },
          { status: 403 }
        );
      }
      if (url.pathname === '/v1/control/command') {
        const body = (await req.json()) as { device_id: string; command: string };
        dispatchedIds.push(body.device_id);
        return Response.json({ ok: true, success: true, command: body.command, message: 'ok' });
      }
      return Response.json({ ok: false }, { status: 404 });
    });

    const optRes = await app.handle(new Request('http://localhost/mcp', { method: 'OPTIONS' }), env, mockCtx);
    expect(optRes.status).toBe(204);
    expect(optRes.headers.get('Allow')).toContain('POST');

    // Revoked token on device.list returns HTTP 200 MCP tool error (consistent with device tools).
    const revokedList = await postMcp(
      env,
      { jsonrpc: '2.0', id: 40, method: 'tools/call', params: { name: 'device.list', arguments: {} } },
      validToken
    );
    expect(revokedList.status).toBe(200);
    const revokedBody = (await revokedList.json()) as any;
    expect(revokedBody.result.isError).toBe(true);
    expect(revokedBody.result.structuredContent.code).toBe('grant_revoked');

    // Lowercase device_id is normalized to uppercase before DO routing.
    const lowerCall = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 41,
        method: 'tools/call',
        params: { name: 'device.status', arguments: { device_id: validDeviceA.toLowerCase() } },
      },
      validToken
    );
    expect(lowerCall.status).toBe(200);
    expect(dispatchedIds).toEqual([validDeviceA]);

    // Non-WebSocket GET /relay/live returns 426 Upgrade Required.
    const plainRelay = await app.handle(new Request('http://localhost/relay/live-1'), env, mockCtx);
    expect(plainRelay.status).toBe(426);
    expect(((await plainRelay.json()) as any).code).toBe('upgrade_required');

    // Malformed percent-encoding returns 400 (never 500).
    const badEncoding = await app.handle(
      new Request('http://localhost/relay/%E0%A4%A', { headers: { Upgrade: 'websocket' } }),
      env,
      mockCtx
    );
    expect(badEncoding.status).toBe(400);
  });

  it('rejects unknown MCP arguments, preserves OPTIONS /mcp under CORS, and accepts JSON-RPC responses with 202', async () => {
    const env = {
      ...makeEnv(async () => Response.json({ ok: true })),
      ENABLE_CORS: 'true',
      ALLOWED_ORIGINS: 'http://localhost:6274',
    };
    const corsApp = new CicadaRelayApp(env);

    // OPTIONS /mcp under ENABLE_CORS=true still returns 204 with Allow, MCP-Protocol-Version, and CORS headers.
    const corsOpt = await corsApp.handle(
      new Request('http://localhost/mcp', {
        method: 'OPTIONS',
        headers: { Origin: 'http://localhost:6274', 'Access-Control-Request-Method': 'POST' },
      }),
      env,
      mockCtx
    );
    expect(corsOpt.status).toBe(204);
    expect(corsOpt.headers.get('Allow')).toContain('POST');
    expect(corsOpt.headers.get('MCP-Protocol-Version')).toBe('2025-03-26');
    expect(corsOpt.headers.get('Access-Control-Allow-Origin')).toBe('http://localhost:6274');

    // Misspelled/extra argument key must be rejected with -32602 (never silently ignored).
    const badArg = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 50,
        method: 'tools/call',
        params: {
          name: 'work_session.start',
          arguments: { device_id: validDeviceA, duration_minutes: 60 },
        },
      },
      validToken
    );
    expect(badArg.status).toBe(200);
    expect(await badArg.json()).toMatchObject({
      jsonrpc: '2.0',
      id: 50,
      error: { code: -32602, data: { code: 'unexpected_argument' } },
    });

    // Non-object arguments rejected with -32602.
    const arrayArg = await postMcp(
      env,
      {
        jsonrpc: '2.0',
        id: 51,
        method: 'tools/call',
        params: { name: 'device.list', arguments: ['bad'] },
      },
      validToken
    );
    expect(arrayArg.status).toBe(200);
    expect(await arrayArg.json()).toMatchObject({
      jsonrpc: '2.0',
      id: 51,
      error: { code: -32602, data: { code: 'invalid_arguments' } },
    });

    // Client JSON-RPC response without method returns 202 Accepted per MCP Streamable HTTP.
    const clientResp = await postMcp(env, { jsonrpc: '2.0', id: 52, result: {} });
    expect(clientResp.status).toBe(202);
  });
});
