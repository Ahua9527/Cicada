#!/usr/bin/env node
/**
 * Executable repository invariant checker.
 * Replaces prose rules from AGENTS.md and docs/ with deterministic static checks.
 * Runs cleanly on Node (>=20) or Bun with zero external dependencies.
 */

import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const codeOnly = process.argv.includes('--code-only');
const failures = [];

function fail(check, detail) {
  failures.push(`[${check}] ${detail}`);
}

function trackedFiles() {
  const out = execFileSync('git', ['ls-files', '-z'], {
    cwd: repoRoot,
    encoding: 'utf8',
    maxBuffer: 16 * 1024 * 1024,
  });
  return out.split('\0').filter(Boolean);
}

const files = trackedFiles();

// 1. Forbidden tracked secrets, runtime state, and build artifacts
const forbiddenPatterns = [
  /(^|\/)\.env(\..+)?$/,
  /(^|\/)\.dev\.vars$/,
  /(^|\/)\.mcp\.json$/,
  /(^|\/)\.wrangler\//,
  /(^|\/)\.cicada\//,
  /(^|\/)coverage\//,
  /\.tsbuildinfo$/,
  /^apps\/agent\/swift\/\.build\//,
  /^apps\/agent\/native\/sentinel-app\/\.build\//,
];
const allowedEnvExamples = new Set([
  '.env.example',
  'apps/relay/.env.example',
  'apps/relay/.dev.vars.example',
]);

for (const file of files) {
  if (allowedEnvExamples.has(file)) {
    continue;
  }
  if (forbiddenPatterns.some((pattern) => pattern.test(file))) {
    fail('no-forbidden-files', `Forbidden secret/runtime/build file is tracked: ${file}`);
  }
}

// 2. Relay test naming convention (*.test.ts or *.spec.ts under apps/relay/test/)
for (const file of files) {
  if (!file.startsWith('apps/relay/test/') || !file.endsWith('.ts')) {
    continue;
  }
  if (file === 'apps/relay/test/setup.ts' || file.includes('/fixtures/') || file.includes('/helpers/')) {
    continue;
  }
  if (!file.endsWith('.test.ts') && !file.endsWith('.spec.ts')) {
    fail('relay-test-naming', `Relay test file must end with .test.ts or .spec.ts: ${file}`);
  }
}

// 3. LF line endings for code & config files
const lfExtensions = new Set(['.ts', '.js', '.mjs', '.cjs', '.json', '.yml', '.yaml', '.toml', '.swift', '.sh']);
for (const file of files) {
  if (!lfExtensions.has(path.extname(file))) {
    continue;
  }
  const fullPath = path.join(repoRoot, file);
  if (!existsSync(fullPath)) {
    continue;
  }
  const content = readFileSync(fullPath, 'utf8');
  if (content.includes('\r\n')) {
    fail('lf-line-endings', `File contains CRLF line endings: ${file}`);
  }
}

// 4. Cross-language command contract parity (TS commands.ts <-> constants/commands.ts <-> JSON <-> COMMANDS.md <-> Swift RemoteCommand)
function parseStringArray(source, constName) {
  const match = source.match(new RegExp(`export const ${constName}\\s*=\\s*\\[([\\s\\S]*?)\\]\\s*as const`));
  if (!match) {
    fail('command-contract', `Could not parse ${constName} in packages/shared/src/protocol/commands.ts`);
    return [];
  }
  return [...match[1].matchAll(/'([a-z0-9_]+)'/g)].map((m) => m[1]);
}

function parseCommandDescriptions(source) {
  const match = source.match(/export const COMMAND_DESCRIPTIONS[\s\S]*?=\s*\{([\s\S]*?)\}\s*as const/);
  if (!match) {
    fail('command-contract', 'Could not parse COMMAND_DESCRIPTIONS in packages/shared/src/constants/commands.ts');
    return {};
  }
  const map = {};
  for (const m of match[1].matchAll(/^\s*([a-z0-9_]+)\s*:\s*'([^']+)'/gm)) {
    map[m[1]] = m[2];
  }
  return map;
}

