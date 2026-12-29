/**
 * Worker Logger
 * Main logger implementation for Cloudflare Workers environment
 */

import type { LogLevel } from '../../types';
import { JsonFormatter, TextFormatter, ColorConsoleFormatter } from './formatters';
import type { LogFormatter } from './formatters';
import { SensitiveDataFilter } from './filters';
import {
  LOG_LEVEL,
  normalizeLogLevel,
  type LogEntry,
  type LoggerOptions,
  type NormalizedLevel,
} from './types';
import { redactSensitiveText, sanitizeError } from '../../utils/sensitive-error';

const LEVEL_PRIORITY: Readonly<Record<NormalizedLevel, number>> = {
  debug: 0,
  info: 1,
  warn: 2,
  error: 3,
};

/**
 * Logger class
 * Provides structured logging with filtering and formatting
 */
export class Logger {
  private formatter: LogFormatter;
  private minLevel: NormalizedLevel;
  private minLevelPriority: number;
  private enableConsole: boolean;
  private enableDebug: boolean;
  private enableStructured: boolean;
  private logBuffer: Array<LogEntry | undefined> = [];
  private logHead = 0;
  private logCount = 0;
  private maxLogs: number;

  constructor(options: LoggerOptions = {}) {
    this.enableStructured = options.enableStructured !== false;
    this.formatter =
      options.formatter ??
      (this.enableStructured ? new JsonFormatter() : new TextFormatter());
    this.minLevel = normalizeLogLevel(options.minLevel ?? LOG_LEVEL.INFO);
    this.minLevelPriority = LEVEL_PRIORITY[this.minLevel];
    this.enableConsole = options.enableConsole !== false;
    this.enableDebug = options.enableDebug !== false;
    this.maxLogs = Math.max(0, options.maxLogs ?? 10000);
  }

  /**
   * Check if log level should be recorded
   */
  public shouldLog(level: LogLevel): boolean {
    return LEVEL_PRIORITY[normalizeLogLevel(level)] >= this.minLevelPriority;
  }

  /**
   * Record log entry
   */
  private log(entry: LogEntry, normalizedLevel?: NormalizedLevel): void {
    const resolvedLevel = normalizedLevel ?? normalizeLogLevel(entry.level);
    if (LEVEL_PRIORITY[resolvedLevel] < this.minLevelPriority) {
      return;
    }

    entry.message = redactSensitiveText(entry.message);
    if (entry.error) {
      entry.error = sanitizeError(entry.error);
    }

    // Filter sensitive information
    if (entry.context) {
      entry.context = SensitiveDataFilter.filter(entry.context);
    }

    // Add to O(1) fixed-capacity ring buffer (skip when maxLogs <= 0)
    if (this.maxLogs > 0) {
      if (this.logCount < this.maxLogs) {
        this.logBuffer.push(entry);
        this.logCount++;
      } else {
        this.logBuffer[this.logHead] = entry;
        this.logHead = (this.logHead + 1) % this.maxLogs;
      }
    }

    // Output to console
    if (this.enableConsole) {
      let formatted: string;

      // 启用结构化日志时始终输出 JSON（避免 DEBUG_MODE=true 注入 ANSI 颜色破坏 Cloudflare Logpush/Observability 解析）。
      if (this.enableDebug && !this.enableStructured) {
        formatted = ColorConsoleFormatter.format(entry);
      } else {
        formatted = this.formatter.format(entry);
      }

      switch (resolvedLevel) {
        case 'debug':
          console.debug(formatted);
          break;
        case 'warn':
          console.warn(formatted);
          break;
        case 'error':
          console.error(formatted);
          break;
        case 'info':
        default:
          console.info(formatted);
          break;
      }
    }
  }

  /**
   * Create log entry
   */
  private createLogEntry(
    level: LogLevel,
    message: string,
    options?: {
      context?: Record<string, unknown>;
      requestId?: string;
      deviceId?: string;
      error?: Error;
      tags?: string[];
    }
  ): LogEntry {
    const entry: LogEntry = {
      level,
      timestamp: Date.now(),
      message,
    };
    if (options) {
      if (options.context !== undefined) {
        entry.context = options.context;
      }
      if (options.requestId !== undefined) {
        entry.requestId = options.requestId;
      }
      if (options.deviceId !== undefined) {
        entry.deviceId = options.deviceId;
      }
      if (options.error !== undefined) {
        entry.error = options.error;
      }
      if (options.tags !== undefined) {
        entry.tags = options.tags;
      }
    }
    return entry;
  }

  /**
   * Log DEBUG level
   */
  debug(
    message: string,
    options?: {
      context?: Record<string, unknown>;
      requestId?: string;
      deviceId?: string;
      tags?: string[];
    }
  ): void {
    if (this.minLevelPriority > 0) {
      return;
    }
    const entry = this.createLogEntry(LOG_LEVEL.DEBUG, message, options);
    this.log(entry, 'debug');
  }

  /**
   * Log INFO level
   */
  info(
    message: string,
    options?: {
      context?: Record<string, unknown>;
      requestId?: string;
      deviceId?: string;
      tags?: string[];
    }
  ): void {
    if (this.minLevelPriority > 1) {
      return;
    }
    const entry = this.createLogEntry(LOG_LEVEL.INFO, message, options);
    this.log(entry, 'info');
  }

