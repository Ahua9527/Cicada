/**
 * Routes Module
 * Exports all route handlers
 */

export { handleWebSocketRoute } from './websocket.route';
export { handleStatusRoute } from './status.route';
export { handleDeviceListRoute } from './device.route';
export { handleAdminDeviceResetRoute, handleAdminEnrollmentCodeRoute } from './admin.route';
export { handleHealthRoute } from './health.route';
export {
  handleMcpRoute,
  handleMcpOptionsRoute,
  handleMcpUnsupportedMethodRoute,
} from './mcp.route';
export { handleControlCommandRoute } from './control.route';
