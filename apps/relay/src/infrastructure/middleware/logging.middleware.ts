/**
 * 日志中间件
 */

import type { Middleware } from './types';
import {
  applyPendingHeadersToResponse,
  extractResponse,
  isControlResult,
  isWebSocketUpgradeResponse,
  readContextHeader,
  replaceMiddlewareResponse,
} from './types';
import { generateRequestId } from '../../presentation/public-error-response';

const SAFE_REQUEST_ID_PATTERN = /^[A-Za-z0-9._-]{1,128}$/;

const STATIC_DO_OPERATIONS: Readonly<Record<string, string>> = {
  '/v1/control/command': 'control_command',
  '/mcp': 'mcp_gateway',
  '/devices': 'registry_devices',
  '/status': 'registry_status',
  '/health': 'registry_health',
  '/v1/admin/device-reset': 'registry_admin_reset_device',
  '/v1/admin/enrollment-codes': 'registry_admin_enrollment_code',
};

/**
 * 生成请求ID中间件
 */
export function requestIdMiddleware(): Middleware {
  return async (context, next) => {
    // 仅接受安全字符集且长度受控的客户端 X-Request-ID，防止控制字符、超长日志注入或敏感串回显。
    const rawRequestId = readContextHeader(context, 'x-request-id')?.trim();
    if (rawRequestId && SAFE_REQUEST_ID_PATTERN.test(rawRequestId)) {
      context.requestId = rawRequestId;
    } else {
      context.requestId = generateRequestId();
    }

    const route = normalizeRoute(context.url.pathname);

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

    if (context.pendingResponseHeaders) {
      context.pendingResponseHeaders.push({
        name: 'X-Request-ID',
        value: context.requestId,
        ifAbsent: true,
      });
      return result;
    }

    const decorated = applyPendingHeadersToResponse(response, [
      { name: 'X-Request-ID', value: context.requestId, ifAbsent: true },
    ]);
    return decorated === response ? result : replaceMiddlewareResponse(result, decorated);
  };
}

/**
 * 请求日志中间件
 */
export function loggingMiddleware(): Middleware {
  return async (context, next) => {
    const startTime = Date.now();
    const pathname = context.url.pathname;
    const route = normalizeRoute(pathname);
    const doOperation = getDurableObjectOperation(pathname);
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
  return STATIC_DO_OPERATIONS[pathname];
}