  /**
   * Log WARN level
   */
  warn(
    message: string,
    options?: {
      context?: Record<string, unknown>;
      requestId?: string;
      deviceId?: string;
      error?: Error;
      tags?: string[];
    }
  ): void {
    if (this.minLevelPriority > 2) {
      return;
    }
    const entry = this.createLogEntry(LOG_LEVEL.WARN, message, options);
    this.log(entry, 'warn');
  }

  /**
   * Log ERROR level
   */
  error(
    message: string,
    options?: {
      context?: Record<string, unknown>;
      requestId?: string;
      deviceId?: string;
      error?: Error;
      tags?: string[];
    }
  ): void {
    const entry = this.createLogEntry(LOG_LEVEL.ERROR, message, options);
    this.log(entry, 'error');
  }

  /**
   * Log SUCCESS level
   */
  success(
    message: string,
    options?: {
      context?: Record<string, unknown>;
      requestId?: string;
      deviceId?: string;
      tags?: string[];
    }
  ): void {
    if (this.minLevelPriority > 1) {
      return;
    }
    const entry = this.createLogEntry('success' as LogLevel, message, options);
    this.log(entry, 'info');
  }

  /**
   * Log request start
   */
  logRequest(requestId: string, method: string, url: string, deviceId?: string): void {
    if (this.minLevelPriority > 1) {
      return;
    }
    this.info(`Request started: ${method} ${url}`, {
      requestId,
      deviceId,
      context: { method, url },
      tags: ['request', 'start'],
    });
  }

  /**
   * Log request success
   */
  logRequestSuccess(
    requestId: string,
    statusCode: number,
    duration: number,
    deviceId?: string
  ): void {
    if (this.minLevelPriority > 1) {
      return;
    }
    this.info(`Request completed: ${statusCode}`, {
      requestId,
      deviceId,
      context: { statusCode, duration },
      tags: ['request', 'success'],
    });
  }

  /**
   * Log request error
   */
  logRequestError(
    requestId: string,
    error: Error | string,
    statusCode?: number,
    deviceId?: string
  ): void {
    const errorMessage = error instanceof Error ? error.message : error;
    const errorObj = error instanceof Error ? error : new Error(errorMessage);

    this.error(`Request failed: ${errorMessage}`, {
      requestId,
      deviceId,
      error: errorObj,
      context: { statusCode },
      tags: ['request', 'error'],
    });
  }

  /**
   * Log WebSocket event
   */
  logWebSocketEvent(event: string, deviceId: string, context?: Record<string, unknown>): void {
    if (this.minLevelPriority > 1) {
      return;
    }
    this.info(`WebSocket ${event}`, {
      deviceId,
      context,
      tags: ['websocket', event.toLowerCase()],
    });
  }

  /**
   * Log security event
   */
  logSecurityEvent(
    event: string,
    details: Record<string, unknown>,
    severity: 'low' | 'medium' | 'high' = 'medium'
  ): void {
    const normalizedLevel: NormalizedLevel =
      severity === 'high' ? 'error' : severity === 'medium' ? 'warn' : 'info';
    if (LEVEL_PRIORITY[normalizedLevel] < this.minLevelPriority) {
      return;
    }
    const level =
      severity === 'high'
        ? LOG_LEVEL.ERROR
        : severity === 'medium'
          ? LOG_LEVEL.WARN
          : LOG_LEVEL.INFO;

    this.log(
      this.createLogEntry(level, `Security event: ${event}`, {
        context: details,
        tags: ['security', event.toLowerCase(), severity],
      }),
      normalizedLevel
    );
  }

  /**
   * Get recent logs
   */
  getRecentLogs(count: number = 100): LogEntry[] {
    if (this.logCount === 0 || count <= 0) {
      return [];
    }
    const n = Math.min(count, this.logCount);
    const result = new Array<LogEntry>(n);
    const startOffset = this.logCount - n;
    const capacity = this.logBuffer.length;
    for (let i = 0; i < n; i++) {
      result[i] = this.logBuffer[(this.logHead + startOffset + i) % capacity] as LogEntry;
    }
    return result;
  }

  /**
   * Get logs filtered by tag
   */
  getLogsByTag(tag: string, count?: number): LogEntry[] {
    if (this.logCount === 0) {
      return [];
    }
    const filtered: LogEntry[] = [];
    const capacity = this.logBuffer.length;
    for (let i = 0; i < this.logCount; i++) {
      const entry = this.logBuffer[(this.logHead + i) % capacity] as LogEntry;
      if (entry.tags && entry.tags.includes(tag)) {
        filtered.push(entry);
      }
    }
    return count ? filtered.slice(-count) : filtered;
  }

  /**
   * Clear logs
   */
  clearLogs(): void {
    this.logBuffer = [];
    this.logHead = 0;
    this.logCount = 0;
  }

  /**
   * Get log statistics
   */
  getStats(): {
    total: number;
    byLevel: Record<NormalizedLevel, number>;
    byTag: Record<string, number>;
  } {
    const byLevel: Record<NormalizedLevel, number> = {
      debug: 0,
      info: 0,
      warn: 0,
      error: 0,
    };

    const byTag: Record<string, number> = {};

    for (let i = 0; i < this.logCount; i++) {
      const entry = this.logBuffer[i] as LogEntry;
      const normalized = normalizeLogLevel(entry.level);
      byLevel[normalized]++;

      if (entry.tags) {
        for (const tag of entry.tags) {
          byTag[tag] = (byTag[tag] || 0) + 1;
        }
      }
    }

    return {
      total: this.logCount,
      byLevel,
      byTag,
    };
  }
}
