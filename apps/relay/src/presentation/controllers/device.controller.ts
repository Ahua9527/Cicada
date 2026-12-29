/**
 * Device Controller
 * Handles device status and management
 */

import type { MiddlewareContext, DeviceListResponse, SystemStatusResponse } from '../../types';
import { API_CONSTANTS, SESSION_CONSTANTS } from '../../config/constants';
import { createPublicServerErrorResponse } from '../public-error-response';

export const HEALTH_CACHE_TTL_MS = 30_000;

interface HealthCacheEntry {
  okUntil: number;
  inFlight?: Promise<void>;
}

// Per-isolate positive health cache + single-flight deduplication keyed by the DO binding reference.
// Using WeakMap keeps test environments automatically isolated and prevents memory retention on GC.
const healthCache = new WeakMap<object, HealthCacheEntry>();

type RegistryDeviceSummary = NonNullable<DeviceListResponse['data']>['devices'][number];

type RegistryDeviceList = {
  success?: boolean;
  devices?: RegistryDeviceSummary[];
  total?: number;
  active?: number;
};

type RegistrySingleDevice = {
  success?: boolean;
  found?: boolean;
  device?: RegistryDeviceSummary;
};

type RegistryStatus = {
  success?: boolean;
  totalDevices?: number;
  activeDevices?: number;
  totalSessions?: number;
  activeConnections?: number;
};

/**
 * Device Controller
 */
export class DeviceController {
  /**
   * Get device status
   */
  static async getDeviceStatus(context: MiddlewareContext, deviceId: string): Promise<Response> {
    const { env, logger, requestId } = context;

    try {
      const deviceStatus = await this.getRegistryDevice(env, deviceId, requestId);

      logger.debug('Device status retrieved', {
        requestId,
        context: { deviceId, status: deviceStatus },
        tags: ['device', 'status'],
      });

      return Response.json({
        ok: true,
        data: deviceStatus,
      });
    } catch (error) {
      logger.error('Failed to get device status', {
        requestId,
        error: error as Error,
        context: { deviceId },
        tags: ['device', 'status', 'error'],
      });

      return createPublicServerErrorResponse(requestId, 503);
    }
  }

  /**
   * Get system status
   */
  static async getSystemStatus(context: MiddlewareContext): Promise<Response> {
    const { env, logger, requestId } = context;

    try {
      const registryStatus = await this.getRegistryStatus(env, requestId);
      const systemStatus: SystemStatusResponse = {
        ok: true,
        data: {
          service: 'CicadaRelay',
          version: API_CONSTANTS.VERSION,
          totalDevices: registryStatus.totalDevices ?? 0,
          activeDevices: registryStatus.activeDevices ?? 0,
          durableObjectStats: {
            totalSessions: registryStatus.totalSessions ?? 0,
            activeConnections: registryStatus.activeConnections ?? 0,
          },
        },
      };

      logger.debug('System status retrieved', {
        requestId,
        tags: ['system', 'status'],
      });

      return Response.json(systemStatus);
    } catch (error) {
      logger.error('Failed to get system status', {
        requestId,
        error: error as Error,
        tags: ['system', 'status', 'error'],
      });

      return createPublicServerErrorResponse(requestId, 503);
    }
  }

  /**
   * Get device list
   */
  static async getDeviceList(context: MiddlewareContext): Promise<Response> {
    const { env, logger, requestId } = context;

    try {
      const registryDevices = await this.getRegistryDevices(env, requestId);
      const deviceListResponse: DeviceListResponse = {
        ok: true,
        data: registryDevices,
      };

      logger.debug('Device list retrieved', {
        requestId,
        context: { total: deviceListResponse.data?.total ?? 0 },
        tags: ['device', 'list'],
      });

      return Response.json(deviceListResponse);
    } catch (error) {
      logger.error('Failed to get device list', {
        requestId,
        error: error as Error,
        tags: ['device', 'list', 'error'],
      });

      return createPublicServerErrorResponse(requestId, 503);
    }
  }

  /**
   * Health check
   */
  static async healthCheck(
    context: MiddlewareContext,
    ttlMs: number = HEALTH_CACHE_TTL_MS
  ): Promise<Response> {
    const { logger, requestId } = context;

    try {
      const cacheHit = await this.verifyRegistryHealth(context, ttlMs);
      const health = {
        ok: true,
        status: 'healthy',
        timestamp: Date.now(),
        service: 'CicadaRelay',
        version: API_CONSTANTS.VERSION,
        checks: {
          api: 'ok',
          durableObjects: 'ok',
        },
      };

      logger.debug('Health check completed', {
        requestId,
        context: { cacheHit },
        tags: ['health'],
      });

      return Response.json(health);
    } catch (error) {
      logger.error('Health check failed', {
        requestId,
        error: error as Error,
        tags: ['health', 'error'],
      });

      return createPublicServerErrorResponse(requestId, 503);
    }
  }

