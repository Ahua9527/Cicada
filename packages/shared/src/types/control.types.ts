/**
 * Unified Multi-Device Control Request, Authorization & MCP Tool Contract
 * Aligned with docs/architecture-mcp-relay.md.
 */

export const CONTROL_SCOPES = [
  'read:status',
  'control:work_session',
  'control:privacy_shield',
  'run:tests',
  'read:test_logs',
  'system:high_risk',
] as const;

export type ControlScope = (typeof CONTROL_SCOPES)[number];

export const HEADLESS_TEST_PROFILES = ['swiftpm', 'xcodebuild'] as const;
export type HeadlessTestProfile = (typeof HEADLESS_TEST_PROFILES)[number];

export const PRIVACY_SHIELD_THEMES = ['sheer_silk', 'fluted_glass', 'rain_fog'] as const;
export type PrivacyShieldTheme = (typeof PRIVACY_SHIELD_THEMES)[number];

export const MCP_TOOL_NAMES = [
  'device.list',
  'device.status',
  'work_session.start',
  'work_session.stop',
  'privacy_shield.enable',
  'privacy_shield.disable',
  'test_run.start',
  'test_run.status',
  'test_run.logs',
  'test_run.cancel',
] as const;

export type McpToolName = (typeof MCP_TOOL_NAMES)[number];

export interface ControlRequest {
  request_id: string;
  client_id: string;
  device_id: string;
  action: string;
  scope: ControlScope;
  arguments: Record<string, unknown>;
  deadline: number;
  test_session_id?: string;
}

export interface ClientDeviceGrant {
  client_id: string;
  device_ids: string[];
  scopes: ControlScope[];
  expires_at: number;
  created_at: number;
  label?: string;
}

export interface HeadlessTestSessionSnapshot {
  test_session_id: string;
  device_id: string;
  profile: HeadlessTestProfile;
  state: 'running' | 'passed' | 'failed' | 'cancelled';
  exit_code?: number;
  started_at: number;
  finished_at?: number;
  total_lines: number;
}
