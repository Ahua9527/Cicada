/**
 * WebSocket Routes
 * Handles WebSocket connection endpoints
 */

import { isValidDeviceId, normalizeDeviceId } from '@cicada/shared';
import type { MiddlewareContext } from '../../types';
import { SessionController } from '../controllers';
import { createPublicServerErrorResponse } from '../public-error-response';
import { rememberDirectDevice } from './control.route';

/**
 * WebSocket route handler
 */
export async function handleWebSocketRoute(context: MiddlewareContext): Promise<Response> {
  try {
    const response = await SessionController.handleWebSocketConnection(context);
    if (response.status === 101 || response.status === 200) {
      const rawDeviceId = context.request.headers.get('x-device-id');
      if (rawDeviceId) {
        const deviceId = normalizeDeviceId(rawDeviceId);
        if (isValidDeviceId(deviceId)) {
          rememberDirectDevice(context.env.CICADA_SESSIONS, deviceId);
        }
      }
    }
    return response;
  } catch (error) {
    context.logger.error('WebSocket route failed', {
      requestId: context.requestId,
      error: error as Error,
      tags: ['websocket', 'error'],
    });
    return createPublicServerErrorResponse(context.requestId);
  }
}
