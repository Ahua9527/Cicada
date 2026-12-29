/**
 * Logger Filters
 * Provides data filtering and sanitization for logs
 */

import type { LogEntry } from './types';
import { redactSensitiveText } from '../../utils/sensitive-error';

function escapeRegExp(literal: string): string {
  return literal.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function compileSensitiveFieldPattern(fields: readonly string[]): RegExp {
  const lowered: string[] = [];
  for (const field of fields) {
    const lower = field.toLowerCase();
    if (!lowered.includes(lower)) {
      lowered.push(lower);
    }
  }
  // Drop superstrings already matched by a shorter substring pattern (exact substring equivalence).
  const minimal = lowered.filter(
    candidate =>
      candidate.length === 0 ||
      !lowered.some(other => other.length > 0 && other.length < candidate.length && candidate.includes(other))
  );
  return new RegExp(minimal.map(escapeRegExp).join('|'), 'i');
}

/**
 * Sensitive data filter
 * Filters out sensitive information from log context
 */
export class SensitiveDataFilter {
  private static readonly SENSITIVE_FIELDS = [
    'api_key',
    'API_KEY',
    'password',
    'token',
    'authorization',
    'secret',
    'key',
    'nonce',
    'signature',
    'ciphertext',
    'pairing',
    'pairingCode',
    'pairing_code',
    'payload',
    'tokenHash',
    'grantToken',
    'cicada_tk',
    'cicada_enroll',
    'enrollment',
    'enrollmentCode',
    'enrollment_code',
    'adminToken',
    'admin_token',
    'apiKey',
    'apiSecret',
    'accessToken',
    'refreshToken',
    'privateKey',
  ];

  private static sensitiveFieldPattern: RegExp = compileSensitiveFieldPattern(
    SensitiveDataFilter.SENSITIVE_FIELDS
  );

  private static redactString(value: string): string {
    return redactSensitiveText(value);
  }

  /**
   * Filter sensitive information from an object
   */
  static filter<T>(obj: T): T {
    if (obj === null || obj === undefined) {
      return obj;
    }

    if (typeof obj === 'string') {
      return this.redactString(obj) as T;
    }

    if (typeof obj !== 'object') {
      return obj;
    }

    if (Array.isArray(obj)) {
      const len = obj.length;
      const out = new Array(len);
      for (let i = 0; i < len; i++) {
        out[i] = this.filter(obj[i]);
      }
      return out as T;
    }

    const filtered: Record<string, unknown> = {};
    const source = obj as Record<string, unknown>;
    const pattern = this.sensitiveFieldPattern;
    for (const key in source) {
      if (!Object.prototype.hasOwnProperty.call(source, key)) {
        continue;
      }
      if (pattern.test(key)) {
        filtered[key] = '[FILTERED]';
        continue;
      }
      const value = source[key];
      if (typeof value === 'string') {
        filtered[key] = this.redactString(value);
      } else if (value !== null && typeof value === 'object') {
        filtered[key] = this.filter(value);
      } else {
        filtered[key] = value;
      }
    }

    return filtered as T;
  }

  /**
   * Add custom sensitive field patterns
   */
  static addSensitiveField(field: string): void {
    if (!this.SENSITIVE_FIELDS.includes(field)) {
      this.SENSITIVE_FIELDS.push(field);
      this.sensitiveFieldPattern = compileSensitiveFieldPattern(this.SENSITIVE_FIELDS);
    }
  }

  /**
   * Get list of sensitive fields
   */
  static getSensitiveFields(): readonly string[] {
    return this.SENSITIVE_FIELDS;
  }
}

/**
 * Tag filter
 * Filters log entries by tags
 */
export class TagFilter {
  /**
   * Filter logs by tag
   */
  static filterByTag(logs: LogEntry[], tag: string): LogEntry[] {
    return logs.filter(entry => entry.tags && entry.tags.includes(tag));
  }

  /**
   * Filter logs by multiple tags (OR logic)
   */
  static filterByAnyTag(logs: LogEntry[], tags: string[]): LogEntry[] {
    return logs.filter(entry => entry.tags && entry.tags.some(tag => tags.includes(tag)));
  }

  /**
   * Filter logs by multiple tags (AND logic)
   */
  static filterByAllTags(logs: LogEntry[], tags: string[]): LogEntry[] {
    return logs.filter(entry => {
      const entryTags = entry.tags;
      return entryTags !== undefined && tags.every(tag => entryTags.includes(tag));
    });
  }
}

/**
 * Time range filter
 * Filters log entries by time range
 */
export class TimeRangeFilter {
  /**
   * Filter logs within a time range
   */
  static filterByTimeRange(logs: LogEntry[], startTime: number, endTime: number): LogEntry[] {
    return logs.filter(entry => entry.timestamp >= startTime && entry.timestamp <= endTime);
  }

  /**
   * Filter logs from last N minutes
   */
  static filterLastMinutes(logs: LogEntry[], minutes: number): LogEntry[] {
    const now = Date.now();
    const startTime = now - minutes * 60 * 1000;
    return this.filterByTimeRange(logs, startTime, now);
  }

  /**
   * Filter logs from last N hours
   */
  static filterLastHours(logs: LogEntry[], hours: number): LogEntry[] {
    const now = Date.now();
    const startTime = now - hours * 60 * 60 * 1000;
    return this.filterByTimeRange(logs, startTime, now);
  }
}

/**
 * Level filter
 * Filters log entries by level
 */
export class LevelFilter {
  /**
   * Filter logs by level
   */
  static filterByLevel(logs: LogEntry[], level: string): LogEntry[] {
    return logs.filter(entry => entry.level === level);
  }

  /**
   * Filter logs by minimum level
   */
  static filterByMinLevel(logs: LogEntry[], minLevel: string): LogEntry[] {
    const levelOrder = ['debug', 'info', 'warn', 'error'];
    const minIndex = levelOrder.indexOf(minLevel.toLowerCase());

    if (minIndex === -1) {
      return logs;
    }

    return logs.filter(entry => {
      const entryIndex = levelOrder.indexOf(entry.level.toLowerCase());
      return entryIndex >= minIndex;
    });
  }
}
