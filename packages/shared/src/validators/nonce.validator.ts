/**
 * Nonce 防重放验证器
 *
 * H10: 改为按时间淘汰——usedNonces 存储为 Map<nonce, expiry>，
 * cleanup 时删除超过窗口的旧 nonce，并按插入顺序裁剪到 maxEntries，
 * 而非全量 clear()。
 *
 * 过期时刻锚定到所声明时间戳的最晚可接受时间（timestamp + maxAge），
 * 而非首次使用时刻：时间戳采用 ±maxAge 对称窗口，未来时间戳在该窗口
 * 内一直合法，若按 now + maxAge 过期会留下最长一个 maxAge 的重放窗口。
 * 条目保留到该边界之后才淘汰（> 而非 >=）：边界处时间戳仍合法，nonce
 * 须仍标记已用，否则捕获的请求能在 timestamp + maxAge 精确重放。
 */
const DEFAULT_MAX_ENTRIES = 10_000;
const PERIODIC_CLEANUP_BATCH_SIZE = 64;
const MAX_CLEANUP_INTERVAL_MS = 60_000;

export class NonceValidator {
  private readonly usedNonces = new Map<string, number>();
  private readonly maxEntries: number;
  private readonly cleanupIntervalMs: number;
  private lastCleanupAt: number;
  private cleanupCursor: IterableIterator<[string, number]> | undefined = undefined;
  private evictionCursor: IterableIterator<string> | undefined = undefined;

  constructor(
    private readonly maxAge: number = 300_000,
    maxEntries: number = DEFAULT_MAX_ENTRIES
  ) {
    this.maxEntries = Math.max(1, maxEntries);
    this.cleanupIntervalMs = Math.max(1, Math.min(this.maxAge, MAX_CLEANUP_INTERVAL_MS));
    this.lastCleanupAt = Date.now();
  }

  validate(nonce: string, timestamp: number): boolean {
    const now = Date.now();
    if (Math.abs(now - timestamp) > this.maxAge) {
      return false;
    }

    if (this.isNonceUsedAt(nonce, now)) {
      return false;
    }

    this.maybeRunBoundedCleanup(now);
    if (this.usedNonces.size >= this.maxEntries) {
      this.evictOldest();
    }
    this.usedNonces.set(nonce, timestamp + this.maxAge);
    return true;
  }

  isNonceUsed(nonce: string): boolean {
    return this.isNonceUsedAt(nonce, Date.now());
  }

  markNonceUsed(nonce: string): void {
    const now = Date.now();
    this.maybeRunBoundedCleanup(now);
    if (this.usedNonces.size >= this.maxEntries && !this.usedNonces.has(nonce)) {
      this.evictOldest();
    }
    this.usedNonces.set(nonce, now + this.maxAge);
  }

  cleanup(maxEntries: number = 1000): void {
    const now = Date.now();
    this.cleanupCursor = undefined;
    this.evictionCursor = undefined;
    this.lastCleanupAt = now;
    // 1. 淘汰窗口之外的旧 nonce（> 而非 >=：边界处时间戳仍合法，须保留到边界之后）
    for (const [nonce, expiry] of this.usedNonces) {
      if (now > expiry) {
        this.usedNonces.delete(nonce);
      }
    }
    // 2. 若仍超容量，按插入顺序裁剪最早的条目
    if (this.usedNonces.size > maxEntries) {
      const excess = this.usedNonces.size - maxEntries;
      let removed = 0;
      for (const nonce of this.usedNonces.keys()) {
        if (removed >= excess) {
          break;
        }
        this.usedNonces.delete(nonce);
        removed++;
      }
    }
  }

  clear(): void {
    this.usedNonces.clear();
    this.cleanupCursor = undefined;
    this.evictionCursor = undefined;
  }

  private isNonceUsedAt(nonce: string, now: number): boolean {
    const expiry = this.usedNonces.get(nonce);
    if (expiry === undefined) {
      return false;
    }
    if (now > expiry) {
      this.usedNonces.delete(nonce);
      return false;
    }
    return true;
  }

  private maybeRunBoundedCleanup(now: number): void {
    if (
      this.usedNonces.size === 0 ||
      (this.cleanupCursor === undefined && now - this.lastCleanupAt < this.cleanupIntervalMs)
    ) {
      return;
    }

    this.cleanupCursor ??= this.usedNonces.entries();
    for (let scanned = 0; scanned < PERIODIC_CLEANUP_BATCH_SIZE; scanned++) {
      const nextEntry = this.cleanupCursor.next();
      if (nextEntry.done) {
        this.cleanupCursor = undefined;
        this.lastCleanupAt = now;
        if (this.usedNonces.size === 0) {
          this.evictionCursor = undefined;
        }
        return;
      }
      const [entryNonce, expiry] = nextEntry.value;
      if (now > expiry) {
        this.usedNonces.delete(entryNonce);
      }
    }
  }

  private evictOldest(): void {
    this.evictionCursor ??= this.usedNonces.keys();
    let nextKey = this.evictionCursor.next();
    if (nextKey.done) {
      this.evictionCursor = this.usedNonces.keys();
      nextKey = this.evictionCursor.next();
    }
    if (!nextKey.done) {
      this.usedNonces.delete(nextKey.value);
    }
  }
}