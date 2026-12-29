/**
 * 日志模块单元测试
 */

import {
  Logger,
  JsonFormatter,
  TextFormatter,
  SensitiveDataFilter,
  getLogger,
} from '../../../src/infrastructure/logger';
import { LOG_LEVEL } from '../../../src/infrastructure/logger/types';

describe('Logger Module', () => {
  describe('Logger', () => {
    it('should create logger with default options', () => {
      const logger = new Logger();
      expect(logger).toBeInstanceOf(Logger);
    });

    it('should log debug message', () => {
      const logger = new Logger({ enableConsole: false, minLevel: LOG_LEVEL.DEBUG });

      logger.debug('test debug message', {
        context: { key: 'value' },
        requestId: 'test-id',
      });

      const logs = logger.getRecentLogs(1);
      expect(logs).toHaveLength(1);
      expect(logs[0].level).toBe('debug');
      expect(logs[0].message).toBe('test debug message');
    });

    it('should log info message', () => {
      const logger = new Logger({ enableConsole: false });

      logger.info('test info message');

      const logs = logger.getRecentLogs(1);
      expect(logs).toHaveLength(1);
      expect(logs[0].level).toBe('info');
    });

    it('should log warn message', () => {
      const logger = new Logger({ enableConsole: false });

      logger.warn('test warning', { error: new Error('test error') });

      const logs = logger.getRecentLogs(1);
      expect(logs).toHaveLength(1);
      expect(logs[0].level).toBe('warn');
      expect(logs[0].error).toBeDefined();
    });

    it('should log error message', () => {
      const logger = new Logger({ enableConsole: false });

      logger.error('test error', { error: new Error('critical error') });

      const logs = logger.getRecentLogs(1);
      expect(logs).toHaveLength(1);
      expect(logs[0].level).toBe('error');
    });

    it('should respect minimum log level', () => {
      const logger = new Logger({ enableConsole: false, minLevel: LOG_LEVEL.WARN });

      logger.debug('debug message');
      logger.info('info message');
      logger.warn('warn message');
      logger.error('error message');

      const logs = logger.getRecentLogs();
      expect(logs).toHaveLength(2);
      expect(logs.map(l => l.level)).toEqual(['warn', 'error']);
    });

    it('should short-circuit suppressed log levels before filtering or buffering', () => {
      const logger = new Logger({ enableConsole: false, minLevel: LOG_LEVEL.WARN });
      const filterSpy = jest.spyOn(SensitiveDataFilter, 'filter');

      logger.debug('suppressed debug', { context: { password: 'secret', nested: { a: 1 } } });
      logger.info('suppressed info', { context: { token: 'cicada_tk_abc' } });

      expect(filterSpy).not.toHaveBeenCalled();
      expect(logger.getRecentLogs()).toHaveLength(0);
      expect(logger.getStats().total).toBe(0);

      logger.warn('kept warn', { context: { token: 'cicada_tk_abc' } });
      expect(filterSpy).toHaveBeenCalledTimes(1);
      expect(logger.getRecentLogs()).toHaveLength(1);
      expect(logger.getRecentLogs(1)[0].context).toEqual({ token: '[FILTERED]' });

      filterSpy.mockRestore();
    });

    it('should filter logs by tag', () => {
      const logger = new Logger({ enableConsole: false });

      logger.info('message 1', { tags: ['request'] });
      logger.info('message 2', { tags: ['websocket'] });
      logger.info('message 3', { tags: ['request'] });

      const requestLogs = logger.getLogsByTag('request');
      expect(requestLogs).toHaveLength(2);
    });

    it('should get log statistics', () => {
      const logger = new Logger({ enableConsole: false, minLevel: LOG_LEVEL.DEBUG });

      logger.debug('debug');
      logger.info('info');
      logger.warn('warn');
      logger.error('error');

      const stats = logger.getStats();
      expect(stats.total).toBe(4);
      expect(stats.byLevel.debug).toBe(1);
      expect(stats.byLevel.info).toBe(1);
      expect(stats.byLevel.warn).toBe(1);
      expect(stats.byLevel.error).toBe(1);
    });

    it('should clear logs', () => {
      const logger = new Logger({ enableConsole: false });

      logger.info('test');
      expect(logger.getRecentLogs()).toHaveLength(1);

      logger.clearLogs();
      expect(logger.getRecentLogs()).toHaveLength(0);
    });

    it('should limit log storage with O(1) ring buffer wrap preserving chronological order', () => {
      const logger = new Logger({ enableConsole: false, maxLogs: 5 });

      for (let i = 0; i < 12; i++) {
        logger.info(`message ${i}`, { tags: i % 2 === 0 ? ['even'] : ['odd'] });
      }

      const logs = logger.getRecentLogs();
      expect(logs).toHaveLength(5);
      expect(logs.map(entry => entry.message)).toEqual([
        'message 7',
        'message 8',
        'message 9',
        'message 10',
        'message 11',
      ]);
      expect(logger.getRecentLogs(2).map(entry => entry.message)).toEqual([
        'message 10',
        'message 11',
      ]);
      expect(logger.getLogsByTag('even').map(entry => entry.message)).toEqual([
        'message 8',
        'message 10',
      ]);
      expect(logger.getStats().total).toBe(5);
    });

    it('should skip in-memory retention when maxLogs is 0 while still logging to console', () => {
      const infoSpy = jest.spyOn(console, 'info').mockImplementation(() => undefined);
      const logger = new Logger({ enableConsole: true, maxLogs: 0 });

      logger.info('ephemeral message');

      expect(infoSpy).toHaveBeenCalledTimes(1);
      expect(logger.getRecentLogs()).toHaveLength(0);
      expect(logger.getStats().total).toBe(0);
      infoSpy.mockRestore();
    });
  });

  describe('JsonFormatter', () => {
    it('should format log entry as JSON', () => {
      const formatter = new JsonFormatter();
      const entry = {
        level: 'info' as const,
        timestamp: Date.now(),
        message: 'test message',
        context: { key: 'value' },
        requestId: 'test-id',
      };

      const formatted = formatter.format(entry);
      const parsed = JSON.parse(formatted);

      expect(parsed.level).toBe('info');
      expect(parsed.message).toBe('test message');
      expect(parsed.request_id).toBe('test-id');
      expect(parsed.context).toEqual({ key: 'value' });
    });

    it('promotes operational fields for Cloudflare log queries', () => {
      const formatter = new JsonFormatter();
      const formatted = formatter.format({
        level: 'error',
        timestamp: Date.now(),
        message: 'request failed',
        requestId: 'req-observability',
        context: {
          route: '/relay/:liveSession',
          status: 500,
          error_type: 'server_error',
          duration_ms: 12,
          do_operation: 'websocket_upgrade',
          websocket_outcome: 'upgrade_failed',
        },
      });

      expect(JSON.parse(formatted)).toEqual(
        expect.objectContaining({
          request_id: 'req-observability',
          route: '/relay/:liveSession',
          status: 500,
          error_type: 'server_error',
          duration_ms: 12,
          do_operation: 'websocket_upgrade',
          websocket_outcome: 'upgrade_failed',
        })
      );
    });
  });

  describe('TextFormatter', () => {
    it('should format log entry as text', () => {
      const formatter = new TextFormatter();
      const entry = {
        level: 'info' as const,
        timestamp: Date.now(),
        message: 'test message',
        requestId: 'test-id',
      };

      const formatted = formatter.format(entry);

      expect(formatted).toContain('INFO');
      expect(formatted).toContain('test message');
      expect(formatted).toContain('test-id');
    });
  });

  describe('SensitiveDataFilter', () => {
    it('should filter sensitive fields', () => {
      const data = {
        username: 'user',
        password: 'secret123',
        api_key: 'key123',
        nonce: 'nonce123',
        pairingCode: 'AB23CD45',
        authorization: 'Bearer cicada_tk_secret',
        grantToken: 'cicada_tk_secret',
        tokenHash: 'hash123',
        payload: { ciphertext: 'secret-ciphertext' },
        email: 'user@example.com',
      };

      const filtered = SensitiveDataFilter.filter(data);

      expect(filtered.username).toBe('user');
      expect(filtered.password).toBe('[FILTERED]');
      expect(filtered.api_key).toBe('[FILTERED]');
      expect(filtered.nonce).toBe('[FILTERED]');
      expect(filtered.pairingCode).toBe('[FILTERED]');
      expect(filtered.authorization).toBe('[FILTERED]');
      expect(filtered.grantToken).toBe('[FILTERED]');
      expect(filtered.tokenHash).toBe('[FILTERED]');
      expect(filtered.payload).toBe('[FILTERED]');
      expect(filtered.email).toBe('user@example.com');
    });

    it('should filter nested objects', () => {
      const data = {
        user: {
          name: 'user',
          credentials: {
            password: 'secret',
            token: 'token123',
          },
        },
      };

      const filtered = SensitiveDataFilter.filter(data);

      expect(filtered.user.name).toBe('user');
      expect(filtered.user.credentials.password).toBe('[FILTERED]');
      expect(filtered.user.credentials.token).toBe('[FILTERED]');
    });

    it('should filter arrays', () => {
      const data = [{ password: 'secret1' }, { password: 'secret2' }];

      const filtered = SensitiveDataFilter.filter(data);

      expect(filtered[0].password).toBe('[FILTERED]');
      expect(filtered[1].password).toBe('[FILTERED]');
    });

    it('should filter enrollment codes, admin tokens, and sensitive inline string patterns', () => {
      const data = {
        enrollmentCode: 'cicada_enroll_abc123',
        admin_token: 'admin-secret',
        url: 'wss://relay.example.com/relay/live-secret-session',
        route: '/relay/:liveSession',
        note: 'Header Bearer secretval token cicada_tk_full123 enroll cicada_enroll_xyz789',
      };

      const filtered = SensitiveDataFilter.filter(data);

      expect(filtered.enrollmentCode).toBe('[FILTERED]');
      expect(filtered.admin_token).toBe('[FILTERED]');
      expect(filtered.url).toBe('wss://relay.example.com/relay/:liveSession');
      expect(filtered.route).toBe('/relay/:liveSession');
      expect(filtered.note).toContain('Bearer [FILTERED]');
      expect(filtered.note).toContain('cicada_tk_[FILTERED]');
      expect(filtered.note).toContain('cicada_enroll_[FILTERED]');
      expect(filtered.note).not.toContain('secretval');
      expect(filtered.note).not.toContain('full123');
      expect(filtered.note).not.toContain('xyz789');
    });

    it('should recompile pattern when custom sensitive fields are added dynamically', () => {
      SensitiveDataFilter.addSensitiveField('customOtp');
      const filtered = SensitiveDataFilter.filter({
        userCustomOtpCode: '123456',
        harmless: 'visible',
      });

      expect(filtered.userCustomOtpCode).toBe('[FILTERED]');
      expect(filtered.harmless).toBe('visible');
    });
  });

  describe('getLogger', () => {
    it('should create logger with custom options', () => {
      const logger = getLogger({
        minLevel: LOG_LEVEL.DEBUG,
        enableDebug: true,
      });

      expect(logger).toBeInstanceOf(Logger);
    });

    it('should detect debug mode from env', () => {
      const logger = getLogger({
        env: { DEBUG_MODE: 'true' },
      });

      expect(logger).toBeInstanceOf(Logger);
    });
  });
});
