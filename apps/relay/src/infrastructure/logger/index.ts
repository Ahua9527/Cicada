/**
 * Logger Module
 * Exports all logger functionality
 */

export { Logger } from './worker.logger';
export { JsonFormatter, TextFormatter, ColorConsoleFormatter } from './formatters';
export type { LogFormatter } from './formatters';
export { SensitiveDataFilter, TagFilter, TimeRangeFilter, LevelFilter } from './filters';
export {
  LOG_LEVEL,
  LEVEL_ORDER,
  normalizeLogLevel,
  type LogEntry,
  type LoggerOptions,
  type NormalizedLevel,
} from './types';

import { Logger } from './worker.logger';
import { JsonFormatter } from './formatters';
import { LOG_LEVEL, LEVEL_ORDER, type LoggerOptions, type NormalizedLevel } from './types';

function resolveEnvLogLevel(raw?: string): NormalizedLevel | undefined {
  if (!raw) {
    return undefined;
  }
  const normalized = raw.trim().toLowerCase() as NormalizedLevel;
  return LEVEL_ORDER.includes(normalized) ? normalized : undefined;
}

/**
 * Default logger instance
 */
export const defaultLogger = new Logger({
  formatter: new JsonFormatter(),
  minLevel: LOG_LEVEL.INFO,
  enableConsole: true,
});

/**
 * Get logger instance
 */
export function getLogger(options?: LoggerOptions): Logger {
  const explicitDebug = options?.env?.DEBUG_MODE === 'true';
  const explicitEnvLevel = resolveEnvLogLevel(options?.env?.LOG_LEVEL);
  const isDevFallback = !explicitEnvLevel && options?.env?.NODE_ENV === 'development';
  const resolvedMinLevel =
    options?.minLevel ??
    (explicitDebug ? LOG_LEVEL.DEBUG : explicitEnvLevel ?? (isDevFallback ? LOG_LEVEL.DEBUG : LOG_LEVEL.INFO));
  const isDebugMode = explicitDebug || resolvedMinLevel === LOG_LEVEL.DEBUG;

  const debugOptions: LoggerOptions = {
    ...options,
    enableDebug: options?.enableDebug ?? isDebugMode,
    minLevel: resolvedMinLevel,
    enableConsole: options?.enableConsole ?? true,
    enableStructured: options?.enableStructured,
  };

  if (debugOptions.enableDebug) {
    debugOptions.formatter ??= new JsonFormatter();
  }

  return new Logger(debugOptions);
}

/**
 * Get debug logger instance
 */
export function getDebugLogger(): Logger {
  return getLogger({
    minLevel: LOG_LEVEL.DEBUG,
    enableDebug: true,
    enableConsole: true,
  });
}
