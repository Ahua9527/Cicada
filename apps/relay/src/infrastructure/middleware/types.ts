/**
 * 中间件系统类型定义
 */

import type { Env } from '@/types';
import type { CommandRequest } from '@cicada/shared';
import type { Logger } from '../logger';

const UTF8_DECODER = new TextDecoder();

/**
 * 延迟合并到最终响应的头部变更项
 */
export interface PendingResponseHeader {
  name: string;
  value: string;
  /** 为 true 时仅在响应尚未携带该头时写入（如安全头、X-Request-ID）。 */
  ifAbsent?: boolean;
}

/**
 * 中间件上下文
 */
export interface MiddlewareContext {
  request: Request;
  env: Env;
  requestId: string;
  logger: Logger;
  timestamp: number;
  url: URL;
  method: string;
  headers: Record<string, string>;
  executionContext?: ExecutionContext;
  validatedRequest?: CommandRequest;
  /** requestSizeLimitMiddleware 单次流式读取后缓存的请求体字节，避免 Blob + new Request 二次缓冲。 */
  rawBodyBytes?: Uint8Array;
  /** 惰性解码后的 UTF-8 请求体文本。 */
  rawBodyText?: string;
  /**
   * MiddlewarePipeline 注入的响应头变更队列：各中间件仅记录需附加的头，
   * 由管道退出时一次性合并，避免每层重复 clone Headers/Response。
   */
  pendingResponseHeaders?: PendingResponseHeader[];
}

/**
 * 读取请求头（优先读取显式传入的 context.headers 覆盖值，否则直读原生 request.headers，避免热路径 eager 拷贝整张头表）。
 */
export function readContextHeader(
  context: MiddlewareContext,
  lowerName: string
): string | undefined {
  return context.headers[lowerName] ?? context.request.headers.get(lowerName) ?? undefined;
}

export function decodeUtf8Body(bytes: Uint8Array): string {
  return UTF8_DECODER.decode(bytes);
}

/**
 * 解析当前请求的 JSON body：优先复用 requestSizeLimitMiddleware 缓存的字节/文本，
 * 未经大小限制中间件（例如单测直调路由函数）时无缝回退到 `context.request.json()`。
 */
export async function parseContextJsonBody(context: MiddlewareContext): Promise<unknown> {
  if (context.rawBodyText !== undefined) {
    return JSON.parse(context.rawBodyText);
  }
  if (context.rawBodyBytes !== undefined) {
    const text = UTF8_DECODER.decode(context.rawBodyBytes);
    context.rawBodyText = text;
    return JSON.parse(text);
  }
  return context.request.json();
}

/**
 * 将待写入响应头一次性合并到响应（最多 1 次 Headers/Response 拷贝；WebSocket 升级响应或无变更时零拷贝透传）。
 */
export function applyPendingHeadersToResponse(
  response: Response,
  pending: readonly PendingResponseHeader[]
): Response {
  if (pending.length === 0 || isWebSocketUpgradeResponse(response)) {
    return response;
  }

  const headers = new Headers(response.headers);
  let mutated = false;
  for (let i = 0; i < pending.length; i++) {
    const item = pending[i];
    if (item.ifAbsent) {
      if (!headers.has(item.name)) {
        headers.set(item.name, item.value);
        mutated = true;
      }
    } else {
      headers.set(item.name, item.value);
      mutated = true;
    }
  }

  if (!mutated) {
    return response;
  }

  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
}

/**
 * 在保持 MiddlewareResult 形态的前提下替换响应对象。
 */
export function replaceMiddlewareResponse(
  result: MiddlewareResult,
  response: Response
): MiddlewareResult {
  return isControlResult(result) ? { ...result, response } : response;
}

/**
 * 中间件控制结果
 */
export interface MiddlewareControlResult {
  continue: boolean;
  response?: Response;
}

/**
 * 中间件返回结果类型
 */
export type MiddlewareResult = MiddlewareControlResult | Response | void;

/**
 * 中间件函数类型
 */
export type Middleware = (
  context: MiddlewareContext,
  next: () => Promise<MiddlewareResult>
) => Promise<MiddlewareResult>;

/**
 * 检查是否为控制结果
 */
export function isControlResult(value: MiddlewareResult): value is MiddlewareControlResult {
  return typeof value === 'object' && value !== null && 'continue' in value;
}

/**
 * 从结果中提取响应
 */
export function extractResponse(value: MiddlewareResult): Response | undefined {
  if (value instanceof Response) {
    return value;
  }

  if (isControlResult(value) && !value.continue) {
    return value.response;
  }

  return undefined;
}

/**
 * 判定 WebSocket 升级响应。生产环境 DO 经 stub.fetch() 返回的升级响应，
 * status 读取不一定为 101（真机 tail 确认 101 守卫被击穿后 headers.set 抛
 * "Can't modify immutable headers"）；附着 webSocket 才是升级响应的确定性特征。
 * 该响应头部不可变且不可重建（重建会丢失 socket），中间件必须原样透传。
 */
export function isWebSocketUpgradeResponse(response: Response): boolean {
  return (
    response.status === 101 ||
    (response as unknown as { webSocket?: unknown }).webSocket != null
  );
}
