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
  // continuous=true 持续开启，否则按 lease_minutes 计时。停止时仅显式要求才撤帘。
  'work_session_start',
  'work_session_stop',
  'privacy_shield_enable',
  'privacy_shield_disable',
] as const;

/**
 * 高风险命令：`--commands all` 不包含这些命令，必须逐个点名才授权。
 */
export const HIGH_RISK_COMMANDS = [
  'sentry_stop',
  'sentry_unlock',
] as const satisfies readonly (typeof COMMANDS)[number][];
