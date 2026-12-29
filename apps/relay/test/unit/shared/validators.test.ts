import { COMMANDS, HIGH_RISK_COMMANDS } from '@cicada/shared/protocol/commands';
import { CommandValidator, isCommandSupported } from '@cicada/shared/validators/command.validator';
import { NonceValidator } from '@cicada/shared/validators/nonce.validator';
import { SessionValidator } from '@cicada/shared/validators/session.validator';

describe('shared validators', () => {
  describe('CommandValidator contract coverage', () => {
    it('accepts every command in COMMANDS and keeps HIGH_RISK_COMMANDS as a subset', () => {
      const validator = new CommandValidator();
      const commandSet = new Set<string>(COMMANDS);

      for (const command of COMMANDS) {
        expect(isCommandSupported(command)).toBe(true);
        expect(
          validator.validate({
            device_id: 'MAC_0123456789ABCDEF0123456789ABCDEF',
            command,
          })
        ).toBe(true);
      }

      for (const highRisk of HIGH_RISK_COMMANDS) {
        expect(commandSet.has(highRisk)).toBe(true);
      }

      expect(
        validator.validate({
          device_id: 'MAC_0123456789ABCDEF0123456789ABCDEF',
          command: 'unknown_command_xyz' as (typeof COMMANDS)[number],
        })
      ).toBe(false);
    });
  });

  describe('NonceValidator', () => {
    beforeEach(() => jest.spyOn(Date, 'now').mockReturnValue(10_000));

    it('accepts a fresh nonce and rejects stale or replayed values', () => {
      const validator = new NonceValidator(1_000);

      expect(validator.validate('fresh', 10_000)).toBe(true);
      expect(validator.validate('fresh', 10_000)).toBe(false);
      expect(validator.validate('old', 8_999)).toBe(false);
    });

    it('retains future-dated nonces through their full validity window', () => {
      const validator = new NonceValidator(1_000);
      const dateNowSpy = jest.spyOn(Date, 'now');

      // now=10_000，时间戳取窗口尽头 11_000：接受并记录
      expect(validator.validate('future', 11_000)).toBe(true);

      // 时间推进到原"首次使用锚定"的过期点 11_000：该时间戳仍然合法，
      // nonce 必须仍被标记为已使用（重放拒绝）
      dateNowSpy.mockReturnValue(11_000);
      expect(validator.validate('future', 11_000)).toBe(false);
      expect(validator.isNonceUsed('future')).toBe(true);

      // 时间戳窗口真正结束后（>12_000），条目才可过期
      dateNowSpy.mockReturnValue(12_001);
      expect(validator.isNonceUsed('future')).toBe(false);
      expect(validator.validate('future', 11_000)).toBe(false); // 时间戳已 stale
    });

    it('rejects replay at the exact expiry boundary', () => {
      const validator = new NonceValidator(1_000);
      const dateNowSpy = jest.spyOn(Date, 'now');

      // now=10_000，时间戳=10_000：接受并记录，expiry = timestamp + maxAge = 11_000。
      expect(validator.validate('edge', 10_000)).toBe(true);

      // 恰好在 now == expiry（11_000）：时间戳仍合法（|11_000-10_000|=1000，未 >1000），
      // nonce 必须仍标记已用——否则捕获的请求能在该精确边界重放。过期发生在边界之后。
      dateNowSpy.mockReturnValue(11_000);
      expect(validator.isNonceUsed('edge')).toBe(true);
      expect(validator.validate('edge', 10_000)).toBe(false);

      // 越过边界（now > expiry）条目才过期。
      dateNowSpy.mockReturnValue(11_001);
      expect(validator.isNonceUsed('edge')).toBe(false);
    });

    it('supports explicit marking, bounded cleanup, and clearing', () => {
      const validator = new NonceValidator();
      validator.markNonceUsed('one');
      validator.cleanup(1);
      expect(validator.isNonceUsed('one')).toBe(true);

      validator.markNonceUsed('two');
      validator.cleanup(1);
      expect(validator.isNonceUsed('one')).toBe(false);

      validator.markNonceUsed('three');
      validator.clear();
      expect(validator.isNonceUsed('three')).toBe(false);
    });

    it('enforces maxEntries cap with FIFO eviction while rejecting replays of recent nonces', () => {
      const validator = new NonceValidator(60_000, 5);

      for (let i = 0; i < 20; i++) {
        expect(validator.validate(`nonce-${i}`, 10_000)).toBe(true);
      }

      // Most recent 5 nonces remain tracked and must reject replays.
      for (let i = 15; i < 20; i++) {
        expect(validator.isNonceUsed(`nonce-${i}`)).toBe(true);
        expect(validator.validate(`nonce-${i}`, 10_000)).toBe(false);
      }

      // Oldest nonces were evicted so memory stays strictly bounded at maxEntries=5.
      expect(validator.isNonceUsed('nonce-0')).toBe(false);
      expect(validator.isNonceUsed('nonce-14')).toBe(false);

      // Refreshing an existing nonce via markNonceUsed must not evict other active nonces.
      validator.markNonceUsed('nonce-19');
      expect(validator.isNonceUsed('nonce-15')).toBe(true);
    });

    it('reclaims expired entries periodically during validate() without manual cleanup calls', () => {
      const dateNowSpy = jest.spyOn(Date, 'now').mockReturnValue(10_000);
      const validator = new NonceValidator(1_000, 100);

      for (let i = 0; i < 20; i++) {
        expect(validator.validate(`old-${i}`, 10_000)).toBe(true);
      }

      // Advance past expiry + cleanup interval; validate() runs bounded cleanup automatically.
      dateNowSpy.mockReturnValue(12_001);
      expect(validator.validate('fresh-1', 12_001)).toBe(true);

      const retained = (validator as unknown as { usedNonces: Map<string, number> }).usedNonces;
      expect(retained.size).toBe(1);
      expect(validator.isNonceUsed('fresh-1')).toBe(true);
    });
  });

  describe('SessionValidator', () => {
    it('accepts omitted optional timestamps', () => {
      expect(
        new SessionValidator().validate({
          sessionId: null,
          isActive: false,
          createdAt: null,
          lastActivity: null,
        })
      ).toBe(true);
    });

    it('reports every invalid optional field', () => {
      const validator = new SessionValidator();

      expect(
        validator.validate({
          sessionId: 'short',
          isActive: true,
          createdAt: -1,
          lastActivity: -1,
          connectedAt: -1,
          lastPing: -1,
        })
      ).toBe(false);
      expect(validator.getErrors()).toHaveLength(5);
    });
  });
});
