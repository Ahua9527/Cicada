/**
 * Session Controller
 * Handles WebSocket session management
 */

import type { MiddlewareContext } from '../../types';
import { SESSION_CONSTANTS } from '../../config/constants';
import { isValidDeviceId, normalizeDeviceId } from '@cicada/shared';
import {
  toDurableObjectRequest,
  toWorkerResponse,
} from '../../infrastructure/cloudflare/worker-fetch-adapter';
import { createPublicServerErrorResponse } from '../public-error-response';

/**
 * M10: relay 边界允许的最大 sessionId 长度，防止超长标识符打满 DO storage。
 */
const MAX_SESSION_ID_LENGTH = 256;

/**
 * Session Controller
 */
export class SessionController {
  /**
   * Handle WebSocket connection
   */
  static async handleWebSocketConnection(context: MiddlewareContext): Promise<Response> {
    const { request, logger, requestId } = context;
    const url = new URL(request.url);

    if (url.pathname.startsWith('/relay/')) {
      return this.handleRelayTransportConnection(context);
    }

    logger.warn('Unsupported WebSocket route', {
      requestId,
      context: { pathname: url.pathname },
      tags: ['websocket', 'routing'],
    });
    return Response.json(
      {
        ok: false,
        error: 'API endpoint not found',
        path: url.pathname,
      },
      { status: 404 }
    );
  }

  private static async handleRelayTransportConnection(
    context: MiddlewareContext
  ): Promise<Response> {
    const { request, env, logger, requestId } = context;
    const url = new URL(request.url);

    // 必须要求真实 WebSocket 升级头，避免普通 HTTP 请求被伪造成升级请求而误烧一次性注册码或踢掉在线设备。
    const upgradeHeader = request.headers.get('Upgrade') ?? '';
    if (upgradeHeader.toLowerCase() !== 'websocket') {
      return Response.json(
        {
          ok: false,
          error: 'WebSocket upgrade is required.',
          code: 'upgrade_required',
        },
        {
          status: 426,
          headers: {
            Upgrade: 'websocket',
          },
        }
      );
    }

    let target: string;
    try {
      target = decodeURIComponent(url.pathname.split('/').pop() ?? '');
    } catch {
      return Response.json(
        {
          ok: false,
          error: 'Malformed relay target encoding.',
          code: 'invalid_relay_connection',
        },
        { status: 400 }
      );
    }

    if (!target) {
      return Response.json(
        {
          ok: false,
          error: 'Missing relay target',
          code: 'invalid_relay_connection',
        },
        { status: 400 }
      );
    }

    // 注册表 DO 只供内部调用，不能作为设备房间被直连。
    if (target === SESSION_CONSTANTS.REGISTRY_DO_NAME) {
      return Response.json(
        {
          ok: false,
          error: 'Invalid relay target',
          code: 'invalid_relay_connection',
        },
        { status: 400 }
      );
    }

    // M10: 在转发到 DO 前复用 shared 校验，避免非法 deviceId/sessionId 进入 DO 存储。
    if (target.length > MAX_SESSION_ID_LENGTH) {
      return Response.json(
        {
          ok: false,
          error: 'Relay target session id is too long.',
          code: 'invalid_relay_connection',
        },
        { status: 400 }
      );
    }

    try {
      const rawDeviceId = request.headers.get('x-device-id');
      const publicKey = request.headers.get('x-agent-identity-public-key');
      if (!rawDeviceId || !publicKey) {
        return Response.json(
          {
            ok: false,
            error: 'Agent relay connection requires x-device-id and x-agent-identity-public-key',
            code: 'missing_agent_identity',
          },
          { status: 400 }
        );
      }
      const deviceId = normalizeDeviceId(rawDeviceId);
      if (!isValidDeviceId(deviceId)) {
        return Response.json(
          {
            ok: false,
            error: 'Agent relay connection has invalid x-device-id format.',
            code: 'invalid_agent_identity',
          },
          { status: 400 }
        );
      }

      const sessionId = target;
      // 按稳定 deviceId 定位唯一设备房间 DO，避免每次重连随机 live-<uuid> 泄漏大量僵尸房间并确保旧连接被 AGENT_REPLACED 替换。
      const sessionManager = env.CICADA_SESSIONS.get(env.CICADA_SESSIONS.idFromName(deviceId));
      const headers = new Headers(request.headers);
      headers.set('X-Session-ID', sessionId);
      headers.set('X-Request-ID', requestId);
      headers.set('X-Device-ID', deviceId);
      headers.set('X-Agent-Identity-Public-Key', publicKey);
      for (const [source, targetHeader] of [
        ['x-device-name', 'X-Device-Name'],
        ['x-agent-registration-timestamp', 'X-Agent-Registration-Timestamp'],
        ['x-agent-registration-nonce', 'X-Agent-Registration-Nonce'],
        ['x-agent-registration-signature', 'X-Agent-Registration-Signature'],
        ['x-agent-enrollment-code', 'X-Agent-Enrollment-Code'],
        ['x-agent-pairing', 'X-Agent-Pairing'],
      ]) {
        const value = request.headers.get(source);
        if (value) {
          headers.set(targetHeader, value);
        }
      }

      const forwardedRequest = new Request(request.url, {
        method: request.method,
        headers,
      });
      const response = await sessionManager.fetch(toDurableObjectRequest(forwardedRequest));
      return toWorkerResponse(response);
    } catch (error) {
      logger.error('Relay transport connection failed', {
        requestId,
        error: error as Error,
        tags: ['relay', 'websocket', 'error'],
      });
      return createPublicServerErrorResponse(requestId);
    }
  }
}
