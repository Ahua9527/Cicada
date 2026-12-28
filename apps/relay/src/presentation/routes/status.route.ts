/**
 * Status Routes
 * Handles status query endpoints
 */

import type { MiddlewareContext } from '../../types';
import { isValidDeviceId, normalizeDeviceId } from '@cicada/shared';
import { rejectUnlessAdmin } from '../admin-auth';
import { DeviceController } from '../controllers';

/**
 * Status route handler
 */
export async function handleStatusRoute(context: MiddlewareContext): Promise<Response> {
  const url = new URL(context.request.url);
  const rawDeviceId = url.searchParams.get('device_id');

  if (!rawDeviceId) {
    // Return system status
    return DeviceController.getSystemStatus(context);
  }

  // 单台设备的状态需要管理员令牌；不带 device_id 的系统状态保持公开
  const rejected = rejectUnlessAdmin(context);
  if (rejected) {
    return rejected;
  }

  const deviceId = normalizeDeviceId(rawDeviceId);
  if (!isValidDeviceId(deviceId)) {
    return Response.json(
      { ok: false, code: 'invalid_device_id', error: 'Valid device_id (MAC_<32 hex>) is required.' },
      { status: 400 }
    );
  }

  return DeviceController.getDeviceStatus(context, deviceId);
}
