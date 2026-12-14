export const COMMAND_PROTOCOL_VERSION = 2;

export const COMMANDS = [
  'lock',
  'ping',
  'sleep_displays',
  'status',
  'sentry_start',
  'sentry_stop',
  'sentry_status',
  'sentry_unlock',
  'wake',
  'work_session_start',
  'work_session_stop',
  'privacy_shield_enable',
  'privacy_shield_disable',
  'test_run_start',
  'test_run_status',
  'test_run_logs',
  'test_run_cancel',
] as const;

/**
 * 高风险命令：`--commands all` 不包含这些命令，必须逐个点名才授权。
 */
export const HIGH_RISK_COMMANDS = [
  'sentry_stop',
  'sentry_unlock',
] as const satisfies readonly (typeof COMMANDS)[number][];
