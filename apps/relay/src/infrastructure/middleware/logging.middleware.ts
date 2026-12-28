/**
 * 日志中间件
 */

import type { Middleware } from './types';
import { extractResponse, isControlResult, isWebSocketUpgradeResponse } from './types';
import { sanitizeRequestUrl } from '../../presentation/request-url-sanitizer';

const SAFE_REQUEST_ID_PATTERN = /^[A-Za-z0-9._-]{1,128}$/;

/**
 * 生成请求ID中间件
 */
export function requestIdMiddleware(): Middleware {
  return async (context, next) => {
    // 仅接受安全字符集且长度受控的客户端 X-Request-ID，防止控制字符、超长日志注入或敏感串回显。
    const rawRequestId = context.headers['x-request-id']?.trim();
    if (rawRequestId && SAFE_REQUEST_ID_PATTERN.test(rawRequestId)) {
      context.requestId = rawRequestId;
    } else {
      context.requestId = `req_${Date.now()}_${Math.random().toString(36).slice(2, 11)}`;
    }

    const sanitizedUrl = new URL(sanitizeRequestUrl(context.url));
    const route = normalizeRoute(sanitizedUrl.pathname);

    context.logger.info(`Request started: ${context.method} ${route}`, {
      requestId: context.requestId,
      context: { method: context.method, route },
      tags: ['request', 'start'],
    });

    const result = await next();
    const response = extractResponse(result);
    if (!response || isWebSocketUpgradeResponse(response) || response.headers.has('X-Request-ID')) {
      return result;
    }

    const headers = new Headers(response.headers);
    headers.set('X-Request-ID', context.requestId);
    const decorated = new Response(response.body, {
      status: response.status,
      statusText: response.statusText,
      headers,
    });
    return isControlResult(result) ? { ...result, response: decorated } : decorated;
  };
}

/**
 * 请求日志中间件
 */
export function loggingMiddleware(): Middleware {
  return async (context, next) => {
    const startTime = Date.now();
    const route = normalizeRoute(context.url.pathname);
    const doOperation = getDurableObjectOperation(context.url.pathname);
    const isWebSocketUpgrade =
      context.request.headers.get('Upgrade')?.toLowerCase() === 'websocket';

    const result = await next();

    const duration = Date.now() - startTime;

    const response = extractResponse(result);

    if (response) {
      const status = response.status;

      // WebSocket 升级响应（101）头部不可变，跳过日志记录以避免错误
      if (isWebSocketUpgradeResponse(response)) {
        context.logger.info('WebSocket upgrade completed', {
          requestId: context.requestId,
          context: {
            route,
            status,
            duration_ms: duration,
            do_operation: doOperation,
            websocket_outcome: 'upgraded',
          },
          tags: ['websocket', 'success'],
        });
        return result;
      }

      if (status >= 400) {
        context.logger.warn(`Request failed: ${status}`, {
          requestId: context.requestId,
          context: {
            route,
            status,
            error_type: status >= 500 ? 'server_error' : 'client_error',
            duration_ms: duration,
            do_operation: doOperation,
            ...(isWebSocketUpgrade ? { websocket_outcome: 'upgrade_failed' } : {}),
          },
          tags: ['request', 'error'],
        });
      } else {
        context.logger.info(`Request completed: ${status}`, {
          requestId: context.requestId,
          context: { route, status, duration_ms: duration, do_operation: doOperation },
          tags: ['request', 'success'],
        });
      }
    } else if (isControlResult(result) && !result.continue) {
      context.logger.warn('Request completed with no response', {
        requestId: context.requestId,
        context: {
          route,
          error_type: 'missing_response',
          duration_ms: duration,
          do_operation: doOperation,
        },
        tags: ['request', 'error'],
      });
    }

    return result;
  };
}

function normalizeRoute(pathname: string): string {
  return pathname.startsWith('/relay/') ? '/relay/:liveSession' : pathname;
}

function getDurableObjectOperation(pathname: string): string | undefined {
  if (pathname.startsWith('/relay/')) {
    return 'websocket_upgrade';
  }
  if (pathname === '/v1/control/command') {
    return 'control_command';
  }
  if (pathname === '/mcp') {
    return 'mcp_gateway';
  }
  if (pathname === '/devices') {
    return 'registry_devices';
  }
  if (pathname === '/status') {
    return 'registry_status';
  }
  if (pathname === '/health') {
    return 'registry_health';
  }
  if (pathname === '/v1/admin/device-reset') {
    return 'registry_admin_reset_device';
  }
  if (pathname === '/v1/admin/enrollment-codes') {
    return 'registry_admin_enrollment_code';
  }
  return undefined;
}
