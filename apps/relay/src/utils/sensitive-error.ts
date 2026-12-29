const SENSITIVE_ASSIGNMENT =
  /\b(authorization|api[_-]?key|password|token|secret|nonce|signature|private[_-]?key|session[_-]?secret|enrollment[_-]?code|x-agent-pairing|pairingApproval)\s*[:=]\s*(?:Bearer\s+)?(?:"[^"]*"|'[^']*'|[^\s,;]+)/gi;
const BEARER_TOKEN_PATTERN = /Bearer\s+[A-Za-z0-9._~+/=-]+/gi;
const CICADA_TOKEN_PATTERN = /cicada_tk_(?![A-Za-z0-9_-]*\.\.\.)[A-Za-z0-9_-]+/g;
const CICADA_ENROLL_PATTERN = /cicada_enroll_[A-Za-z0-9._-]+/g;
const RELAY_SESSION_PATH_PATTERN = /\/relay\/(?!:liveSession\b)[^\s/?#]+/g;

// Fast pre-check covering every pattern above so clean strings skip 5 sequential regex passes.
const MAY_CONTAIN_SENSITIVE_TEXT =
  /authorization|api[_-]?key|password|token|secret|nonce|signature|private[_-]?key|session[_-]?secret|enrollment[_-]?code|x-agent-pairing|pairingapproval|bearer\s|cicada_(?:tk|enroll)_|\/relay\/(?!:liveSession\b)/i;

export function redactSensitiveText(value: string): string {
  if (!MAY_CONTAIN_SENSITIVE_TEXT.test(value)) {
    return value;
  }
  return value
    .replace(SENSITIVE_ASSIGNMENT, '$1=[FILTERED]')
    .replace(BEARER_TOKEN_PATTERN, 'Bearer [FILTERED]')
    .replace(CICADA_TOKEN_PATTERN, 'cicada_tk_[FILTERED]')
    .replace(CICADA_ENROLL_PATTERN, 'cicada_enroll_[FILTERED]')
    .replace(RELAY_SESSION_PATH_PATTERN, '/relay/:liveSession');
}

export function sanitizeError(error: Error): Error {
  const sanitized = new Error(redactSensitiveText(error.message));
  sanitized.name = error.name;
  sanitized.stack = error.stack ? redactSensitiveText(error.stack) : undefined;
  return sanitized;
}
