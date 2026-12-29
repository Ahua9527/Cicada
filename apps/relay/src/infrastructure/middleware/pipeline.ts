/**
 * 中间件管道
 */

import type {
  MiddlewareContext,
  Middleware,
  MiddlewareResult,
  PendingResponseHeader,
} from './types';
import { applyPendingHeadersToResponse, extractResponse } from './types';
import {
  createPublicServerErrorResponse,
  generateRequestId,
} from '../../presentation/public-error-response';

/**
 * 中间件管道类
 */
export class MiddlewarePipeline {
  private middlewares: Middleware[] = [];

  /**
   * 添加中间件到管道
   */
  use(middleware: Middleware): this {
    this.middlewares.push(middleware);
    return this;
  }

  /**
   * 执行中间件管道
   */
  async execute(context: MiddlewareContext): Promise<Response> {
    let index = 0;
    const pendingHeaders: PendingResponseHeader[] = [];
    context.pendingResponseHeaders = pendingHeaders;

    const next = async (): Promise<MiddlewareResult> => {
      if (index >= this.middlewares.length) {
        return { continue: true };
      }

      const middleware = this.middlewares[index++];
      return await middleware(context, next);
    };

    try {
      const result = await next();

      const response = extractResponse(result);
      if (response) {
        return applyPendingHeadersToResponse(response, pendingHeaders);
      }

      // 如果所有中间件都执行完成但没有返回响应，返回404
      return new Response(
        JSON.stringify({
          ok: false,
          error: 'API endpoint not found',
          path: context.url.pathname,
        }),
        {
          status: 404,
          headers: { 'Content-Type': 'application/json' },
        }
      );
    } catch (error) {
      const requestId =
        context.requestId.length > 0 ? context.requestId : generateRequestId();
      // WebSocket 升级后的错误通常表示连接已成功建立
      // 记录警告但不返回错误响应（可能连接已经升级）
      if (context.url.pathname.startsWith('/relay/')) {
        context.logger.warn('WebSocket pipeline error (connection may be established)', {
          requestId,
          error: error as Error,
          tags: ['websocket', 'error', 'ignored'],
        });
        return createPublicServerErrorResponse(requestId);
      }

      context.logger.error('Pipeline error occurred', {
        requestId,
        error: error as Error,
        tags: ['middleware', 'error'],
      });

      return createPublicServerErrorResponse(requestId);
    } finally {
      context.pendingResponseHeaders = undefined;
    }
  }
}
