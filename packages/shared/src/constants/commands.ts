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
  lock: '确认系统锁屏后解除幕帘',
  ping: '连接测试',
  sleep_displays: '锁屏并开启离席守护后熄灭屏幕',
  status: '获取设备状态',
  sentry_start: '启动离席守护',
  sentry_stop: '停止离席守护',
  sentry_status: '获取离席守护状态',
  sentry_unlock: '解除离席告警',
  wake: '唤醒显示器',
  work_session_start: '持续或定时保持唤醒',
  work_session_stop: '结束唤醒保护，默认保留幕帘',
  privacy_shield_enable: '启用隐私幕帘',
  privacy_shield_disable: '解除隐私幕帘',
} as const;

/**
 * 命令分类
 */
export const COMMAND_CATEGORIES = {
  SYSTEM: ['lock', 'sleep_displays', 'wake'] as const,
  UTILITY: ['ping', 'status'] as const,
  SENTRY: ['sentry_start', 'sentry_stop', 'sentry_status', 'sentry_unlock'] as const,
  WORK_SESSION: ['work_session_start', 'work_session_stop', 'privacy_shield_enable', 'privacy_shield_disable'] as const,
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
