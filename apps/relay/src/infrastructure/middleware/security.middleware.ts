/**
 * 安全中间件
 */

import type { Middleware, PendingResponseHeader } from './types';
import {
  applyPendingHeadersToResponse,
  extractResponse,
  isWebSocketUpgradeResponse,
  replaceMiddlewareResponse,
} from './types';
import { sanitizePathname } from '../../presentation/request-url-sanitizer';

const EMPTY_BODY_BYTES = new Uint8Array(0);

const SECURITY_HEADERS: readonly PendingResponseHeader[] = [
  { name: 'X-Content-Type-Options', value: 'nosniff', ifAbsent: true },
  { name: 'X-Frame-Options', value: 'DENY', ifAbsent: true },
  { name: 'X-XSS-Protection', value: '1; mode=block', ifAbsent: true },
  { name: 'Referrer-Policy', value: 'strict-origin-when-cross-origin', ifAbsent: true },
  { name: 'Content-Security-Policy', value: "default-src 'self'", ifAbsent: true },
];

/**
 * 安全头中间件
 */
export function securityHeadersMiddleware(): Middleware {
  return async (context, next) => {
    const result = await next();

    const response = extractResponse(result);
    if (!response) {
      return result;
    }

    // WebSocket 升级响应头部不可变，直接返回
    if (isWebSocketUpgradeResponse(response)) {
      return result;
    }

    if (context.pendingResponseHeaders) {
      for (let i = 0; i < SECURITY_HEADERS.length; i++) {
        context.pendingResponseHeaders.push(SECURITY_HEADERS[i]);
      }
      return result;
    }

    const decorated = applyPendingHeadersToResponse(response, SECURITY_HEADERS);
    return decorated === response ? result : replaceMiddlewareResponse(result, decorated);
  };
}

/**
 * 请求体大小限制中间件
 *
 * M11: 不再仅依赖 content-length 头（可被绕过）。合法且超限的 content-length
 * 早退 413；其余所有请求体（含 content-length 缺失/畸形/少报）一律流式
 * 累计实际字节数，超限即中断并返回 413；未超限则将单次读取的 Uint8Array
 * 缓存在 context.rawBodyBytes 供下游直接消费，避免 Blob + new Request 二次缓冲。
 */
export function requestSizeLimitMiddleware(options: { maxSize?: number } = {}): Middleware {
  const maxSize = options.maxSize ?? 10 * 1024; // 默认 10KB

  return async (context, next) => {
    // 只检查有请求体的方法
    if (context.method === 'POST' || context.method === 'PUT' || context.method === 'PATCH') {
      const contentLength = context.request.headers.get('content-length');

      if (contentLength !== null) {
        const size = parseInt(contentLength, 10);
        if (Number.isFinite(size) && size > maxSize) {
          context.logger.warn('Request body too large', {
            requestId: context.requestId,
            context: {
              size,
              maxSize,
              method: context.method,
              path: sanitizePathname(context.url.pathname),
            },
            tags: ['security', 'request-size'],
          });

          return {
            continue: false,
            response: Response.json(
              {
                ok: false,
                code: 'payload_too_large',
                error: 'Request body too large',
                details: {
                  maxSize,
                  receivedSize: size,
                },
              },
              { status: 413 }
            ),
          };
        }
      }

      // 其余所有请求体（content-length 缺失/畸形/少报）：流式累计实际字节，超限中断
      if (context.request.body) {
        const reader = context.request.body.getReader();
        let firstChunk: Uint8Array | undefined;
        let extraChunks: Uint8Array[] | undefined;
        let total = 0;
        try {
          for (;;) {
            const { done, value } = await reader.read();
            if (done) {
              break;
            }
            if (value && value.byteLength > 0) {
              total += value.byteLength;
              if (total > maxSize) {
                await reader.cancel();
                context.logger.warn('Request body exceeded limit (streamed)', {
                  requestId: context.requestId,
                  context: {
                    size: total,
                    maxSize,
                    method: context.method,
                    path: sanitizePathname(context.url.pathname),
                  },
                  tags: ['security', 'request-size'],
                });
                return {
                  continue: false,
                  response: Response.json(
                    {
                      ok: false,
                      code: 'payload_too_large',
                      error: 'Request body too large',
                      details: {
                        maxSize,
                        receivedSize: total,
                      },
                    },
                    { status: 413 }
                  ),
                };
              }
              if (firstChunk === undefined) {
                firstChunk = value;
              } else if (extraChunks === undefined) {
                extraChunks = [firstChunk, value];
              } else {
                extraChunks.push(value);
              }
            }
          }
        } finally {
          reader.releaseLock();
        }

        if (extraChunks !== undefined) {
          const combined = new Uint8Array(total);
          let offset = 0;
          for (let i = 0; i < extraChunks.length; i++) {
            const chunk = extraChunks[i];
            combined.set(chunk, offset);
            offset += chunk.byteLength;
          }
          context.rawBodyBytes = combined;
        } else {
          context.rawBodyBytes = firstChunk ?? EMPTY_BODY_BYTES;
        }
        context.rawBodyText = undefined;
      }
    }

    return next();
  };
}
