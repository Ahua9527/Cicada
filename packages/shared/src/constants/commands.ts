/**
 * 命令常量定义
 *
 * 这个文件提供了命令相关的常量，方便在代码中引用。
 * 所有常量都基于 protocol/commands.ts 中的权威定义。
 *
 * @see ../types/command.types.ts
 * @see ../validators/command.validator.ts
 */

import { COMMANDS } from '../protocol/commands.js';
import type { CommandType } from '../types/command.types.js';

/**
 * 权威命令列表（数组形式）
 */
export const AUTHORITATIVE_COMMANDS = COMMANDS;

/**
 * 命令数量
 */
export const COMMAND_COUNT = AUTHORITATIVE_COMMANDS.length;

/**
 * 命令描述映射
 */
export const COMMAND_DESCRIPTIONS: Readonly<Record<CommandType, string>> = {
  lock: '锁定屏幕',
  ping: '连接测试',
  sleep_displays: '显示器休眠',
  status: '获取设备状态',
  sentry_start: '启动哨兵',
  sentry_stop: '停止哨兵',
  sentry_status: '获取哨兵状态',
  sentry_unlock: '解除哨兵告警',
  wake: '唤醒显示器',
  work_session_start: '开启离开工作会话',
  work_session_stop: '结束离开工作会话',
  privacy_shield_enable: '启用隐私幕帘',
  privacy_shield_disable: '解除隐私幕帘',
  test_run_start: '启动受控无头测试',
  test_run_status: '查询无头测试状态',
  test_run_logs: '读取无头测试增量日志',
  test_run_cancel: '取消无头测试会话',
} as const;

/**
 * 命令分类
 */
export const COMMAND_CATEGORIES = {
  SYSTEM: ['lock', 'sleep_displays', 'wake'] as const,
  UTILITY: ['ping', 'status'] as const,
  SENTRY: ['sentry_start', 'sentry_stop', 'sentry_status', 'sentry_unlock'] as const,
  WORK_SESSION: ['work_session_start', 'work_session_stop', 'privacy_shield_enable', 'privacy_shield_disable'] as const,
  HEADLESS_TEST: ['test_run_start', 'test_run_status', 'test_run_logs', 'test_run_cancel'] as const,
} as const;

/**
 * 已弃用的命令（用于向后兼容性提示）
 */
export const DEPRECATED_COMMANDS = {
  caffeinate: 'work_session_start',
  decaffeinate: 'work_session_stop',
  sleep_hold: 'work_session_start',
  sleep_release: 'work_session_stop',
} as const;

/**
 * 检查命令是否有效
 */
export function isValidCommand(cmd: string): cmd is CommandType {
  return AUTHORITATIVE_COMMANDS.includes(cmd as CommandType);
}

/**
 * 获取命令描述
 */
export function getCommandDescription(cmd: CommandType): string {
  return COMMAND_DESCRIPTIONS[cmd];
}

/**
 * 获取弃用命令的替代方案
 */
export function getDeprecatedCommandReplacement(cmd: string): CommandType | undefined {
  return DEPRECATED_COMMANDS[cmd as keyof typeof DEPRECATED_COMMANDS] as CommandType | undefined;
}
