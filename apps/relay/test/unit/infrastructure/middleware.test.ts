/**
 * 中间件单元测试
 */

import {
  MiddlewarePipeline,
  requestIdMiddleware,
  loggingMiddleware,
  corsMiddleware,
  rateLimitMiddleware,
  securityHeadersMiddleware,
  requestSizeLimitMiddleware,
  createDefaultPipeline,
  parseContextJsonBody,
} from '../../../src/infrastructure/middleware';
import type {
  MiddlewareContext,
  MiddlewareResult,
} from '../../../src/infrastructure/middleware/types';
import { Logger } from '../../../src/infrastructure/logger';
import { Router } from '../../../src/presentation/router';

function createContext(overrides: Partial<MiddlewareContext> = {}): MiddlewareContext {
  const request = overrides.request ?? new Request('http://localhost/test');
  return {
    request,
    env: {} as MiddlewareContext['env'],
    requestId: 'test-id',
    logger: new Logger({ enableConsole: false }),
    timestamp: Date.now(),
    url: new URL(request.url),
    method: request.method,
    headers: Object.fromEntries(request.headers.entries()),
    ...overrides,
  };
}

function createUpgradeResponse(): Response {
  const response = Object.create(Response.prototype) as Response;
  Object.defineProperty(response, 'status', { value: 101 });
  return response;
}

/**
 * 模拟生产环境 DO 经 stub.fetch() 返回的升级响应：status 不表现为 101、
 * 但附着 webSocket——101 守卫会被击穿，必须按 webSocket 特征识别。
 */
function createSocketAttachedResponse(): Response {
  const response = Object.create(Response.prototype) as Response;
  Object.defineProperty(response, 'status', { value: 200 });
  Object.defineProperty(response, 'webSocket', { value: {} });
  return response;
}

