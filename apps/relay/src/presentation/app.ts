/**
 * CicadaRelay Application
 * Main application class with middleware pipeline and routing
 */

import type { Env, MiddlewareContext } from '../types';
import { getLogger, type Logger } from '../infrastructure/logger';
import {
  MiddlewarePipeline,
  requestIdMiddleware,
  loggingMiddleware,
  securityHeadersMiddleware,
  corsMiddleware,
  rateLimitMiddleware,
  requestSizeLimitMiddleware,
} from '../infrastructure/middleware';
import { Router } from './router';
import { sanitizeRequestUrl } from './request-url-sanitizer';
import { API_CONSTANTS } from '../config/constants';
import {
  createPublicServerErrorResponse,
  enforcePublicServerErrorResponse,
  generateRequestId,
} from './public-error-response';

const EMPTY_HEADERS: Record<string, string> = Object.freeze({});

/**
 * CicadaRelay App
 */
export class CicadaRelayApp {
  private pipeline: MiddlewarePipeline;
  private logger: Logger;
  private router: Router;
  private env?: Env;

  constructor(env?: Env) {
    this.env = env;
    this.logger = getLogger({
      enableConsole: true,
      enableStructured: true,
      // The app lives for the isolate's lifetime; keep its in-memory log buffer small.
      maxLogs: 100,
      env: env,
    });

    this.router = new Router();
    this.router.registerRoutes({
      handleRoot: this.handleRoot.bind(this),
      handleFavicon: this.handleFavicon.bind(this),
    });
    this.pipeline = this.createPipeline();
  }

  /**
   * Create middleware pipeline
   */
  private createPipeline(): MiddlewarePipeline {
    const enableCORS = this.env?.ENABLE_CORS === 'true';
    const enableRateLimit = this.env?.RATE_LIMIT_ENABLED !== 'false';

    const pipeline = new MiddlewarePipeline();

    // Basic middleware
    pipeline.use(requestIdMiddleware());
    pipeline.use(loggingMiddleware());
    pipeline.use(securityHeadersMiddleware());

    // CORS middleware placed before size/rate limits so 413/429 responses carry CORS headers.
    if (enableCORS) {
      const allowedOrigins = this.env?.ALLOWED_ORIGINS
        ? this.env.ALLOWED_ORIGINS.split(',')
            .map(origin => origin.trim())
            .filter(Boolean)
        : ['http://localhost:3000', 'http://localhost:5173'];

      pipeline.use(
        corsMiddleware({
          allowedOrigins,
          allowedMethods: ['GET', 'POST', 'OPTIONS'],
          allowedHeaders: [
            'Content-Type',
            'Authorization',
            'mcp-session-id',
            'MCP-Protocol-Version',
            'X-Request-ID',
            'X-Device-ID',
            'X-Device-Name',
            'X-Agent-Identity-Public-Key',
            'X-Agent-Registration-Timestamp',
            'X-Agent-Registration-Nonce',
            'X-Agent-Registration-Signature',
            'X-Agent-Enrollment-Code',
          ],
          exposedHeaders: ['MCP-Protocol-Version', 'mcp-session-id', 'X-Request-ID'],
          enabled: true,
        })
      );
    }

    // Rate limiting before body size buffering so oversized requests count against rate limits
    // and already rate-limited IPs never force 10KB request buffering.
    if (enableRateLimit) {
      pipeline.use(
        rateLimitMiddleware({
          windowMs: 60 * 1000,
          maxRequests: 100,
        })
      );
    }

    // Request body size limit
    pipeline.use(requestSizeLimitMiddleware({ maxSize: 10 * 1024 }));

    // Router middleware
    pipeline.use(this.router.createMiddleware());

    return pipeline;
  }

  /**
   * Handle request
   */
  // eslint-disable-next-line no-undef
  async handle(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);

    const context: MiddlewareContext = {
      request,
      env,
      // requestIdMiddleware sets requestId on entry; avoid generating a throwaway ID here.
      requestId: '',
      logger: this.logger,
      timestamp: Date.now(),
      url,
      method: request.method,
      // Middleware reads headers lazily via request.headers.get() unless overridden in tests.
      headers: EMPTY_HEADERS,
      executionContext: ctx,
    };

    try {
      const pipelineResponse = await this.pipeline.execute(context);
      const resolvedRequestId =
        context.requestId.length > 0 ? context.requestId : generateRequestId();
      const response = enforcePublicServerErrorResponse(pipelineResponse, resolvedRequestId);

      return response;
    } catch (error) {
      const resolvedRequestId =
        context.requestId.length > 0 ? context.requestId : generateRequestId();
      this.logger.error('Request handling failed', {
        requestId: resolvedRequestId,
        error: error as Error,
        context: {
          route: url.pathname.startsWith('/relay/') ? '/relay/:liveSession' : url.pathname,
          error_type: error instanceof Error ? error.name : 'UnknownError',
          duration_ms: Date.now() - context.timestamp,
          ...(request.headers.get('Upgrade')?.toLowerCase() === 'websocket'
            ? { websocket_outcome: 'upgrade_failed' }
            : {}),
        },
        tags: ['request', 'error'],
      });

      return createPublicServerErrorResponse(resolvedRequestId);
    }
  }

  private async handleRoot(_context: MiddlewareContext): Promise<Response> {
    return Response.json({
      ok: true,
      message: 'CicadaRelay API Server',
      version: API_CONSTANTS.VERSION,
      status: 'running',
      endpoints: {
        agent_websocket: '/relay/:liveSession',
        control_command: '/v1/control/command',
        mcp: '/mcp',
        status: '/status',
        devices: '/devices',
        health: '/health',
      },
      timestamp: Date.now(),
    });
  }

  private async handleFavicon(_context: MiddlewareContext): Promise<Response> {
    return new Response(null, { status: 204 });
  }

  private sanitizeUrl(rawUrl: string): string {
    return sanitizeRequestUrl(rawUrl);
  }
}