function parseCommandCategories(source) {
  const match = source.match(/export const COMMAND_CATEGORIES[\s\S]*?=\s*\{([\s\S]*?)\}\s*as const/);
  if (!match) {
    fail('command-contract', 'Could not parse COMMAND_CATEGORIES in packages/shared/src/constants/commands.ts');
    return [];
  }
  return [...match[1].matchAll(/'([a-z0-9_]+)'/g)].map((m) => m[1]);
}

function parseSwiftRemoteCommands(source) {
  const enumMatch = source.match(/public enum RemoteCommand\s*:\s*String,\s*CaseIterable\s*\{([\s\S]*?)\}/);
  if (!enumMatch) {
    fail('command-contract', 'Could not parse RemoteCommand enum in apps/agent/swift/Sources/CicadaCore/Models.swift');
    return { commands: [], highRisk: [] };
  }
  const caseMap = new Map();
  const commands = [];
  for (const line of enumMatch[1].split('\n')) {
    const m = line.match(/^\s*case\s+([A-Za-z0-9_]+)(?:\s*=\s*"([a-z0-9_]+)")?/);
    if (m) {
      const swiftName = m[1];
      const rawValue = m[2] ?? swiftName;
      caseMap.set(swiftName, rawValue);
      commands.push(rawValue);
    }
  }
  const riskMatch = source.match(/var isHighRisk\s*:\s*Bool\s*\{[\s\S]*?case\s+([\s\S]*?):\s*\n\s*return true/);
  const highRisk = [];
  if (riskMatch) {
    for (const m of riskMatch[1].matchAll(/\.([A-Za-z0-9_]+)/g)) {
      const raw = caseMap.get(m[1]);
      if (raw) {
        highRisk.push(raw);
      } else {
        fail('command-contract', `Unknown RemoteCommand case in isHighRisk: .${m[1]}`);
      }
    }
  } else {
    fail('command-contract', 'Could not parse RemoteCommand.isHighRisk in Models.swift');
  }
  return { commands, highRisk };
}

function parseCommandsMarkdownTable(source) {
  const startMarker = '<!-- commands:begin -->';
  const endMarker = '<!-- commands:end -->';
  const start = source.indexOf(startMarker);
  const end = source.indexOf(endMarker);
  if (start === -1 || end === -1 || end < start) {
    fail('command-contract', 'COMMANDS.md missing ordered commands:begin/end markers');
    return { commands: [], highRisk: [] };
  }
  const block = source.slice(start, end);
  const commands = [];
  const highRisk = [];
  for (const m of block.matchAll(/^\|\s*`([a-z0-9_]+)`\s*\|\s*([^|]+?)\s*\|\s*([^|]*?)\s*\|$/gm)) {
    commands.push(m[1]);
    if (m[3].trim() === '高风险') {
      highRisk.push(m[1]);
    }
  }
  return { commands, highRisk };
}

const tsCommandsSrc = readFileSync(path.join(repoRoot, 'packages/shared/src/protocol/commands.ts'), 'utf8');
const tsDescSrc = readFileSync(path.join(repoRoot, 'packages/shared/src/constants/commands.ts'), 'utf8');
const contractJson = JSON.parse(readFileSync(path.join(repoRoot, 'packages/shared/protocol/command-contract.json'), 'utf8'));
const commandsMd = readFileSync(path.join(repoRoot, 'packages/shared/COMMANDS.md'), 'utf8');
const swiftModelsSrc = readFileSync(path.join(repoRoot, 'apps/agent/swift/Sources/CicadaCore/Models.swift'), 'utf8');

const tsCommands = parseStringArray(tsCommandsSrc, 'COMMANDS');
const tsHighRisk = parseStringArray(tsCommandsSrc, 'HIGH_RISK_COMMANDS');
const tsDescs = parseCommandDescriptions(tsDescSrc);
const tsCategories = parseCommandCategories(tsDescSrc);
const swiftParsed = parseSwiftRemoteCommands(swiftModelsSrc);
const mdParsed = parseCommandsMarkdownTable(commandsMd);

function assertListEqual(label, actual, expected) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    fail('command-contract', `${label} drifted from packages/shared/src/protocol/commands.ts`);
  }
}

