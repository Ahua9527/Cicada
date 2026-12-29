/**
 * GET /health 边缘正缓存（Positive TTL）与 Single-Flight 合并单元测试
 */

import { CicadaRelayApp } from '../../../src/presentation/app';
import {
  DeviceController,
  HEALTH_CACHE_TTL_MS,
} from '../../../src/presentation/controllers/device.controller';
import type { Env } from '../../../src/types';

function createRegistryEnv(
  handler: (url: URL, callIndex: number) => Promise<Response> | Response
): {
  env: Env;
  getCallCount: () => number;
  ctx: ExecutionContext;
} {
  let callCount = 0;
  const registryStub = {
    fetch: jest.fn((input: RequestInfo) => {
      callCount += 1;
      const url = new URL(typeof input === 'string' ? input : input.url);
      return Promise.resolve(handler(url, callCount));
    }),
  };

  const env: Env = {
    ENABLE_CORS: 'false',
    RATE_LIMIT_ENABLED: 'false',
    DEBUG_MODE: 'false',
    CICADA_SESSIONS: {
      idFromName: jest.fn((name: string) => ({ name })),
      get: jest.fn(() => registryStub),
    } as unknown as Env['CICADA_SESSIONS'],
  };

  const ctx = {
    waitUntil: jest.fn(),
    passThroughOnException: jest.fn(),
  } as unknown as ExecutionContext;

  return {
    env,
    getCallCount: () => callCount,
    ctx,
  };
}

function healthyRegistryResponse(): Response {
  return Response.json({
    success: true,
    totalDevices: 3,
    activeDevices: 2,
    totalSessions: 3,
    activeConnections: 2,
  });
}

