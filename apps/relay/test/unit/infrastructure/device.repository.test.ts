import {
  Device,
  DeviceCapability,
  DeviceConnectionStatus,
} from '../../../src/domain/device/device.entity';
import { DeviceRepositoryImpl } from '../../../src/infrastructure/persistence/repositories/device.repository.impl';

function createStorage(value: unknown, entries: Map<string, unknown> = new Map()): DurableObjectStorage {
  return {
    get: jest.fn().mockResolvedValue(value),
    put: jest.fn().mockResolvedValue(undefined),
    delete: jest.fn().mockResolvedValue(true),
    list: jest.fn().mockResolvedValue(entries),
  } as unknown as DurableObjectStorage;
}

const persistedDevice = {
  deviceId: 'device-1',
  platform: 'macOS',
  version: '1.0.0',
  capabilities: [DeviceCapability.SYSTEM_INFO],
  metadata: {},
  connectionStatus: DeviceConnectionStatus.DISCONNECTED,
};

describe('DeviceRepositoryImpl', () => {
  it('restores known persisted capabilities', async () => {
    const repository = new DeviceRepositoryImpl(createStorage(persistedDevice));

    const result = await repository.findById('device-1');

    expect(result.success).toBe(true);
    if (result.success) {
      expect(result.data?.capabilities).toEqual([DeviceCapability.SYSTEM_INFO]);
    }
  });

  it('rejects unknown persisted capabilities at the storage boundary', async () => {
    const repository = new DeviceRepositoryImpl(
      createStorage({ ...persistedDevice, capabilities: ['unknown_capability'] })
    );

    const result = await repository.findById('device-1');

    expect(result.success).toBe(false);
    if (!result.success) {
      expect(result.error.context?.cause).toContain('invalid capabilities');
    }
  });

  it('filters disconnected devices before entity hydration in listConnected()', async () => {
    const createSpy = jest.spyOn(Device, 'create');
    const entries = new Map<string, unknown>([
      ['device:device-off-1', { ...persistedDevice, deviceId: 'device-off-1' }],
      [
        'device:device-on',
        {
          ...persistedDevice,
          deviceId: 'device-on',
          connectionStatus: DeviceConnectionStatus.CONNECTED,
        },
      ],
      ['device:device-off-2', { ...persistedDevice, deviceId: 'device-off-2' }],
    ]);
    const repository = new DeviceRepositoryImpl(createStorage(null, entries));

    const result = await repository.listConnected();

    expect(result.success).toBe(true);
    if (result.success) {
      expect(result.data).toHaveLength(1);
      expect(result.data[0]?.id).toBe('device-on');
      expect(result.data[0]?.isConnected).toBe(true);
    }
    expect(createSpy).toHaveBeenCalledTimes(1);
  });
});
