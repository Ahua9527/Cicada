#!/usr/bin/env node
/**
 * CicadaRelay Log Monitor & Analyzer
 *
 * Parses Cloudflare `wrangler tail --format json` TailEvents (including multi-line chunks)
 * and Relay structured JSON logs (`level`, `request_id`, `message`, `context`, `error`).
 *
 * Usage:
 *   bun scripts/lib/debug-logs.js monitor [--level info|warn|error|debug] [--request-id <id>]
 *   bun scripts/lib/debug-logs.js analyze <logfile> [--level <level>] [--request-id <id>]
 */

import { spawn } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';

const COLORS = {
  reset: '\x1b[0m',
  bright: '\x1b[1m',
  dim: '\x1b[2m',
  gray: '\x1b[90m',
  red: '\x1b[31m',
  green: '\x1b[32m',
  yellow: '\x1b[33m',
  blue: '\x1b[34m',
  cyan: '\x1b[36m',
  white: '\x1b[37m',
};

const LEVEL_COLORS = {
  debug: COLORS.gray,
  info: COLORS.green,
  warn: COLORS.yellow,
  error: COLORS.red,
};

function colorize(text, colorKey) {
  return `${COLORS[colorKey] ?? ''}${text}${COLORS.reset}`;
}

function parseFlags(argv) {
  const filters = { level: null, requestId: null };
  const positional = [];
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--level' && argv[i + 1]) {
      filters.level = argv[++i].toLowerCase();
    } else if (arg === '--request-id' && argv[i + 1]) {
      filters.requestId = argv[++i];
    } else {
      positional.push(arg);
    }
  }
  return { positional, filters };
}

function normalizeEntry(raw) {
  if (!raw || typeof raw !== 'object') {
    return null;
  }
  const level = String(raw.level ?? 'info').toLowerCase();
  const requestId = raw.request_id ?? raw.requestId ?? null;
  const timestamp = raw.timestamp ?? new Date().toISOString();
  const message = typeof raw.message === 'string' ? raw.message : JSON.stringify(raw);
  return {
    level,
    requestId,
    timestamp,
    message,
    context: raw.context ?? null,
    error: raw.error ?? null,
    tags: Array.isArray(raw.tags) ? raw.tags : [],
  };
}

function extractEntriesFromPayload(payload) {
  if (!payload || typeof payload !== 'object') {
    return [];
  }
  // Cloudflare Workers `wrangler tail --format json` TailEvent envelope
  if (Array.isArray(payload.logs) || Array.isArray(payload.exceptions)) {
    const entries = [];
    for (const item of payload.logs ?? []) {
      const parts = Array.isArray(item.message) ? item.message : [item.message];
      for (const part of parts) {
        if (typeof part === 'string') {
          try {
            const parsed = JSON.parse(part);
            const normalized = normalizeEntry(parsed);
            if (normalized) {
              entries.push(normalized);
              continue;
            }
          } catch {
            // plain string log line
          }
          entries.push({
            level: String(item.level ?? 'info').toLowerCase(),
            requestId: null,
            timestamp: item.timestamp ? new Date(item.timestamp).toISOString() : new Date().toISOString(),
            message: part,
            context: null,
            error: null,
            tags: [],
          });
        } else if (part && typeof part === 'object') {
          const normalized = normalizeEntry(part);
          if (normalized) entries.push(normalized);
        }
      }
    }
    for (const ex of payload.exceptions ?? []) {
      entries.push({
        level: 'error',
        requestId: null,
        timestamp: ex.timestamp ? new Date(ex.timestamp).toISOString() : new Date().toISOString(),
        message: `${ex.name ?? 'Error'}: ${ex.message ?? 'Unhandled Worker exception'}`,
        context: null,
        error: null,
        tags: ['exception'],
      });
    }
    return entries;
  }

  const single = normalizeEntry(payload);
  return single ? [single] : [];
}

function matchesFilters(entry, filters) {
  if (filters.level && entry.level !== filters.level) {
    return false;
  }
  if (filters.requestId && entry.requestId !== filters.requestId) {
    return false;
  }
  return true;
}

