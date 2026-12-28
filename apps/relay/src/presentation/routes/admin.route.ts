/**
 * Admin Routes
 * 运维管理端点。默认关闭：仅在配置了 CICADA_ADMIN_TOKEN 时可用，
 * 所有请求要求 `Authorization: Bearer <token>`。
 */

import type { MiddlewareContext } from '../../types';
import { isValidDeviceId, normalizeDeviceId } from '@cicada/shared';
import { SESSION_CONSTANTS } from '../../config/constants';
import { toDurableObjectRequest } from '../../infrastructure/cloudflare/worker-fetch-adapter';
import { rejectUnlessAdmin } from '../admin-auth';
import { createPublicServerErrorResponse } from '../public-error-response';

/**
 * POST /v1/admin/device-reset { device_id }
 * 解除设备的身份绑定——换机、重装或密钥丢失后，解绑再用新注册码登记的唯一通道。
 */
export async function handleAdminDeviceResetRoute(context: MiddlewareContext): Promise<Response> {
  const { request, env, logger, requestId } = context;

  const rejected = rejectUnlessAdmin(context);
  if (rejected) {
    return rejected;
  }

  let body: { device_id?: string };
  try {
    body = (await request.json()) as { device_id?: string };
  } catch {
    return Response.json(
      { ok: false, error: 'Request body must be JSON', code: 'invalid_body' },
      { status: 400 }
    );
  }
  const deviceId = typeof body.device_id === 'string' ? normalizeDeviceId(body.device_id) : '';
  if (!deviceId || !isValidDeviceId(deviceId)) {
    return Response.json(
      { ok: false, error: 'Valid device_id is required', code: 'invalid_device_id' },
      { status: 400 }
    );
  }

  if (!env.CICADA_SESSIONS) {
    return Response.json(
      { ok: false, error: 'Session registry service is unavailable.', code: 'service_unavailable' },
      { status: 503 }
    );
  }

  try {
    const registryId = env.CICADA_SESSIONS.idFromName(SESSION_CONSTANTS.REGISTRY_DO_NAME);
    const registry = env.CICADA_SESSIONS.get(registryId);
    const response = await registry.fetch(
      toDurableObjectRequest(
        new Request('http://registry/registry/admin-reset-device', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'X-Request-ID': requestId },
          body: JSON.stringify({ deviceId }),
        })
      )
    );
    let payload: Record<string, unknown>;
    try {
      payload = (await response.json()) as Record<string, unknown>;
    } catch {
      payload = { ok: false, error: 'Registry returned non-JSON response', code: 'registry_error' };
    }
    if (response.ok) {
      logger.info('Admin device reset', {
        requestId,
        context: { deviceId, existed: payload.existed === true },
        tags: ['admin', 'device-reset'],
      });
    } else {
      logger.warn('Admin device reset rejected', {
        requestId,
        context: { deviceId, status: response.status },
        tags: ['admin', 'device-reset', 'warning'],
      });
    }
    return Response.json(payload, { status: response.status });
  } catch (error) {
    logger.error('Admin device reset failed', {
      requestId,
      error: error as Error,
      tags: ['admin', 'device-reset', 'error'],
    });
    return createPublicServerErrorResponse(requestId);
  }
}

/**
 * POST /v1/admin/enrollment-codes
 * 签发一次性注册码：10 分钟内有效、只能用一次，供未绑定的 deviceId 首次登记。
 * 明文只在这次响应里出现，注册表只存哈希。
 */
export async function handleAdminEnrollmentCodeRoute(
  context: MiddlewareContext
): Promise<Response> {
  const { env, logger, requestId } = context;

  const rejected = rejectUnlessAdmin(context);
  if (rejected) {
    return rejected;
  }

  if (!env.CICADA_SESSIONS) {
    return Response.json(
      { ok: false, error: 'Session registry service is unavailable.', code: 'service_unavailable' },
      { status: 503 }
    );
  }

  try {
    const registryId = env.CICADA_SESSIONS.idFromName(SESSION_CONSTANTS.REGISTRY_DO_NAME);
    const registry = env.CICADA_SESSIONS.get(registryId);
    const response = await registry.fetch(
      toDurableObjectRequest(
        new Request('http://registry/registry/admin-enrollment-code', {
          method: 'POST',
          headers: { 'X-Request-ID': requestId },
        })
      )
    );
    let payload: Record<string, unknown>;
    try {
      payload = (await response.json()) as Record<string, unknown>;
    } catch {
      payload = { ok: false, error: 'Registry returned non-JSON response', code: 'registry_error' };
    }
    // 只记状态和过期时间，明文注册码不进日志。
    if (response.ok) {
      logger.info('Admin enrollment code issued', {
        requestId,
        context: { status: response.status, expiresAt: payload.expiresAt },
        tags: ['admin', 'enrollment-code'],
      });
    } else {
      logger.warn('Admin enrollment code issue rejected', {
        requestId,
        context: { status: response.status },
        tags: ['admin', 'enrollment-code', 'warning'],
      });
    }
    // 管理员可直接分享一个邀请地址。片段不随 HTTP 请求发送，Mac 在保存地址前将其取出。
    if (
      response.ok &&
      typeof payload.enrollmentCode === 'string' &&
      context.request.headers.get('Accept') === 'text/uri-list'
    ) {
      const invitation = new URL(context.request.url);
      invitation.pathname = '/';
      invitation.search = '';
      invitation.hash = payload.enrollmentCode;
      return new Response(invitation.href, {
        status: response.status,
        headers: { 'Cache-Control': 'no-store', 'Content-Type': 'text/uri-list' },
      });
    }
    return Response.json(payload, {
      status: response.status,
      headers: { 'Cache-Control': 'no-store' },
    });
  } catch (error) {
    logger.error('Admin enrollment code issue failed', {
      requestId,
      error: error as Error,
      tags: ['admin', 'enrollment-code', 'error'],
    });
    return createPublicServerErrorResponse(requestId);
  }
}