describe('GET /health edge positive TTL & single-flight cache', () => {
  it('hits Registry DO only once for repeated /health calls within TTL', async () => {
    let now = 1_704_067_200_000;
    jest.spyOn(Date, 'now').mockImplementation(() => now);

    const { env, getCallCount, ctx } = createRegistryEnv(() => healthyRegistryResponse());
    const app = new CicadaRelayApp(env);

    for (let i = 0; i < 10; i += 1) {
      now += 1_000;
      const response = await app.handle(
        new Request('http://localhost/health', { method: 'GET' }),
        env,
        ctx
      );
      const body = (await response.json()) as Record<string, unknown>;

      expect(response.status).toBe(200);
      expect(body).toEqual({
        ok: true,
        status: 'healthy',
        timestamp: now,
        service: 'CicadaRelay',
        version: '1.0.0',
        checks: {
          api: 'ok',
          durableObjects: 'ok',
        },
      });
    }

    expect(getCallCount()).toBe(1);
  });

  it('coalesces concurrent cold /health requests into a single Registry DO probe', async () => {
    let releaseProbe!: () => void;
    const probeGate = new Promise<void>(resolve => {
      releaseProbe = resolve;
    });

    const { env, getCallCount, ctx } = createRegistryEnv(async () => {
      await probeGate;
      return healthyRegistryResponse();
    });
    const app = new CicadaRelayApp(env);

    const pending = Array.from({ length: 50 }, () =>
      app.handle(new Request('http://localhost/health', { method: 'GET' }), env, ctx)
    );

    // Wait a tick so all concurrent requests reach the single-flight gate before resolving.
    await Promise.resolve();
    expect(getCallCount()).toBe(1);

    releaseProbe();
    const responses = await Promise.all(pending);

    expect(getCallCount()).toBe(1);
    for (const response of responses) {
      expect(response.status).toBe(200);
      const body = (await response.json()) as Record<string, unknown>;
      expect(body.ok).toBe(true);
      expect(body.status).toBe('healthy');
    }
  });

  it('never caches non-2xx or thrown Registry DO failures and recovers immediately', async () => {
    let mode: '503' | 'throw' | 'ok' = '503';
    const { env, getCallCount, ctx } = createRegistryEnv(() => {
      if (mode === '503') {
        return new Response('registry unavailable', { status: 503 });
      }
      if (mode === 'throw') {
        throw new Error('network error');
      }
      return healthyRegistryResponse();
    });
    const app = new CicadaRelayApp(env);

    const fail1 = await app.handle(new Request('http://localhost/health'), env, ctx);
    expect(fail1.status).toBe(503);
    expect(getCallCount()).toBe(1);

    const fail2 = await app.handle(new Request('http://localhost/health'), env, ctx);
    expect(fail2.status).toBe(503);
    expect(getCallCount()).toBe(2);

    mode = 'throw';
    const fail3 = await app.handle(new Request('http://localhost/health'), env, ctx);
    expect(fail3.status).toBe(503);
    expect(getCallCount()).toBe(3);

    mode = 'ok';
    const recovered1 = await app.handle(new Request('http://localhost/health'), env, ctx);
    expect(recovered1.status).toBe(200);
    expect(getCallCount()).toBe(4);

    // Once recovered, positive TTL cache immediately absorbs subsequent requests.
    const recovered2 = await app.handle(new Request('http://localhost/health'), env, ctx);
    const recovered3 = await app.handle(new Request('http://localhost/health'), env, ctx);
    expect(recovered2.status).toBe(200);
    expect(recovered3.status).toBe(200);
    expect(getCallCount()).toBe(4);
  });

  it('coalesces a failing cold stampede and clears inFlight so recovery succeeds cleanly', async () => {
    let shouldFail = true;
    let releaseProbe!: () => void;
    const probeGate = new Promise<void>(resolve => {
      releaseProbe = resolve;
    });

    const { env, getCallCount, ctx } = createRegistryEnv(async () => {
      if (shouldFail) {
        await probeGate;
        return new Response('temporary outage', { status: 503 });
      }
      return healthyRegistryResponse();
    });
    const app = new CicadaRelayApp(env);

    const failingBatch = Array.from({ length: 20 }, () =>
      app.handle(new Request('http://localhost/health'), env, ctx)
    );
    await Promise.resolve();
    expect(getCallCount()).toBe(1);

    releaseProbe();
    const failingResponses = await Promise.all(failingBatch);
    expect(failingResponses.every(response => response.status === 503)).toBe(true);
    expect(getCallCount()).toBe(1);

    shouldFail = false;
    const recovered = await app.handle(new Request('http://localhost/health'), env, ctx);
    expect(recovered.status).toBe(200);
    expect(getCallCount()).toBe(2);
  });

  it('always returns 503 immediately when CICADA_SESSIONS binding is missing or invalid', async () => {
    const missingEnv: Env = {
      ENABLE_CORS: 'false',
      RATE_LIMIT_ENABLED: 'false',
      DEBUG_MODE: 'false',
      CICADA_SESSIONS: undefined as unknown as Env['CICADA_SESSIONS'],
    };
    const invalidEnv: Env = {
      ...missingEnv,
      CICADA_SESSIONS: {} as unknown as Env['CICADA_SESSIONS'],
    };
    const ctx = {
      waitUntil: jest.fn(),
      passThroughOnException: jest.fn(),
    } as unknown as ExecutionContext;
    const app = new CicadaRelayApp(missingEnv);

    for (const env of [missingEnv, invalidEnv]) {
      const r1 = await app.handle(new Request('http://localhost/health'), env, ctx);
      const r2 = await app.handle(new Request('http://localhost/health'), env, ctx);
      expect(r1.status).toBe(503);
      expect(r2.status).toBe(503);
    }
  });

  it('re-validates Registry DO after TTL expiry and surfaces outages immediately', async () => {
    let now = 1_704_067_200_000;
    jest.spyOn(Date, 'now').mockImplementation(() => now);

    let healthy = true;
    const { env, getCallCount, ctx } = createRegistryEnv(() =>
      healthy ? healthyRegistryResponse() : new Response('down', { status: 503 })
    );
    const app = new CicadaRelayApp(env);

    // Initial cold probe at t=0
    expect((await app.handle(new Request('http://localhost/health'), env, ctx)).status).toBe(200);
    expect(getCallCount()).toBe(1);

    // 1ms before TTL expiry: still cached
    now += HEALTH_CACHE_TTL_MS - 1;
    expect((await app.handle(new Request('http://localhost/health'), env, ctx)).status).toBe(200);
    expect(getCallCount()).toBe(1);

    // Exactly at TTL expiry: re-probes Registry DO and refreshes TTL
    now += 1;
    expect((await app.handle(new Request('http://localhost/health'), env, ctx)).status).toBe(200);
    expect(getCallCount()).toBe(2);

    // Within refreshed window: cached again
    now += HEALTH_CACHE_TTL_MS - 1;
    expect((await app.handle(new Request('http://localhost/health'), env, ctx)).status).toBe(200);
    expect(getCallCount()).toBe(2);

    // Next expiry while Registry DO is down: immediately returns 503 and does not cache
    healthy = false;
    now += 1;
    expect((await app.handle(new Request('http://localhost/health'), env, ctx)).status).toBe(503);
    expect(getCallCount()).toBe(3);

    expect((await app.handle(new Request('http://localhost/health'), env, ctx)).status).toBe(503);
    expect(getCallCount()).toBe(4);
  });

  it('supports ?deep=1 and Cache-Control: no-cache bypass and invalidates warm cache on deep failure', async () => {
    let healthy = true;
    const { env, getCallCount, ctx } = createRegistryEnv(() =>
      healthy ? healthyRegistryResponse() : new Response('degraded', { status: 503 })
    );
    const app = new CicadaRelayApp(env);

    // Warm cache
    expect((await app.handle(new Request('http://localhost/health'), env, ctx)).status).toBe(200);
    expect(getCallCount()).toBe(1);

    // Normal call hits cache (including non-no-cache Cache-Control)
    expect(
      (
        await app.handle(
          new Request('http://localhost/health', { headers: { 'Cache-Control': 'private' } }),
          env,
          ctx
        )
      ).status
    ).toBe(200);
    expect(getCallCount()).toBe(1);

    // ?deep=1 bypasses positive TTL cache
    expect((await app.handle(new Request('http://localhost/health?deep=1'), env, ctx)).status).toBe(
      200
    );
    expect(getCallCount()).toBe(2);

    // Cache-Control: no-cache (including multi-directive header) bypasses positive TTL cache
    expect(
      (
        await app.handle(
          new Request('http://localhost/health', {
            headers: { 'Cache-Control': 'max-age=0, no-cache' },
          }),
          env,
          ctx
        )
      ).status
    ).toBe(200);
    expect(getCallCount()).toBe(3);

    // Deep check uncovering an outage immediately invalidates the warm cache window
    healthy = false;
    expect((await app.handle(new Request('http://localhost/health?deep=1'), env, ctx)).status).toBe(
      503
    );
    expect(getCallCount()).toBe(4);

    // Subsequent normal /health must NOT return stale cached 200
    expect((await app.handle(new Request('http://localhost/health'), env, ctx)).status).toBe(503);
    expect(getCallCount()).toBe(5);
  });

  it('isolates cached health state across distinct CICADA_SESSIONS bindings via WeakMap', async () => {
    const first = createRegistryEnv(() => healthyRegistryResponse());
    const second = createRegistryEnv(() => healthyRegistryResponse());
    const app = new CicadaRelayApp(first.env);

    expect(
      (await app.handle(new Request('http://localhost/health'), first.env, first.ctx)).status
    ).toBe(200);
    expect(
      (await app.handle(new Request('http://localhost/health'), first.env, first.ctx)).status
    ).toBe(200);
    expect(first.getCallCount()).toBe(1);
    expect(second.getCallCount()).toBe(0);

    // Second binding starts cold and performs its own probe independently
    expect(
      (await app.handle(new Request('http://localhost/health'), second.env, second.ctx)).status
    ).toBe(200);
    expect(second.getCallCount()).toBe(1);
  });

  it('respects custom ttlMs override when called directly on DeviceController.healthCheck', async () => {
    let now = 1_704_067_200_000;
    jest.spyOn(Date, 'now').mockImplementation(() => now);

    const { env, getCallCount, ctx } = createRegistryEnv(() => healthyRegistryResponse());
    const makeContext = () => {
      const request = new Request('http://localhost/health');
      return {
        request,
        env,
        requestId: 'req-custom-ttl',
        logger: {
          debug: jest.fn(),
          error: jest.fn(),
        } as any,
        timestamp: now,
        url: new URL(request.url),
        method: 'GET',
        headers: {},
        executionContext: ctx,
      };
    };

    expect((await DeviceController.healthCheck(makeContext(), 5_000)).status).toBe(200);
    expect(getCallCount()).toBe(1);

    now += 4_999;
    expect((await DeviceController.healthCheck(makeContext(), 5_000)).status).toBe(200);
    expect(getCallCount()).toBe(1);

    now += 1;
    expect((await DeviceController.healthCheck(makeContext(), 5_000)).status).toBe(200);
    expect(getCallCount()).toBe(2);
  });
});
