import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';

const relayRoot = path.resolve(__dirname, '../..');

describe('diagnostic scripts', () => {
  it.each(['relay-diagnostic.mjs', 'debug-logs.js'])('starts %s and prints help cleanly', script => {
    const result = spawnSync(
      process.execPath,
      [path.join(relayRoot, 'scripts/lib', script), '--help'],
      {
        encoding: 'utf8',
      }
    );

    expect(result.status).toBe(0);
    expect(result.stderr).toBe('');
    expect(result.stdout).toContain('Usage:');
  });

  it('points every package.json script at a file that exists', () => {
    const { scripts } = JSON.parse(readFileSync(path.join(relayRoot, 'package.json'), 'utf8')) as {
      scripts: Record<string, string>;
    };
    const targets = Object.values(scripts).flatMap(command =>
      [...command.matchAll(/\b(?:bun|node|bash)\s+(scripts\/\S+)/g)].map(match => match[1])
    );

    expect(targets.length).toBeGreaterThan(0);
    expect(targets.filter(target => !existsSync(path.join(relayRoot, target)))).toEqual([]);
  });
});