describe('Middleware', () => {
  describe('MiddlewarePipeline', () => {
    it('executes middleware in order and returns 404 when no response exists', async () => {
      const pipeline = new MiddlewarePipeline();
      const execution: string[] = [];

      pipeline.use(async (_ctx, next) => {
        execution.push('first');
        return next();
      });
      pipeline.use(async (_ctx, next) => {
        execution.push('second');
        return next();
      });

      const response = await pipeline.execute(createContext());

      expect(execution).toEqual(['first', 'second']);
      expect(response.status).toBe(404);
      await expect(response.json()).resolves.toMatchObject({
        ok: false,
        path: '/test',
      });
    });

    it('stops execution when middleware returns a response', async () => {
      const pipeline = new MiddlewarePipeline();
      const execution: string[] = [];

      pipeline.use(async () => {
        execution.push('first');
        return { continue: false, response: new Response('stopped') };
      });
      pipeline.use(async (_ctx, next) => {
        execution.push('second');
        return next();
      });

      const response = await pipeline.execute(createContext());

      expect(execution).toEqual(['first']);
      await expect(response.text()).resolves.toBe('stopped');
    });

    it('returns an upgrade response unchanged', async () => {
      const upgrade = createUpgradeResponse();
      const pipeline = new MiddlewarePipeline().use(async () => upgrade);

      await expect(pipeline.execute(createContext())).resolves.toBe(upgrade);
    });

    it.each(['/api/test', '/relay/device-1'])(
      'sanitizes errors raised for %s',
      async pathname => {
        const logger = new Logger({ enableConsole: false });
        const logSpy = jest.spyOn(logger, pathname.startsWith('/relay/') ? 'warn' : 'error');
        const pipeline = new MiddlewarePipeline().use(async () => {
          throw new Error('secret=/private/path');
        });

        const response = await pipeline.execute(
          createContext({
            requestId: 'req-error',
            logger,
            url: new URL(`http://localhost${pathname}`),
          })
        );

        expect(response.status).toBe(500);
        await expect(response.json()).resolves.toEqual({
          ok: false,
          error: 'Internal server error',
          request_id: 'req-error',
        });
        expect(logSpy).toHaveBeenCalledWith(
          expect.any(String),
          expect.objectContaining({ requestId: 'req-error' })
        );
      }
    );
  });

  describe('requestIdMiddleware', () => {
    it('preserves an existing request ID', async () => {
      const logger = new Logger({ enableConsole: false });
      const infoSpy = jest.spyOn(logger, 'info');
      const context = createContext({
        logger,
        headers: { 'x-request-id': 'caller-id' },
        url: new URL('https://example.com/test?token=secret'),
      });

      await requestIdMiddleware()(context, async () => ({ continue: true }));

      expect(context.requestId).toBe('caller-id');
      expect(infoSpy).toHaveBeenCalledWith(
        'Request started: GET /test',
        expect.objectContaining({ requestId: 'caller-id' })
      );
      expect(JSON.stringify(infoSpy.mock.calls)).not.toContain('secret');
    });

    it('generates a request ID when the header is absent', async () => {
      const context = createContext({ requestId: '' });
      const result = await requestIdMiddleware()(context, async () => ({ continue: true }));

      expect(context.requestId).toMatch(/^req_/);
      expect(result).toEqual({ continue: true });
    });

    it('normalizes live session routes without logging the identifier', async () => {
      const logger = new Logger({ enableConsole: false });
      const infoSpy = jest.spyOn(logger, 'info');
      const request = new Request('https://example.com/relay/private-live-session?token=secret');

      await requestIdMiddleware()(
        createContext({ request, logger, url: new URL(request.url) }),
        async () => ({ continue: true })
      );

      expect(infoSpy).toHaveBeenCalledWith(
        'Request started: GET /relay/:liveSession',
        expect.objectContaining({
          context: { method: 'GET', route: '/relay/:liveSession' },
        })
      );
      expect(JSON.stringify(infoSpy.mock.calls)).not.toContain('private-live-session');
      expect(JSON.stringify(infoSpy.mock.calls)).not.toContain('secret');
    });
  });

  describe('loggingMiddleware', () => {
    it.each([
      [200, 'info', 'Request completed: 200'],
      [404, 'warn', 'Request failed: 404'],
    ] as const)('logs status %i at %s level', async (status, level, message) => {
      const logger = new Logger({ enableConsole: false });
      const spy = jest.spyOn(logger, level);
      const response = new Response(null, { status });

      const result = await loggingMiddleware()(createContext({ logger }), async () => response);

      expect(result).toBe(response);
      expect(spy).toHaveBeenCalledWith(message, expect.objectContaining({ requestId: 'test-id' }));
    });

    it('logs successful WebSocket upgrades', async () => {
      const logger = new Logger({ enableConsole: false });
      const infoSpy = jest.spyOn(logger, 'info');
      const upgrade = createUpgradeResponse();
      const request = new Request('http://localhost/relay/live-session', {
        headers: { Upgrade: 'websocket' },
      });

      await loggingMiddleware()(
        createContext({ request, logger, url: new URL(request.url) }),
        async () => upgrade
      );

      expect(infoSpy).toHaveBeenCalledWith(
        'WebSocket upgrade completed',
        expect.objectContaining({
          requestId: 'test-id',
          context: expect.objectContaining({
            route: '/relay/:liveSession',
            status: 101,
            duration_ms: expect.any(Number),
            do_operation: 'websocket_upgrade',
            websocket_outcome: 'upgraded',
          }),
        })
      );
    });

    it('logs failed WebSocket upgrades with bounded operational fields', async () => {
      const logger = new Logger({ enableConsole: false });
      const warnSpy = jest.spyOn(logger, 'warn');
      const request = new Request('http://localhost/relay/private-live-session', {
        headers: { Upgrade: 'websocket' },
      });

      await loggingMiddleware()(
        createContext({ request, logger, url: new URL(request.url) }),
        async () => new Response(null, { status: 500 })
      );

      expect(warnSpy).toHaveBeenCalledWith(
        'Request failed: 500',
        expect.objectContaining({
          context: expect.objectContaining({
            route: '/relay/:liveSession',
            status: 500,
            error_type: 'server_error',
            duration_ms: expect.any(Number),
            do_operation: 'websocket_upgrade',
            websocket_outcome: 'upgrade_failed',
          }),
        })
      );
      expect(JSON.stringify(warnSpy.mock.calls)).not.toContain('private-live-session');
    });

    it('warns when a stopped control result has no response', async () => {
      const logger = new Logger({ enableConsole: false });
      const warnSpy = jest.spyOn(logger, 'warn');

      await loggingMiddleware()(createContext({ logger }), async () => ({ continue: false }));

      expect(warnSpy).toHaveBeenCalledWith(
        'Request completed with no response',
        expect.objectContaining({ requestId: 'test-id' })
      );
    });

    it('does not log a continuing control result as completed', async () => {
      const logger = new Logger({ enableConsole: false });
      const warnSpy = jest.spyOn(logger, 'warn');
      const infoSpy = jest.spyOn(logger, 'info');

      await loggingMiddleware()(createContext({ logger }), async () => ({ continue: true }));

      expect(warnSpy).not.toHaveBeenCalled();
      expect(infoSpy).not.toHaveBeenCalled();
    });
  });

  describe('securityHeadersMiddleware', () => {
    it('passes WebSocket upgrade responses through untouched (101 and socket-attached)', async () => {
      for (const upgrade of [createUpgradeResponse(), createSocketAttachedResponse()]) {
        const result = await securityHeadersMiddleware()(createContext(), async () => ({
          continue: false,
          response: upgrade,
        }));
        expect((result as { response: Response }).response).toBe(upgrade);
      }
    });

    it('adds security headers to routed responses and keeps the result shape', async () => {
      const result = await securityHeadersMiddleware()(createContext(), async () => ({
        continue: false,
        response: new Response('test'),
      }));

      const { response } = result as { response: Response };
      expect(response.headers.get('X-Content-Type-Options')).toBe('nosniff');
      expect(await response.text()).toBe('test');
    });
  });

  describe('corsMiddleware', () => {
    it('passes WebSocket upgrade responses through untouched (101 and socket-attached)', async () => {
      for (const upgrade of [createUpgradeResponse(), createSocketAttachedResponse()]) {
        const result = await corsMiddleware({ allowedOrigins: ['*'] })(
          createContext(),
          async () => upgrade
        );
        expect(result).toBe(upgrade);
      }
    });
    it('bypasses processing when disabled', async () => {
      const next = jest.fn<Promise<MiddlewareResult>, []>().mockResolvedValue({ continue: true });
      const result = await corsMiddleware({ enabled: false })(createContext(), next);

      expect(result).toEqual({ continue: true });
      expect(next).toHaveBeenCalledTimes(1);
    });

    it('answers preflight with configured headers', async () => {
      const request = new Request('http://localhost/test', {
        method: 'OPTIONS',
        headers: { Origin: 'https://allowed.example' },
      });
      const next = jest.fn();

      const result = (await corsMiddleware({
        allowedOrigins: ['https://allowed.example'],
        allowedMethods: ['GET'],
        allowedHeaders: ['X-Test'],
        maxAge: 60,
      })(createContext({ request, method: 'OPTIONS' }), next)) as Response;

      expect(next).not.toHaveBeenCalled();
      expect(result.status).toBe(200);
      expect(result.headers.get('Access-Control-Allow-Origin')).toBe('https://allowed.example');
      expect(result.headers.get('Access-Control-Allow-Methods')).toBe('GET');
      expect(result.headers.get('Access-Control-Allow-Headers')).toBe('X-Test');
      expect(result.headers.get('Access-Control-Max-Age')).toBe('60');
    });

    it.each([
      [['*'], '*'],
      [['https://caller.example'], 'https://caller.example'],
    ])('adds allowed origin headers for %j', async (allowedOrigins, expectedOrigin) => {
      const request = new Request('http://localhost/test', {
        headers: { Origin: 'https://caller.example' },
      });
      const response = new Response('ok');

      const result = (await corsMiddleware({ allowedOrigins })(
        createContext({ request }),
        async () => response
      )) as Response;

      expect(result).not.toBe(response);
      expect(result.headers.get('Access-Control-Allow-Origin')).toBe(expectedOrigin);
    });

    it('does not add CORS headers when allowedOrigins is empty (secure default)', async () => {
      const request = new Request('http://localhost/test', {
        headers: { Origin: 'https://caller.example' },
      });

      const result = (await corsMiddleware({ allowedOrigins: [] })(
        createContext({ request }),
        async () => new Response('ok')
      )) as Response;

      expect(result.headers.has('Access-Control-Allow-Origin')).toBe(false);
    });

    it('does not add headers for a rejected origin', async () => {
      const request = new Request('http://localhost/test', {
        headers: { Origin: 'https://rejected.example' },
      });

      const result = (await corsMiddleware({ allowedOrigins: ['https://allowed.example'] })(
        createContext({ request }),
        async () => new Response('ok')
      )) as Response;

      expect(result.headers.has('Access-Control-Allow-Origin')).toBe(false);
    });

    it('preserves control results and upgrade responses', async () => {
      const control = { continue: true };
      const middleware = corsMiddleware({ allowedOrigins: ['*'] });
      await expect(middleware(createContext(), async () => control)).resolves.toBe(control);

      const upgrade = createUpgradeResponse();
      await expect(middleware(createContext(), async () => upgrade)).resolves.toBe(upgrade);
    });
  });

  describe('rateLimitMiddleware', () => {
    it('passes WebSocket upgrade responses through untouched (101 and socket-attached)', async () => {
      // 生产环境 DO 返回的升级响应头部不可变，headers.set 会抛
      // "Can't modify immutable headers"——两种形态都必须原样透传。
      for (const upgrade of [createUpgradeResponse(), createSocketAttachedResponse()]) {
        const middleware = rateLimitMiddleware({ windowMs: 60_000, maxRequests: 10 });
        const result = await middleware(createContext(), async () => upgrade);
        expect(result).toBe(upgrade);
      }
    });
    afterEach(() => {
      jest.useRealTimers();
      jest.restoreAllMocks();
    });

    it('adds headers via an immutable-safe rebuilt response', async () => {
      // 原地修改会在不可变响应（DO/fetch 返回、Response.json 工厂）上抛
      // "Can't modify immutable headers"——中间件改为重建响应，断言新对象的
      // 头部与状态而不是对象同一性。
      const response = new Response('ok');
      const middleware = rateLimitMiddleware({ windowMs: 1_000, maxRequests: 2 });

      const result = await middleware(
        createContext({ headers: { 'cf-connecting-ip': '192.0.2.10' } }),
        async () => response
      );

      expect(result).toBeInstanceOf(Response);
      const decorated = result as Response;
      expect(decorated.headers.get('X-RateLimit-Limit')).toBe('2');
      expect(decorated.headers.get('X-RateLimit-Remaining')).toBe('1');
      await expect(decorated.text()).resolves.toBe('ok');
    });

    it('uses a custom key and preserves control response shape', async () => {
      const response = new Response('ok');
      const keyGenerator = jest.fn(() => 'custom');
      const middleware = rateLimitMiddleware({ windowMs: 1_000, maxRequests: 2, keyGenerator });
      const result = await middleware(createContext(), async () => ({
        continue: false,
        response,
      }));

      expect(keyGenerator).toHaveBeenCalled();
      expect(result).toMatchObject({ continue: false });
      const decorated = (result as { response: Response }).response;
      expect(decorated.headers.get('X-RateLimit-Remaining')).toBe('1');
    });

    it('falls back through forwarding headers and unknown clients', async () => {
      const middleware = rateLimitMiddleware({ windowMs: 1_000, maxRequests: 1 });

      await middleware(createContext({ headers: { 'x-forwarded-for': '192.0.2.1' } }), async () =>
        new Response('ok')
      );
      await middleware(createContext({ headers: { 'cf-connecting-ip': '192.0.2.2' } }), async () =>
        new Response('ok')
      );
      await expect(
        middleware(createContext({ headers: {} }), async () => new Response('ok'))
      ).resolves.toBeInstanceOf(Response);
    });

    it('ignores unauthenticated x-device-id and keys by trusted IP', async () => {
      const middleware = rateLimitMiddleware({ windowMs: 10_000, maxRequests: 2 });

      // 同一可信 IP 轮换 deviceId：共享同一限流桶，第 3 次被限
      for (const deviceId of ['MAC_AAA', 'MAC_BBB']) {
        await middleware(
          createContext({
            headers: { 'cf-connecting-ip': '198.51.100.1', 'x-device-id': deviceId },
          }),
          async () => new Response('ok')
        );
      }
      const limited = (await middleware(
        createContext({
          headers: { 'cf-connecting-ip': '198.51.100.1', 'x-device-id': 'MAC_CCC' },
        }),
        async () => new Response('unexpected')
      )) as { response: Response };
      expect(limited.response.status).toBe(429);

      // 同一 deviceId 换一个可信 IP：独立桶，不受上面计数影响
      const separate = await middleware(
        createContext({
          headers: { 'cf-connecting-ip': '198.51.100.2', 'x-device-id': 'MAC_AAA' },
        }),
        async () => new Response('ok')
      );
      expect(separate).toBeInstanceOf(Response);
      expect((separate as Response).status).toBe(200);
    });

    it('returns the existing 429 contract at the limit', async () => {
      const middleware = rateLimitMiddleware({ windowMs: 10_000, maxRequests: 1 });
      const context = createContext({ headers: { 'cf-connecting-ip': '192.0.2.11' } });
      await middleware(context, async () => new Response('ok'));

      const result = (await middleware(context, async () => new Response('unexpected'))) as {
        continue: false;
        response: Response;
      };

      expect(result.continue).toBe(false);
      expect(result.response.status).toBe(429);
      expect(result.response.headers.get('Retry-After')).toBe('10');
      expect(result.response.headers.get('X-RateLimit-Remaining')).toBe('0');
      await expect(result.response.json()).resolves.toMatchObject({
        ok: false,
        code: 'rate_limit_exceeded',
        error: 'Rate limit exceeded',
        details: { limit: 1, windowMs: 10_000, resetIn: 10 },
      });
    });

    it('resets an expired key and preserves upgrade responses', async () => {
      const now = jest.spyOn(Date, 'now').mockReturnValue(1_000);
      const middleware = rateLimitMiddleware({ windowMs: 100, maxRequests: 1 });
      const context = createContext({ headers: { 'cf-connecting-ip': '192.0.2.12' } });
      await middleware(context, async () => new Response('ok'));
      now.mockReturnValue(1_101);

      await expect(middleware(context, async () => new Response('fresh'))).resolves.toBeInstanceOf(
        Response
      );

      const upgrade = createUpgradeResponse();
      await expect(
        rateLimitMiddleware({ windowMs: 100, maxRequests: 1 })(createContext(), async () => upgrade)
      ).resolves.toBe(upgrade);
    });

    it('waits for the cleanup interval when the store remains small', async () => {
      const now = jest.spyOn(Date, 'now').mockReturnValue(1_000);

      const entriesSpy = jest.spyOn(Map.prototype, 'entries');
      const middleware = rateLimitMiddleware({
        windowMs: 120_000,
        maxRequests: 2,
        keyGenerator: context => context.headers['x-device-id'] ?? 'unknown',
      });

      await middleware(createContext({ headers: { 'x-device-id': 'one' } }), async () => new Response('ok'));
      now.mockReturnValue(60_999);
      await middleware(createContext({ headers: { 'x-device-id': 'two' } }), async () => new Response('ok'));

      expect(entriesSpy).not.toHaveBeenCalled();

      now.mockReturnValue(61_000);
      await middleware(createContext({ headers: { 'x-device-id': 'three' } }), async () => new Response('ok'));
      expect(entriesSpy).toHaveBeenCalledTimes(1);
    });

    it('scans at most 100 stored keys per request under high cardinality', async () => {
      jest.spyOn(Date, 'now').mockReturnValue(1_000);

      const middleware = rateLimitMiddleware({
        windowMs: 120_000,
        maxRequests: 2,
        keyGenerator: context => context.headers['x-device-id'] ?? 'unknown',
      });

      for (let index = 0; index <= 1_000; index++) {
        await middleware(createContext({ headers: { 'x-device-id': `device-${index}` } }), async () =>
          new Response('ok')
        );
      }

      const originalEntries = Map.prototype.entries;
      let scanned = 0;
      jest.spyOn(Map.prototype, 'entries').mockImplementation(function <K, V>(this: Map<K, V>) {
        const iterator = originalEntries.call(this);
        return {
          next() {
            scanned++;
            return iterator.next();
          },
          [Symbol.iterator]() {
            return this;
          },
        } as MapIterator<[K, V]>;
      });

      await middleware(createContext({ headers: { 'x-device-id': 'overflow' } }), async () => new Response('ok'));

      expect(scanned).toBe(100);
    });

    it('eventually reclaims expired high-cardinality entries in bounded batches', async () => {
      const now = jest.spyOn(Date, 'now').mockReturnValue(1_000);

      const middleware = rateLimitMiddleware({
        windowMs: 100,
        maxRequests: 1,
        keyGenerator: context => context.headers['x-device-id'] ?? 'unknown',
      });

      for (let index = 0; index <= 1_000; index++) {
        await middleware(createContext({ headers: { 'x-device-id': `expired-${index}` } }), async () =>
          new Response('ok')
        );
      }

      now.mockReturnValue(1_101);
      const originalEntries = Map.prototype.entries;
      let scanned = 0;
      jest.spyOn(Map.prototype, 'entries').mockImplementation(function <K, V>(this: Map<K, V>) {
        const iterator = originalEntries.call(this);
        return {
          next() {
            scanned++;
            return iterator.next();
          },
          [Symbol.iterator]() {
            return this;
          },
        } as MapIterator<[K, V]>;
      });

      for (let index = 0; index < 12; index++) {
        await middleware(createContext({ headers: { 'x-device-id': `fresh-${index}` } }), async () =>
          new Response('ok')
        );
      }

      expect(scanned).toBeLessThanOrEqual(1_200);
      expect(scanned).toBeGreaterThanOrEqual(1_001);

      const scannedAfterCleanup = scanned;
      await middleware(createContext({ headers: { 'x-device-id': 'post-cleanup' } }), async () => new Response('ok'));
      expect(scanned).toBe(scannedAfterCleanup);
    });

    it('enforces maxEntries cap with FIFO eviction so spoofed IP floods cannot grow unbounded', async () => {
      jest.spyOn(Date, 'now').mockReturnValue(10_000);
      const middleware = rateLimitMiddleware({
        windowMs: 60_000,
        maxRequests: 1,
        maxEntries: 5,
      });

      for (let i = 0; i < 20; i++) {
        const res = await middleware(
          createContext({ headers: { 'x-forwarded-for': `203.0.113.${i}` } }),
          async () => new Response('ok')
        );
        expect(res).toBeInstanceOf(Response);
        expect((res as Response).status).toBe(200);
      }

      // Most recent 5 IPs (15..19) are still tracked and must be rate-limited on their 2nd request.
      for (let i = 15; i < 20; i++) {
        const limited = (await middleware(
          createContext({ headers: { 'x-forwarded-for': `203.0.113.${i}` } }),
          async () => new Response('unexpected')
        )) as { continue: false; response: Response };
        expect(limited.continue).toBe(false);
        expect(limited.response.status).toBe(429);
      }

      // Oldest IP (0) was evicted to respect maxEntries=5, so it receives a fresh bucket.
      const evictedFresh = await middleware(
        createContext({ headers: { 'x-forwarded-for': '203.0.113.0' } }),
        async () => new Response('ok')
      );
      expect(evictedFresh).toBeInstanceOf(Response);
      expect((evictedFresh as Response).status).toBe(200);
    });

    it('throttles repeated high-cardinality sweeps after completing a full pass', async () => {
      const now = jest.spyOn(Date, 'now').mockReturnValue(1_000);
      const middleware = rateLimitMiddleware({
        windowMs: 60_000,
        maxRequests: 10,
        keyGenerator: context => context.headers['x-device-id'] ?? 'unknown',
      });

      for (let index = 0; index <= 1_000; index++) {
        await middleware(createContext({ headers: { 'x-device-id': `active-${index}` } }), async () =>
          new Response('ok')
        );
      }

      // Complete one full high-cardinality sweep pass (11 batches of 100 for 1,001 entries).
      for (let index = 0; index < 12; index++) {
        await middleware(createContext({ headers: { 'x-device-id': 'active-0' } }), async () =>
          new Response('ok')
        );
      }

      const entriesSpy = jest.spyOn(Map.prototype, 'entries');
      // Requests within the cooldown window must NOT trigger another fruitless full-table scan.
      now.mockReturnValue(2_000);
      for (let index = 0; index < 5; index++) {
        await middleware(createContext({ headers: { 'x-device-id': 'active-1' } }), async () =>
          new Response('ok')
        );
      }
      expect(entriesSpy).not.toHaveBeenCalled();

      // After the cooldown elapses (5s), sweeping resumes.
      now.mockReturnValue(6_001);
      await middleware(createContext({ headers: { 'x-device-id': 'active-1' } }), async () =>
        new Response('ok')
      );
      expect(entriesSpy).toHaveBeenCalledTimes(1);
    });
  });

  describe('requestSizeLimitMiddleware & cached body passthrough', () => {
    it('caches body bytes once without rebuilding Request and decodes split multi-byte UTF-8 chunks', async () => {
      const payload = JSON.stringify({ message: '你好世界-Cicada', count: 42 });
      const encoded = new TextEncoder().encode(payload);
      // Split right inside the first 3-byte UTF-8 Chinese character to verify cross-chunk decoding.
      const chunk1 = encoded.slice(0, 14);
      const chunk2 = encoded.slice(14);
      const stream = new ReadableStream<Uint8Array>({
        start(controller) {
          controller.enqueue(chunk1);
          controller.enqueue(chunk2);
          controller.close();
        },
      });
      const init = {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: stream,
        duplex: 'half' as const,
      };
      const originalRequest = new Request('http://localhost/v1/control/command', init as RequestInit);
      const context = createContext({
        request: originalRequest,
        method: 'POST',
        url: new URL(originalRequest.url),
      });

      const middleware = requestSizeLimitMiddleware({ maxSize: 1024 });
      let parsedBody: unknown;
      const result = await middleware(context, async () => {
        // Request object must remain untouched (no Blob + new Request clone).
        expect(context.request).toBe(originalRequest);
        expect(context.rawBodyBytes).toBeInstanceOf(Uint8Array);
        expect(context.rawBodyBytes?.byteLength).toBe(encoded.byteLength);
        parsedBody = await parseContextJsonBody(context);
        return Response.json({ ok: true });
      });

      expect((result as Response).status).toBe(200);
      expect(parsedBody).toEqual({ message: '你好世界-Cicada', count: 42 });
    });

    it('falls back to request.json() when parseContextJsonBody is called without size-limit middleware', async () => {
      const request = new Request('http://localhost/v1/control/command', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ direct: true }),
      });
      const context = createContext({ request, method: 'POST', url: new URL(request.url) });

      await expect(parseContextJsonBody(context)).resolves.toEqual({ direct: true });
    });
  });

  describe('single-wrap MiddlewarePipeline header consolidation', () => {
    it('applies RateLimit, CORS, Security, and Request-ID headers in a single response wrap while preserving existing headers', async () => {
      const pipeline = createDefaultPipeline({
        enableCORS: true,
        corsOptions: { allowedOrigins: ['https://app.cicada.dev'] },
        enableRateLimit: true,
        rateLimitOptions: { windowMs: 60_000, maxRequests: 10 },
      });
      pipeline.use(async () => ({
        continue: false,
        response: Response.json(
          { ok: true },
          { headers: { 'X-Frame-Options': 'SAMEORIGIN', 'X-Custom': 'kept' } }
        ),
      }));

      const request = new Request('http://localhost/test', {
        method: 'GET',
        headers: {
          Origin: 'https://app.cicada.dev',
          'CF-Connecting-IP': '198.51.100.77',
          'X-Request-ID': 'req-single-wrap',
        },
      });
      const context = createContext({
        request,
        headers: {},
        url: new URL(request.url),
      });

      const response = await pipeline.execute(context);

      expect(response.status).toBe(200);
      expect(context.pendingResponseHeaders).toBeUndefined();
      expect(response.headers.get('X-Request-ID')).toBe('req-single-wrap');
      expect(response.headers.get('X-Frame-Options')).toBe('SAMEORIGIN');
      expect(response.headers.get('X-Custom')).toBe('kept');
      expect(response.headers.get('X-Content-Type-Options')).toBe('nosniff');
      expect(response.headers.get('Access-Control-Allow-Origin')).toBe('https://app.cicada.dev');
      expect(response.headers.get('Vary')).toBe('Origin');
      expect(response.headers.get('X-RateLimit-Limit')).toBe('10');
      expect(response.headers.get('X-RateLimit-Remaining')).toBe('9');
      await expect(response.json()).resolves.toEqual({ ok: true });
    });

    it('passes WebSocket upgrades through the full pipeline without cloning', async () => {
      for (const upgrade of [createUpgradeResponse(), createSocketAttachedResponse()]) {
        const pipeline = createDefaultPipeline({
          enableCORS: true,
          corsOptions: { allowedOrigins: ['*'] },
          enableRateLimit: true,
        });
        pipeline.use(async () => ({ continue: false, response: upgrade }));

        const response = await pipeline.execute(createContext());
        expect(response).toBe(upgrade);
      }
    });

    it('returns the original Response reference when no middleware mutates headers', async () => {
      const original = new Response('unchanged');
      const pipeline = new MiddlewarePipeline().use(async () => original);

      const response = await pipeline.execute(createContext());
      expect(response).toBe(original);
    });
  });

  describe('Router O(1) lookup parity', () => {
    it('matches static routes and single-segment /relay/:liveSession while rejecting invalid relay paths', () => {
      const router = new Router();
      router.registerRoutes({
        handleRoot: async () => new Response('root'),
        handleFavicon: async () => new Response(null, { status: 204 }),
      });

      expect(router.findRoute('/', 'GET')).toBeDefined();
      expect(router.findRoute('/health', 'GET')).toBeDefined();
      expect(router.findRoute('/v1/control/command', 'POST')).toBeDefined();
      expect(router.findRoute('/v1/control/command', 'GET')).toBeUndefined();
      expect(router.findRoute('/mcp', 'POST')).toBeDefined();
      expect(router.findRoute('/mcp', 'OPTIONS')).toBeDefined();
      expect(router.findRoute('/mcp', 'GET')).toBeDefined();
      expect(router.findRoute('/relay/live-abc', 'GET')).toBeDefined();
      expect(router.findRoute('/relay/', 'GET')).toBeUndefined();
      expect(router.findRoute('/relay/live-abc/extra', 'GET')).toBeUndefined();
      expect(router.findRoute('/relay/live-abc', 'POST')).toBeUndefined();
    });
  });

  describe('createDefaultPipeline', () => {
    it.each([
      undefined,
      { enableCORS: true },
      { enableRateLimit: true },
      { enableSecurity: false, enableLogging: false },
    ])('creates a pipeline for options %j', options => {
      expect(createDefaultPipeline(options)).toBeInstanceOf(MiddlewarePipeline);
    });
  });
});