assertListEqual('COMMAND_DESCRIPTIONS keys', Object.keys(tsDescs), tsCommands);
assertListEqual(
  'COMMAND_CATEGORIES members (sorted)',
  [...new Set(tsCategories)].sort(),
  [...tsCommands].sort()
);
if (tsCategories.length !== new Set(tsCategories).size) {
  fail('command-contract', 'COMMAND_CATEGORIES contains duplicate commands');
}
assertListEqual('command-contract.json commands', contractJson.commands, tsCommands);
assertListEqual('command-contract.json high_risk_commands', contractJson.high_risk_commands, tsHighRisk);
assertListEqual('COMMANDS.md table commands', mdParsed.commands, tsCommands);
assertListEqual('COMMANDS.md table high-risk flags', mdParsed.highRisk, tsHighRisk);
assertListEqual('Swift RemoteCommand.allCases', swiftParsed.commands, tsCommands);
assertListEqual('Swift RemoteCommand.isHighRisk', swiftParsed.highRisk, tsHighRisk);

// 5. No bare `bun test` or `bun build` bypassing workspace scripts in CI or root package.json
const ciFiles = files.filter((f) => f === 'package.json' || f.startsWith('.github/workflows/'));
for (const file of ciFiles) {
  const text = readFileSync(path.join(repoRoot, file), 'utf8');
  if (/\bbun\s+(?:test|build)\b/.test(text)) {
    fail('bun-script-wrapper', `Use "bun run <script>" instead of bare "bun test"/"bun build" in ${file}`);
  }
}

// 6. Markdown link integrity across all tracked docs & path integrity for agent docs
const markdownDocs = codeOnly ? [] : files.filter((f) => f.endsWith('.md'));
const agentDocSet = new Set(files.filter((f) => f === 'AGENTS.md' || f === 'docs/architecture.md' || f.startsWith('docs/agents/')));
for (const file of markdownDocs) {
  const fullPath = path.join(repoRoot, file);
  if (!existsSync(fullPath)) {
    continue;
  }
  const text = readFileSync(fullPath, 'utf8');
  const dir = path.dirname(fullPath);

  for (const m of text.matchAll(/\[[^\]]+\]\(([^)#]+)(?:#[^)]*)?\)/g)) {
    const target = m[1].trim();
    if (/^(https?:|mailto:|#)/.test(target)) {
      continue;
    }
    if (!existsSync(path.resolve(dir, target))) {
      fail('doc-link-integrity', `${file}: broken markdown link "${target}"`);
    }
  }

  if (agentDocSet.has(file)) {
    for (const m of text.matchAll(/`((?:docs|apps|packages|tools|scripts)\/[A-Za-z0-9._/-]+)`/g)) {
      const ref = m[1].replace(/\/$/, '');
      if (ref.includes('*') || ref.includes('<') || ref.includes(':')) {
        continue;
      }
      if (!existsSync(path.join(repoRoot, ref))) {
        fail('doc-path-integrity', `${file}: referenced path does not exist: ${m[1]}`);
      }
    }
  }
}

if (failures.length > 0) {
  console.error(`Repository invariant check failed (${failures.length}):`);
  for (const item of failures) {
    console.error(`  - ${item}`);
  }
  process.exit(1);
}

console.log(
  `repo invariants ok (${files.length} tracked files, ${tsCommands.length} commands synced across TS/JSON/MD/Swift, ${markdownDocs.length} markdown docs checked)`
);
