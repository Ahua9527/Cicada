import { DeviceId, Session, SessionState } from '../../../src/domain/session/session.entity';
import { SessionRepositoryImpl } from '../../../src/infrastructure/persistence/repositories/session.repository.impl';

const DEVICE_A = 'MAC_11111111111111111111111111111111';
const DEVICE_B = 'MAC_22222222222222222222222222222222';

function createMapStorage(initial: Record<string, unknown> = {}) {
  const store = new Map<string, unknown>(Object.entries(initial));
  const storage = {
    get: jest.fn(async (key: string) => store.get(key)),
    put: jest.fn(async (keyOrEntries: string | Record<string, unknown>, value?: unknown) => {
      if (typeof keyOrEntries === 'string') {
        store.set(keyOrEntries, value);
      } else {
        for (const [k, v] of Object.entries(keyOrEntries)) {
          store.set(k, v);
        }
      }
    }),
    delete: jest.fn(async (key: string) => store.delete(key)),
    list: jest.fn(async (options?: { prefix?: string }) => {
      const prefix = options?.prefix ?? '';
      const result = new Map<string, unknown>();
      for (const [k, v] of store.entries()) {
        if (!prefix || k.startsWith(prefix)) {
          result.set(k, v);
        }
      }
      return result;
    }),
  };
  return { store, storage: storage as unknown as DurableObjectStorage, spies: storage };
}