function renderEntry(entry) {
  const lvlColor = LEVEL_COLORS[entry.level] ?? COLORS.white;
  const reqTag = entry.requestId ? ` ${COLORS.cyan}[${entry.requestId}]${COLORS.reset}` : '';
  console.log(
    `${COLORS.dim}${entry.timestamp}${COLORS.reset} ${lvlColor}${entry.level.toUpperCase().padEnd(5)}${COLORS.reset}${reqTag} ${entry.message}`
  );
  if (entry.context && Object.keys(entry.context).length > 0) {
    console.log(`${COLORS.dim}  context: ${JSON.stringify(entry.context)}${COLORS.reset}`);
  }
  if (entry.error?.message) {
    console.log(`${COLORS.red}  error: ${entry.error.message}${COLORS.reset}`);
  }
}

function parseBufferedStream(stream, onEntries) {
  let buffer = '';
  const rl = readline.createInterface({ input: stream, crlfDelay: Infinity });
  rl.on('line', line => {
    const trimmed = line.trim();
    if (!trimmed) return;
    const candidate = buffer ? `${buffer}\n${trimmed}` : trimmed;
    try {
      const parsed = JSON.parse(candidate);
      buffer = '';
      onEntries(extractEntriesFromPayload(parsed));
    } catch {
      // Multi-line pretty JSON object accumulation (cap buffer to avoid unbounded growth)
      if (candidate.startsWith('{') && candidate.length < 256 * 1024) {
        buffer = candidate;
      } else {
        buffer = '';
        onEntries([
          {
            level: 'info',
            requestId: null,
            timestamp: new Date().toISOString(),
            message: trimmed,
            context: null,
            error: null,
            tags: [],
          },
        ]);
      }
    }
  });
}

function startMonitor(filters) {
  console.log(colorize('Starting wrangler tail --format json ... (Ctrl+C to stop)', 'cyan'));
  const relayDir = path.resolve(path.dirname(new URL(import.meta.url).pathname), '../..');
  const child = spawn('bun', ['run', 'wrangler', 'tail', '--format', 'json'], {
    cwd: relayDir,
    stdio: ['ignore', 'pipe', 'pipe'],
  });

  const stats = { total: 0, byLevel: {} };
  parseBufferedStream(child.stdout, entries => {
    for (const entry of entries) {
      if (!matchesFilters(entry, filters)) continue;
      stats.total += 1;
      stats.byLevel[entry.level] = (stats.byLevel[entry.level] ?? 0) + 1;
      renderEntry(entry);
    }
  });

  child.stderr.on('data', chunk => {
    const text = chunk.toString().trim();
    if (text) {
      console.error(colorize(`[wrangler] ${text}`, 'yellow'));
    }
  });

  process.on('SIGINT', () => {
    child.kill('SIGTERM');
    console.log(colorize(`\nStopped. Matched ${stats.total} log event(s): ${JSON.stringify(stats.byLevel)}`, 'cyan'));
    process.exit(0);
  });

  child.on('exit', code => {
    process.exit(code ?? 0);
  });
}

function analyzeFile(filePath, filters) {
  if (!filePath || !fs.existsSync(filePath)) {
    console.error(colorize(`Log file not found: ${filePath ?? '(none)'}`, 'red'));
    process.exit(1);
  }
  const stats = { total: 0, byLevel: {} };
  const stream = fs.createReadStream(filePath, 'utf8');
  parseBufferedStream(stream, entries => {
    for (const entry of entries) {
      if (!matchesFilters(entry, filters)) continue;
      stats.total += 1;
      stats.byLevel[entry.level] = (stats.byLevel[entry.level] ?? 0) + 1;
      renderEntry(entry);
    }
  });
  stream.on('close', () => {
    console.log(colorize(`\nSummary: ${stats.total} event(s) — ${JSON.stringify(stats.byLevel)}`, 'cyan'));
  });
}

function showHelp() {
  console.log(`CicadaRelay Log Monitor & Analyzer

Usage:
  bun scripts/lib/debug-logs.js monitor [--level debug|info|warn|error] [--request-id <id>]
  bun scripts/lib/debug-logs.js analyze <logfile> [--level debug|info|warn|error] [--request-id <id>]
`);
}

const { positional, filters } = parseFlags(process.argv.slice(2));
const cmd = positional[0] ?? 'help';

if (cmd === 'monitor') {
  startMonitor(filters);
} else if (cmd === 'analyze') {
  analyzeFile(positional[1], filters);
} else if (cmd === 'help' || cmd === '--help' || cmd === '-h') {
  showHelp();
} else {
  console.error(colorize(`Unknown command: ${cmd}`, 'red'));
  showHelp();
  process.exit(1);
}