  private static shouldBypassHealthCache(context: MiddlewareContext): boolean {
    let url: URL | undefined = context.url;
    if (!url && context.request?.url) {
      try {
        url = new URL(context.request.url);
      } catch {
        url = undefined;
      }
    }

    const deepParam = url?.searchParams.get('deep');
    if (deepParam === '1' || deepParam === 'true') {
      return true;
    }

    const cacheControl =
      context.headers?.['cache-control'] ?? context.request?.headers?.get('cache-control') ?? '';
    if (!cacheControl) {
      return false;
    }

    return cacheControl.split(',').some(directive => directive.trim().toLowerCase() === 'no-cache');
  }

  private static async verifyRegistryHealth(
    context: MiddlewareContext,
    ttlMs: number
  ): Promise<boolean> {
    const { env, requestId } = context;

    // Synchronously verify binding before touching cache; missing bindings are never cached.
    if (!this.hasRegistryBinding(env)) {
      throw new Error('Registry binding unavailable');
    }

    const bindingKey = env.CICADA_SESSIONS as unknown as object;
    let entry = healthCache.get(bindingKey);
    if (!entry) {
      entry = { okUntil: 0 };
      healthCache.set(bindingKey, entry);
    }

    const bypassCache = this.shouldBypassHealthCache(context);
    const effectiveTtlMs = Number.isFinite(ttlMs) && ttlMs > 0 ? ttlMs : 0;
    const now = Date.now();

    if (
      !bypassCache &&
      effectiveTtlMs > 0 &&
      now < entry.okUntil &&
      entry.okUntil - now <= effectiveTtlMs
    ) {
      return true;
    }

    let inFlight = entry.inFlight;
    if (!inFlight) {
      const probe = this.getRegistryStatus(env, requestId)
        .then(() => {
          entry.okUntil = effectiveTtlMs > 0 ? Date.now() + effectiveTtlMs : 0;
        })
        .catch(error => {
          // Never cache failures and immediately invalidate any prior positive cache window.
          entry.okUntil = 0;
          throw error;
        })
        .finally(() => {
          if (entry.inFlight === probe) {
            entry.inFlight = undefined;
          }
        });

      entry.inFlight = probe;
      inFlight = probe;
      context.executionContext?.waitUntil?.(probe.catch(() => undefined));
    }

    await inFlight;
    return false;
  }

  private static hasRegistryBinding(env: MiddlewareContext['env']): boolean {
    return (
      typeof env.CICADA_SESSIONS?.idFromName === 'function' &&
      typeof env.CICADA_SESSIONS?.get === 'function'
    );
  }

  private static getRegistryStub(env: MiddlewareContext['env']) {
    const registryId = env.CICADA_SESSIONS.idFromName(SESSION_CONSTANTS.REGISTRY_DO_NAME);
    return env.CICADA_SESSIONS.get(registryId);
  }

  private static async getRegistryDevice(
    env: MiddlewareContext['env'],
    deviceId: string,
    requestId?: string
  ): Promise<RegistryDeviceSummary> {
    if (!this.hasRegistryBinding(env)) {
      throw new Error('Registry binding unavailable');
    }

    const registry = this.getRegistryStub(env);
    const response = await registry.fetch(
      `http://session/registry/device?device_id=${encodeURIComponent(deviceId)}`,
      {
        method: 'GET',
        headers: requestId ? { 'X-Request-ID': requestId } : undefined,
      }
    );

    if (!response.ok) {
      throw new Error(`Registry device request failed: ${response.status}`);
    }

    const payload = (await response.json()) as RegistrySingleDevice;
    return (
      payload.device ?? {
        deviceId,
        connected: false,
      }
    );
  }

  private static async getRegistryDevices(
    env: MiddlewareContext['env'],
    requestId?: string
  ): Promise<NonNullable<DeviceListResponse['data']>> {
    if (!this.hasRegistryBinding(env)) {
      throw new Error('Registry binding unavailable');
    }

    const registry = this.getRegistryStub(env);
    const response = await registry.fetch('http://session/registry/devices', {
      method: 'GET',
      headers: requestId ? { 'X-Request-ID': requestId } : undefined,
    });

    if (!response.ok) {
      throw new Error(`Registry devices request failed: ${response.status}`);
    }

    const payload = (await response.json()) as RegistryDeviceList;
    return {
      devices: payload.devices ?? [],
      total: payload.total ?? payload.devices?.length ?? 0,
      active: payload.active ?? payload.devices?.filter(device => device.connected).length ?? 0,
    };
  }

  private static async getRegistryStatus(
    env: MiddlewareContext['env'],
    requestId?: string
  ): Promise<RegistryStatus> {
    if (!this.hasRegistryBinding(env)) {
      throw new Error('Registry binding unavailable');
    }

    const registry = this.getRegistryStub(env);
    const response = await registry.fetch('http://session/registry/status', {
      method: 'GET',
      headers: requestId ? { 'X-Request-ID': requestId } : undefined,
    });

    if (!response.ok) {
      throw new Error(`Registry status request failed: ${response.status}`);
    }

    return (await response.json()) as RegistryStatus;
  }
}