describe('SessionRepositoryImpl', () => {
  it('maintains active_session_by_device index on save() and resolves findActiveByDeviceId() in O(1) without list()', async () => {
    const { store, storage, spies } = createMapStorage();
    const repo = new SessionRepositoryImpl(storage);

    const sessionA = Session.create({
      sessionId: 'sess-a1',
      deviceId: DEVICE_A,
      state: SessionState.ACTIVE,
    });
    const sessionB = Session.create({
      sessionId: 'sess-b1',
      deviceId: DEVICE_B,
      state: SessionState.INACTIVE,
    });

    expect((await repo.save(sessionA)).success).toBe(true);
    expect((await repo.save(sessionB)).success).toBe(true);
    expect(store.get(`active_session_by_device:${DEVICE_A}`)).toBe('sess-a1');
    expect(store.get(`active_session_by_device:${DEVICE_B}`)).toBeUndefined();

    spies.list.mockClear();
    const foundByString = await repo.findActiveByDeviceId(DEVICE_A);
    expect(foundByString.success).toBe(true);
    if (foundByString.success) {
      expect(foundByString.data?.id).toBe('sess-a1');
    }
    expect(spies.list).not.toHaveBeenCalled();

    // Also accepts DeviceId value objects directly.
    const foundByVo = await repo.findActiveByDeviceId(DeviceId.create(DEVICE_A)!);
    expect(foundByVo.success).toBe(true);
    if (foundByVo.success) {
      expect(foundByVo.data?.id).toBe('sess-a1');
    }
    expect(spies.list).not.toHaveBeenCalled();
  });

  it('cleans up active index when saving an inactive session or deleting it, without clobbering a newer session', async () => {
    const { store, storage } = createMapStorage();
    const repo = new SessionRepositoryImpl(storage);

    const s1 = Session.create({ sessionId: 'sess-1', deviceId: DEVICE_A, state: SessionState.ACTIVE });
    const s2 = Session.create({ sessionId: 'sess-2', deviceId: DEVICE_A, state: SessionState.ACTIVE });

    await repo.save(s1);
    expect(store.get(`active_session_by_device:${DEVICE_A}`)).toBe('sess-1');

    // Newer active session takes over the index.
    await repo.save(s2);
    expect(store.get(`active_session_by_device:${DEVICE_A}`)).toBe('sess-2');

    // Marking older session inactive or deleting it must NOT remove sess-2's index.
    s1.markInactive();
    await repo.save(s1);
    expect(store.get(`active_session_by_device:${DEVICE_A}`)).toBe('sess-2');
    await repo.delete('sess-1');
    expect(store.get(`active_session_by_device:${DEVICE_A}`)).toBe('sess-2');

    // Marking current session inactive cleans up the index.
    s2.markInactive();
    await repo.save(s2);
    expect(store.has(`active_session_by_device:${DEVICE_A}`)).toBe(false);

    // Deleting an indexed active session also cleans up the index.
    const s3 = Session.create({ sessionId: 'sess-3', deviceId: DEVICE_A, state: SessionState.ACTIVE });
    await repo.save(s3);
    expect(store.get(`active_session_by_device:${DEVICE_A}`)).toBe('sess-3');
    await repo.delete('sess-3');
    expect(store.has(`active_session_by_device:${DEVICE_A}`)).toBe(false);
  });

  it('gracefully falls back to storage.list() for legacy unindexed sessions and backfills the index', async () => {
    const { store, storage, spies } = createMapStorage({
      'session:legacy-1': {
        sessionId: 'legacy-1',
        deviceId: DEVICE_A,
        isActive: true,
        createdAt: 1000,
        lastActivity: 1000,
        connectedAt: 1000,
      },
    });
    const repo = new SessionRepositoryImpl(storage);

    const first = await repo.findActiveByDeviceId(DEVICE_A);
    expect(first.success).toBe(true);
    if (first.success) {
      expect(first.data?.id).toBe('legacy-1');
    }
    expect(spies.list).toHaveBeenCalledTimes(1);
    expect(store.get(`active_session_by_device:${DEVICE_A}`)).toBe('legacy-1');

    // Subsequent lookup hits the backfilled O(1) index without scanning.
    spies.list.mockClear();
    const second = await repo.findActiveByDeviceId(DEVICE_A);
    expect(second.success).toBe(true);
    if (second.success) {
      expect(second.data?.id).toBe('legacy-1');
    }
    expect(spies.list).not.toHaveBeenCalled();
  });

  it('self-heals stale or mismatched index entries by deleting and falling back to scan', async () => {
    const { store, storage } = createMapStorage({
      [`active_session_by_device:${DEVICE_A}`]: 'deleted-sess',
      'session:live-fallback': {
        sessionId: 'live-fallback',
        deviceId: DEVICE_A,
        isActive: true,
        createdAt: 2000,
        lastActivity: 2000,
        connectedAt: 2000,
      },
    });
    const repo = new SessionRepositoryImpl(storage);

    const result = await repo.findActiveByDeviceId(DEVICE_A);
    expect(result.success).toBe(true);
    if (result.success) {
      expect(result.data?.id).toBe('live-fallback');
    }
    expect(store.get(`active_session_by_device:${DEVICE_A}`)).toBe('live-fallback');

    // Stale index pointing to an inactive session with no other active sessions cleans up and returns null.
    store.set('session:live-fallback', {
      sessionId: 'live-fallback',
      deviceId: DEVICE_A,
      isActive: false,
      createdAt: 2000,
      lastActivity: 2000,
      connectedAt: 2000,
    });
    const emptyResult = await repo.findActiveByDeviceId(DEVICE_A);
    expect(emptyResult.success).toBe(true);
    if (emptyResult.success) {
      expect(emptyResult.data).toBeNull();
    }
    expect(store.has(`active_session_by_device:${DEVICE_A}`)).toBe(false);
  });

  it('listActive() ignores secondary index keys and returns only active sessions', async () => {
    const { storage } = createMapStorage();
    const repo = new SessionRepositoryImpl(storage);

    await repo.save(Session.create({ sessionId: 's-active', deviceId: DEVICE_A, state: SessionState.ACTIVE }));
    await repo.save(Session.create({ sessionId: 's-inactive', deviceId: DEVICE_B, state: SessionState.INACTIVE }));

    const listed = await repo.listActive();
    expect(listed.success).toBe(true);
    if (listed.success) {
      expect(listed.data.map(s => s.id)).toEqual(['s-active']);
    }
  });
});
