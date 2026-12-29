/**
 * CORS中间件
 */

import type { Middleware, PendingResponseHeader } from './types';
import {
  applyPendingHeadersToResponse,
  extractResponse,
  isWebSocketUpgradeResponse,
  replaceMiddlewareResponse,
} from './types';

export interface CorsOptions {
  allowedOrigins?: string[];
  allowedMethods?: string[];
  allowedHeaders?: string[];
  exposedHeaders?: string[];
  maxAge?: number;
  enabled?: boolean;
}

/**
 * CORS中间件
 *
 * M12: allowedOrigins 为空时默认拒绝（不返回 CORS 头），只有显式配置
 * allowedOrigins（含 '*'）才放行。这是更安全的默认值。
 */
export function corsMiddleware(options: CorsOptions = {}): Middleware {
  const {
    allowedOrigins = [],
    allowedMethods = ['GET', 'POST', 'PUT', 'DELETE', 'OPTIONS'],
    allowedHeaders = ['Content-Type', 'Authorization', 'X-Request-ID'],
    exposedHeaders = [],
    maxAge = 86400,
    enabled = true,
  } = options;

  const hasAllowedOrigins = allowedOrigins.length > 0;
  const allowsWildcard = hasAllowedOrigins && allowedOrigins.includes('*');
  const allowedOriginSet =
    hasAllowedOrigins && !allowsWildcard ? new Set(allowedOrigins) : null;
  const methodsHeader = allowedMethods.join(', ');
  const headersHeader = allowedHeaders.join(', ');
  const exposedHeadersHeader = exposedHeaders.length > 0 ? exposedHeaders.join(', ') : null;
  const maxAgeHeader = maxAge.toString();

  const resolveAllowOrigin = (origin: string): string | null => {
    if (!hasAllowedOrigins) {
      return null;
    }
    if (allowsWildcard) {
      return '*';
    }
    if (origin !== '' && allowedOriginSet !== null && allowedOriginSet.has(origin)) {
      return origin;
    }
    return null;
  };

  const pushCorsHeaders = (
    target: PendingResponseHeader[],
    allowOrigin: string
  ): void => {
    target.push({ name: 'Access-Control-Allow-Origin', value: allowOrigin });
    if (!allowsWildcard) {
      target.push({ name: 'Vary', value: 'Origin' });
    }
    target.push({ name: 'Access-Control-Allow-Methods', value: methodsHeader });
    target.push({ name: 'Access-Control-Allow-Headers', value: headersHeader });
    if (exposedHeadersHeader !== null) {
      target.push({ name: 'Access-Control-Expose-Headers', value: exposedHeadersHeader });
    }
    target.push({ name: 'Access-Control-Max-Age', value: maxAgeHeader });
  };

  return async (context, next) => {
    if (!enabled) {
      return next();
    }

    // OPTIONS 请求处理：
    // - `/mcp` 的 OPTIONS 由路由返回 204 + Allow + MCP-Protocol-Version，再叠加 CORS 头，避免启用 CORS 时吞掉 MCP 能力发现头；
    // - 无 Origin 头的普通 OPTIONS 也透传给下游路由；
    // - 其余带 Origin 的浏览器 CORS 预检直接返回 200 + CORS 头。
    const requestOrigin = context.request.headers.get('Origin') ?? '';
    if (context.method === 'OPTIONS' && requestOrigin !== '' && context.url.pathname !== '/mcp') {
      const allowOrigin = resolveAllowOrigin(requestOrigin);
      const corsHeaders: Record<string, string> = {};
      if (allowOrigin !== null) {
        corsHeaders['Access-Control-Allow-Origin'] = allowOrigin;
        if (!allowsWildcard) {
          corsHeaders['Vary'] = 'Origin';
        }
        corsHeaders['Access-Control-Allow-Methods'] = methodsHeader;
        corsHeaders['Access-Control-Allow-Headers'] = headersHeader;
        if (exposedHeadersHeader !== null) {
          corsHeaders['Access-Control-Expose-Headers'] = exposedHeadersHeader;
        }
        corsHeaders['Access-Control-Max-Age'] = maxAgeHeader;
      }
      return new Response(null, {
        status: 200,
        headers: corsHeaders,
      });
    }

    const result = await next();

    const response = extractResponse(result);
    if (!response) {
      return result;
    }

    // WebSocket 升级响应头部不可变，直接返回
    if (isWebSocketUpgradeResponse(response)) {
      return result;
    }

    const allowOrigin = resolveAllowOrigin(requestOrigin);
    if (allowOrigin === null) {
      return result;
    }

    if (context.pendingResponseHeaders) {
      pushCorsHeaders(context.pendingResponseHeaders, allowOrigin);
      return result;
    }

    const pending: PendingResponseHeader[] = [];
    pushCorsHeaders(pending, allowOrigin);
    const decorated = applyPendingHeadersToResponse(response, pending);
    return replaceMiddlewareResponse(result, decorated);
  };
}
