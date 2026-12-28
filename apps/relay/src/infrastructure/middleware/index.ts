/**
 * 中间件系统导出
 */

export * from './types';
export * from './pipeline';
export * from './logging.middleware';
export * from './cors.middleware';
export * from './security.middleware';
export * from './rate-limit.middleware';

import { MiddlewarePipeline } from './pipeline';
import { requestIdMiddleware, loggingMiddleware } from './logging.middleware';
import { corsMiddleware, type CorsOptions } from './cors.middleware';
import { securityHeadersMiddleware, requestSizeLimitMiddleware } from './security.middleware';
import { rateLimitMiddleware, type RateLimitOptions } from './rate-limit.middleware';

/**
 * 创建默认中间件管道的选项
 */
export interface DefaultPipelineOptions {
  enableCORS?: boolean;
  enableRateLimit?: boolean;
  corsOptions?: CorsOptions;
  rateLimitOptions?: RateLimitOptions;
  maxRequestSize?: number;
}

/**
 * 创建默认中间件管道
 */
export function createDefaultPipeline(options: DefaultPipelineOptions = {}): MiddlewarePipeline {
  const {
    enableCORS = false,
    enableRateLimit = true,
    corsOptions,
    rateLimitOptions = {
      windowMs: 60 * 1000, // 1分钟
      maxRequests: 100,
    },
    maxRequestSize = 10 * 1024, // 10KB
  } = options;

  const pipeline = new MiddlewarePipeline();

  // 基础中间件
  pipeline.use(requestIdMiddleware());
  pipeline.use(loggingMiddleware());
  pipeline.use(securityHeadersMiddleware());

  // CORS 置于限流与请求体限制之前，确保 429/413 响应同样携带 CORS 头。
  if (enableCORS) {
    pipeline.use(corsMiddleware(corsOptions));
  }

  // 限流置于请求体大小限制之前，避免超限包绕过限流或已限流 IP 触发 10KB 流缓冲。
  if (enableRateLimit) {
    pipeline.use(rateLimitMiddleware(rateLimitOptions));
  }

  pipeline.use(requestSizeLimitMiddleware({ maxSize: maxRequestSize }));

  return pipeline;
}
