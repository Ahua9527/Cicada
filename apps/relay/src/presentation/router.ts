/**
 * Router
 * Route matching and dispatching logic
 */

import type { Middleware, MiddlewareContext } from '../types';
import {
  handleWebSocketRoute,
  handleStatusRoute,
  handleDeviceListRoute,
  handleHealthRoute,
  handleAdminDeviceResetRoute,
  handleAdminEnrollmentCodeRoute,
  handleControlCommandRoute,
  handleMcpRoute,
  handleMcpOptionsRoute,
  handleMcpUnsupportedMethodRoute,
} from './routes';
import { sanitizePathname } from './request-url-sanitizer';
import { createPublicServerErrorResponse } from './public-error-response';

export interface Route {
  pattern: RegExp;
  methods: string[];
  handler: (context: MiddlewareContext) => Promise<Response>;
}

/**
 * Router class
 */
export class Router {
  private routes: Route[] = [];
  private registeredRoutesRef?: Route[];
  private staticRoutes = new Map<string, Map<string, Route>>();
  private relayRoute?: Route;

  /**
   * Register routes
   */
  registerRoutes(additionalHandlers: {
    handleRoot: (context: MiddlewareContext) => Promise<Response>;
    handleFavicon: (context: MiddlewareContext) => Promise<Response>;
  }) {
    const rootRoute: Route = { pattern: /^\/$/, methods: ['GET'], handler: additionalHandlers.handleRoot };
    const faviconRoute: Route = { pattern: /^\/favicon\.ico$/, methods: ['GET'], handler: additionalHandlers.handleFavicon };
    const relayRoute: Route = { pattern: /^\/relay\/[^/]+$/, methods: ['GET'], handler: handleWebSocketRoute };
    const controlRoute: Route = { pattern: /^\/v1\/control\/command$/, methods: ['POST'], handler: handleControlCommandRoute };
    const mcpPostRoute: Route = { pattern: /^\/mcp$/, methods: ['POST'], handler: handleMcpRoute };
    const mcpOptionsRoute: Route = { pattern: /^\/mcp$/, methods: ['OPTIONS'], handler: handleMcpOptionsRoute };
    const mcpUnsupportedRoute: Route = {
      pattern: /^\/mcp$/,
      methods: ['GET', 'DELETE', 'PUT', 'PATCH', 'HEAD'],
      handler: handleMcpUnsupportedMethodRoute,
    };
    const adminResetRoute: Route = { pattern: /^\/v1\/admin\/device-reset$/, methods: ['POST'], handler: handleAdminDeviceResetRoute };
    const adminEnrollRoute: Route = { pattern: /^\/v1\/admin\/enrollment-codes$/, methods: ['POST'], handler: handleAdminEnrollmentCodeRoute };
    const statusRoute: Route = { pattern: /^\/status$/, methods: ['GET'], handler: handleStatusRoute };
    const devicesRoute: Route = { pattern: /^\/devices$/, methods: ['GET'], handler: handleDeviceListRoute };
    const healthRoute: Route = { pattern: /^\/health$/, methods: ['GET'], handler: handleHealthRoute };

    this.routes = [
      rootRoute,
      faviconRoute,
      relayRoute,
      controlRoute,
      mcpPostRoute,
      mcpOptionsRoute,
      mcpUnsupportedRoute,
      adminResetRoute,
      adminEnrollRoute,
      statusRoute,
      devicesRoute,
      healthRoute,
    ];
    this.registeredRoutesRef = this.routes;
    this.relayRoute = relayRoute;

    const staticTable = new Map<string, Map<string, Route>>();
    const registerStatic = (pathname: string, route: Route) => {
      let byMethod = staticTable.get(pathname);
      if (byMethod === undefined) {
        byMethod = new Map<string, Route>();
        staticTable.set(pathname, byMethod);
      }
      for (const method of route.methods) {
        byMethod.set(method, route);
      }
    };

    registerStatic('/', rootRoute);
    registerStatic('/favicon.ico', faviconRoute);
    registerStatic('/v1/control/command', controlRoute);
    registerStatic('/mcp', mcpPostRoute);
    registerStatic('/mcp', mcpOptionsRoute);
    registerStatic('/mcp', mcpUnsupportedRoute);
    registerStatic('/v1/admin/device-reset', adminResetRoute);
    registerStatic('/v1/admin/enrollment-codes', adminEnrollRoute);
    registerStatic('/status', statusRoute);
    registerStatic('/devices', devicesRoute);
    registerStatic('/health', healthRoute);

    this.staticRoutes = staticTable;
  }

  /**
   * Find matching route
   */
  findRoute(pathname: string, method: string): Route | undefined {
    if (this.routes === this.registeredRoutesRef) {
      const byMethod = this.staticRoutes.get(pathname);
      if (byMethod !== undefined) {
        return byMethod.get(method);
      }
      if (
        method === 'GET' &&
        pathname.length > 7 &&
        pathname.startsWith('/relay/') &&
        pathname.indexOf('/', 7) === -1
      ) {
        return this.relayRoute;
      }
      return undefined;
    }

    return this.routes.find(
      route => route.pattern.test(pathname) && route.methods.includes(method)
    );
  }

  /**
   * Create router middleware
   */
  createMiddleware(): Middleware {
    return async context => {
      const pathname = context.url.pathname;
      const method = context.method;

      const route = this.findRoute(pathname, method);

      if (!route) {
        context.logger.warn('Route not found', {
          requestId: context.requestId,
          context: { pathname: sanitizePathname(pathname), method },
          tags: ['routing', 'error'],
        });

        return {
          continue: false,
          response: Response.json(
            {
              ok: false,
              error: 'API endpoint not found',
              path: pathname,
            },
            { status: 404 }
          ),
        };
      }

      try {
        const response = await route.handler(context);
        return { continue: false, response };
      } catch (error) {
        context.logger.error('Route handler failed', {
          requestId: context.requestId,
          error: error as Error,
          context: { pathname: sanitizePathname(pathname), method },
          tags: ['routing', 'error'],
        });

        return {
          continue: false,
          response: createPublicServerErrorResponse(context.requestId),
        };
      }
    };
  }
}
