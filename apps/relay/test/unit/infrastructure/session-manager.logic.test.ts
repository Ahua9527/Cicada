import {
  authorizeControlGrant,
  clientGrantListsEqual,
  clientGrantsEqual,
  CLIENT_GRANT_RETENTION_MS,
  extractCapabilityToken,
  extractControlBearerToken,
  extractControlBearerTokenFromHeader,
  methodNotAllowed,
  normalizeClientGrant,
  normalizeGrantCommands,
  parseControlCommandPayload,
  pruneRetainedClientGrants,
  readJsonObject,
  controlErrorResponse,
  controlFailureStatus,
} from '../../../src/infrastructure/persistence/durable-objects/session-manager.logic';

describe('SessionManager pure logic', () => {
  it.each([
    ['grant_expired', 403],
    ['grant_revoked', 403],
    ['command_not_allowed', 403],
    ['agent_unavailable', 503],
    ['command_timeout', 504],
    ['unknown', 400],
    [undefined, 400],
  ])('maps control failure %s to %s', (code, expected) => {
    expect(controlFailureStatus(code)).toBe(expected);
  });

  it('normalizes, deduplicates, and preserves control command order', () => {
    expect(normalizeGrantCommands([' ping ', 'status', 'ping', '', '  '])).toEqual([
      'ping',
      'status',
    ]);
    expect(normalizeGrantCommands(undefined)).toEqual([]);
  });

  it('maps method-not-allowed responses without DO state', async () => {
    const response = methodNotAllowed(['GET', 'POST']);

    expect(response.status).toBe(405);
    expect(response.headers.get('Allow')).toBe('GET, POST');
    expect(await response.json()).toEqual({ success: false, error: 'Method not allowed' });
  });

  it('accepts only JSON objects', async () => {
    const valid = await readJsonObject(
      new Request('http://session', { method: 'POST', body: '{"command":"ping"}' })
    );
    const array = await readJsonObject(
      new Request('http://session', { method: 'POST', body: '["ping"]' })
    );
    const malformed = await readJsonObject(
      new Request('http://session', { method: 'POST', body: '{' })
    );

    expect(valid).toEqual({ command: 'ping' });
    expect(array).toBeUndefined();
    expect(malformed).toBeUndefined();
  });

  it('normalizes valid client grants against an injected clock', () => {
    expect(
      normalizeClientGrant(
        'device-1',
        {
          grantId: ' grant-1 ',
          name: ' Desk ',
          tokenHash: ' hash ',
          tokenPreview: ' preview ',
          allowedCommands: [' ping ', 'ping', 'status'],
          expiresAt: 2_000,
        },
        1_000
      )
    ).toEqual({
      grantId: 'grant-1',
      deviceId: 'device-1',
      name: 'Desk',
      tokenHash: 'hash',
      tokenPreview: 'preview',
      allowedCommands: ['ping', 'status'],
      expiresAt: 2_000,
      revokedAt: undefined,
      createdAt: 1_000,
      updatedAt: 1_000,
    });
    expect(
      normalizeClientGrant(
        'device-1',
        {
          grantId: 'grant-1',
          name: 'Desk',
          tokenHash: 'hash',
          tokenPreview: 'preview',
          allowedCommands: ['ping'],
          expiresAt: 1_000,
        },
        1_000
      )
    ).toBeUndefined();
  });

  it('extracts only well-formed control bearer tokens', () => {
    expect(
      extractCapabilityToken(
        new Request('http://session', {
          headers: { Authorization: 'Bearer cicada_tk_abc-123_xyz' },
        })
      )
    ).toBe('cicada_tk_abc-123_xyz');
    expect(
      extractCapabilityToken(
        new Request('http://session', { headers: { Authorization: 'Basic secret' } })
      )
    ).toBeUndefined();
  });

  it('normalizes control command fields and preserves request-id fallback semantics', () => {
    const lazyFallback = jest.fn(() => 'generated-id');
    expect(
      parseControlCommandPayload(
        { device_id: ' device-1 ', command: ' ping ', request_id: ' req-1 ' },
        lazyFallback
      )
    ).toEqual({ deviceId: 'device-1', command: 'ping', requestId: 'req-1' });
    expect(lazyFallback).not.toHaveBeenCalled();

    expect(parseControlCommandPayload({ request_id: '   ' }, lazyFallback)).toEqual({
      deviceId: '',
      command: '',
      requestId: 'generated-id',
    });
    expect(lazyFallback).toHaveBeenCalledTimes(1);

    expect(parseControlCommandPayload({}, 'fallback')).toEqual({
      deviceId: '',
      command: '',
      requestId: 'fallback',
    });
  });

  it('passes through control command params and rejects non-object params', () => {
    expect(
      parseControlCommandPayload(
        {
          device_id: 'device-1',
          command: 'brightness_set',
          params: { level: 0.8 },
        },
        'fallback'
      )
    ).toEqual({
      deviceId: 'device-1',
      command: 'brightness_set',
      requestId: 'fallback',
      params: { level: 0.8 },
    });
    expect(
      parseControlCommandPayload(
        { device_id: 'device-1', command: 'ping', params: [1, 2] },
        'fallback'
      )
    ).toEqual({ deviceId: 'device-1', command: 'ping', requestId: 'fallback' });
  });

  it('maps control errors without DO state', async () => {
    const response = controlErrorResponse(
      'grant_revoked',
      'Client grant has been revoked.',
      403,
      1_234,
      'req-1',
      'ping'
    );

    expect(response.status).toBe(403);
    expect(await response.json()).toEqual({
      ok: false,
      request_id: 'req-1',
      command: 'ping',
      code: 'grant_revoked',
      error: 'Client grant has been revoked.',
      timestamp: 1_234,
    });
  });

  it('extracts control bearer tokens from raw header strings and request aliases', () => {
    expect(extractControlBearerTokenFromHeader('Bearer cicada_tk_abc_123')).toBe('cicada_tk_abc_123');
    expect(extractControlBearerTokenFromHeader('bearer   cicada_tk_XYZ-9')).toBe('cicada_tk_XYZ-9');
    expect(extractControlBearerTokenFromHeader('Basic secret')).toBeUndefined();
    expect(extractControlBearerTokenFromHeader('')).toBeUndefined();
    expect(extractControlBearerTokenFromHeader(null)).toBeUndefined();
    expect(
      extractControlBearerToken(
        new Request('http://session', { headers: { authorization: 'Bearer cicada_tk_ok' } })
      )
    ).toBe('cicada_tk_ok');
  });

  it('compares grants and grant lists and prunes past 7-day retention window', () => {
    const now = 100 * 86400_000;
    const base = {
      grantId: 'g-1',
      deviceId: 'MAC_0123456789ABCDEF0123456789ABCDEF',
      name: 'iPhone',
      tokenHash: 'hash-1',
      tokenPreview: 'cicada_tk_1...a',
      allowedCommands: ['ping', 'status'],
      expiresAt: now + 60_000,
      createdAt: now - 1000,
      updatedAt: now - 1000,
    };
    const other = { ...base, grantId: 'g-2', tokenHash: 'hash-2' };
    const oldRevoked = {
      ...base,
      grantId: 'g-old',
      revokedAt: now - CLIENT_GRANT_RETENTION_MS - 1,
    };

    expect(clientGrantsEqual(base, { ...base })).toBe(true);
    expect(clientGrantsEqual(base, { ...base, allowedCommands: ['ping'] })).toBe(false);
    expect(clientGrantsEqual(base, { ...base, revokedAt: now })).toBe(false);
    expect(clientGrantListsEqual([base, other], [other, { ...base }])).toBe(true);
    expect(clientGrantListsEqual([base], [base, other])).toBe(false);
    expect(pruneRetainedClientGrants([base, oldRevoked], now)).toEqual([base]);
  });

  it('authorizes control grants with identical precedence to Registry DO', () => {
    const now = 10_000;
    const base = {
      grantId: 'g-active',
      deviceId: 'MAC_0123456789ABCDEF0123456789ABCDEF',
      name: 'iPhone',
      tokenHash: 'hash-1',
      tokenPreview: 'preview',
      allowedCommands: ['ping'],
      expiresAt: now + 60_000,
      createdAt: now - 1000,
      updatedAt: now,
    };

    expect(authorizeControlGrant([], 'hash-1', 'ping', now)).toMatchObject({
      ok: false,
      status: 401,
      code: 'invalid_token',
    });
    expect(
      authorizeControlGrant([{ ...base, revokedAt: now - 1 }], 'hash-1', 'ping', now)
    ).toMatchObject({ ok: false, status: 403, code: 'grant_revoked' });
    expect(
      authorizeControlGrant([{ ...base, expiresAt: now }], 'hash-1', 'ping', now)
    ).toMatchObject({ ok: false, status: 403, code: 'grant_expired' });
    expect(authorizeControlGrant([base], 'hash-1', 'lock', now)).toMatchObject({
      ok: false,
      status: 403,
      code: 'command_not_allowed',
    });
    // Active grant with required command wins over older revoked grant with same tokenHash
    const upgraded = { ...base, grantId: 'g-upgraded', allowedCommands: ['ping', 'status'] };
    const revokedOld = { ...base, grantId: 'g-old', revokedAt: now - 100, updatedAt: now - 100 };
    expect(authorizeControlGrant([revokedOld, upgraded], 'hash-1', 'status', now)).toEqual({
      ok: true,
      grant: upgraded,
    });
  });
});
