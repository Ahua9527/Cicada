/**
 * 限流中间件
 */

import type { Middleware, MiddlewareContext } from './types';
import {
  applyPendingHeadersToResponse,
  extractResponse,
  isControlResult,
  isWebSocketUpgradeResponse,
  readContextHeader,
  replaceMiddlewareResponse,
} from './types';

export interface RateLimitOptions {
  windowMs: number;
  maxRequests: number;
  maxEntries?: number;
  keyGenerator?: (context: MiddlewareContext) => string;
}

interface RateLimitEntry {
  count: number;
  resetTime: number;
}

const CLEANUP_INTERVAL_MS = 60_000;
const HIGH_CARDINALITY_CLEANUP_INTERVAL_MS = 5_000;
const CLEANUP_SIZE_THRESHOLD = 1_000;
const CLEANUP_BATCH_SIZE = 100;
const DEFAULT_MAX_ENTRIES = 10_000;

/**
 * 限流中间件
 */
export function rateLimitMiddleware(options: RateLimitOptions): Middleware {
  const { windowMs, maxRequests, keyGenerator } = options;
  const maxEntries = Math.max(1, options.maxEntries ?? DEFAULT_MAX_ENTRIES);
  const maxRequestsStr = maxRequests.toString();
  const highCardinalityCooldownMs = Math.max(
    1,
    Math.min(windowMs, HIGH_CARDINALITY_CLEANUP_INTERVAL_MS)
  );
  const requests = new Map<string, RateLimitEntry>();
  let lastCleanupAt = Date.now();
  let lastHighCardinalitySweepAt = Number.NEGATIVE_INFINITY;
  let cleanupCursor: IterableIterator<[string, RateLimitEntry]> | undefined;
  let evictionCursor: IterableIterator<string> | undefined;

  const evictOldestEntry = (): void => {
    evictionCursor ??= requests.keys();
    let nextKey = evictionCursor.next();
    if (nextKey.done) {
      evictionCursor = requests.keys();
      nextKey = evictionCursor.next();
    }
    if (!nextKey.done) {
      requests.delete(nextKey.value);
    }
  };

  const cleanupExpiredEntries = (now: number): void => {
    cleanupCursor ??= requests.entries();

    for (let scanned = 0; scanned < CLEANUP_BATCH_SIZE; scanned++) {
      const nextEntry = cleanupCursor.next();
      if (nextEntry.done) {
        cleanupCursor = undefined;
        lastCleanupAt = now;
        lastHighCardinalitySweepAt =
          requests.size > CLEANUP_SIZE_THRESHOLD ? now : Number.NEGATIVE_INFINITY;
        if (requests.size === 0) {
          evictionCursor = undefined;
        }
        return;
      }

      const [entryKey, entry] = nextEntry.value;
      if (now > entry.resetTime) {
        requests.delete(entryKey);
      }
    }
  };

  return async (context, next) => {
    const key = keyGenerator ? keyGenerator(context) : getClientIdentifier(context);
    const now = Date.now();

    // 单次 lookup：当前 key 惰性过期，避免旧窗口错误限流（now === resetTime 时视为已过期，防止 Retry-After: 0）。
    let entry = requests.get(key);
    if (entry && now >= entry.resetTime) {
      requests.delete(key);
      entry = undefined;
    }

    // 全局清理按批次推进，且高基数表在完成一轮扫描后按时间间隔节流，避免每请求无效遍历 100 条活跃记录。
    if (
      cleanupCursor !== undefined ||
      now - lastCleanupAt >= CLEANUP_INTERVAL_MS ||
      (requests.size > CLEANUP_SIZE_THRESHOLD &&
        now - lastHighCardinalitySweepAt >= highCardinalityCooldownMs)
    ) {
      cleanupExpiredEntries(now);
    }

    // 检查或更新当前请求计数
    if (entry) {
      if (entry.count >= maxRequests) {
        const resetIn = Math.max(1, Math.ceil((entry.resetTime - now) / 1000));
        return {
          continue: false,
          response: Response.json(
            {
              ok: false,
              code: 'rate_limit_exceeded',
              error: 'Rate limit exceeded',
              details: {
                limit: maxRequests,
                windowMs,
                resetIn,
              },
            },
            {
              status: 429,
              headers: {
                'X-RateLimit-Limit': maxRequestsStr,
                'X-RateLimit-Remaining': '0',
                'X-RateLimit-Reset': entry.resetTime.toString(),
                'Retry-After': resetIn.toString(),
              },
            }
          ),
        };
      }
      entry.count++;
    } else {
      // 有界容量保护：防止伪造 x-forwarded-for 泛洪打爆 128 MB Cloudflare Worker 隔离区内存。
      // 固定 windowMs 下 Map 插入顺序即最早 resetTime 顺序，复用持久化游标 O(1) 淘汰队首（避免 JSC 每次 keys().next() 扫描墓碑）。
      if (requests.size >= maxEntries) {
        evictOldestEntry();
      }
      entry = {
        count: 1,
        resetTime: now + windowMs,
      };
      requests.set(key, entry);
    }

    // 添加限流信息到响应头
    const result = await next();

    const response = extractResponse(result);
    if (!response) {
      return result;
    }
    // WebSocket 升级响应：头部不可变且重建会丢失 socket，原样透传。
    if (isWebSocketUpgradeResponse(response)) {
      return result;
    }

    const remainingStr = Math.max(0, maxRequests - entry.count).toString();
    const resetStr = entry.resetTime.toString();

    if (context.pendingResponseHeaders) {
      context.pendingResponseHeaders.push(
        { name: 'X-RateLimit-Limit', value: maxRequestsStr },
        { name: 'X-RateLimit-Remaining', value: remainingStr },
        { name: 'X-RateLimit-Reset', value: resetStr }
      );
      return result;
    }

    // 独立调用时：头部可能不可变（DO/fetch 返回的响应、Response.json 工厂产物——原地
    // headers.set 会抛 "Can't modify immutable headers"），拷贝后重建响应。
    const decorated = applyPendingHeadersToResponse(response, [
      { name: 'X-RateLimit-Limit', value: maxRequestsStr },
      { name: 'X-RateLimit-Remaining', value: remainingStr },
      { name: 'X-RateLimit-Reset', value: resetStr },
    ]);

    if (result instanceof Response) {
      return decorated;
    }
    if (isControlResult(result)) {
      return replaceMiddlewareResponse(result, decorated);
    }
    return result;
  };
}

/**
 * 获取客户端标识符
 *
 * 限流键只使用可信来源：Cloudflare 边缘注入的 cf-connecting-ip（客户端
 * 无法伪造）；x-forwarded-for 仅在 cf-connecting-ip 缺失时作为兜底（不可信
 * 但仍优于 'unknown'，可避免同源 IP 共用 unknown 桶）。若都缺失才退化到
 * 'unknown'。不使用 x-device-id 等客户端自报身份——其在 DO 内完成签名校验
 * 前不可信，否则攻击者可轮换标识获取新限流桶或消耗受害设备配额。
 */
function getClientIdentifier(context: MiddlewareContext): string {
  // 优先使用 Cloudflare 边缘注入的 cf-connecting-ip
  const cfIp =
    readContextHeader(context, 'cf-connecting-ip') ??
    (context.request.cf as { clientIp?: string } | undefined)?.clientIp;
  if (cfIp) {
    return `ip:${cfIp}`;
  }

  // 兜底：x-forwarded-for（不可信，但优于 unknown）
  const forwarded = readContextHeader(context, 'x-forwarded-for');
  if (forwarded) {
    return `ip:${forwarded}`;
  }

  return 'ip:unknown';
}
