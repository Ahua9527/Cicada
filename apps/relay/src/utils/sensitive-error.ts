const SENSITIVE_ASSIGNMENT =
  /\b(authorization|api[_-]?key|password|token|secret|nonce|signature|private[_-]?key|session[_-]?secret|enrollment[_-]?code|x-agent-pairing|pairingApproval)\s*[:=]\s*(?:Bearer\s+)?(?:"[^"]*"|'[^']*'|[^\s,;]+)/gi;

export function redactSensitiveText(value: string): string {
  return value
    .replace(SENSITIVE_ASSIGNMENT, '$1=[FILTERED]')
    .replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/gi, 'Bearer [FILTERED]')
    .replace(/cicada_tk_(?![A-Za-z0-9_-]*\.\.\.)[A-Za-z0-9_-]+/g, 'cicada_tk_[FILTERED]')
    .replace(/cicada_enroll_[A-Za-z0-9._-]+/g, 'cicada_enroll_[FILTERED]')
    .replace(/\/relay\/(?!:liveSession\b)[^\s/?#]+/g, '/relay/:liveSession');
}

export function sanitizeError(error: Error): Error {
  const sanitized = new Error(redactSensitiveText(error.message));
  sanitized.name = error.name;
  sanitized.stack = error.stack ? redactSensitiveText(error.stack) : undefined;
  return sanitized;
}
