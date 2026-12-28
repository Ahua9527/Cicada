#!/usr/bin/env node
/**
 * Cicada Relay v2 Diagnostic & Smoke CLI
 *
 * Targets the current v2 contract:
 *   - GET  /health
 *   - GET  /status
 *   - GET  /devices (requires CICADA_ADMIN_TOKEN)
 *   - POST /v1/control/command (requires DEVICE_ID + CICADA_TOKEN)
 *   - POST /mcp (initialize, tools/list, optional device.list / device.status)
 *
 * Usage:
 *   RELAY_URL=https://relay.example.com bun scripts/lib/relay-diagnostic.mjs [health|mcp|control|all] [--json]
 */

import WebSocket from 'ws';

const args = process.argv.slice(2);
const command = args.find(arg => !arg.startsWith('-')) ?? 'help';
const jsonOutput = args.includes('--json');

const RELAY_URL = (process.env.RELAY_URL ?? process.env.CICADA_RELAY_URL ?? '').trim().replace(/\/+$/, '');
const ADMIN_TOKEN = (process.env.CICADA_ADMIN_TOKEN ?? '').trim();
const CLIENT_TOKEN = (process.env.CICADA_TOKEN ?? '').trim();
const DEVICE_ID = (process.env.DEVICE_ID ?? '').trim().toUpperCase();

function printHelp() {
  console.log(`Cicada Relay v2 Diagnostic CLI

Usage:
  RELAY_URL=https://relay.example.com bun scripts/lib/relay-diagnostic.mjs <command> [--json]

Commands:
  health      Check GET /health and GET /status (plus GET /devices if CICADA_ADMIN_TOKEN is set)
  mcp         Check OPTIONS /mcp, initialize, tools/list (plus device.list if CICADA_TOKEN is set)
  control     Send ping via POST /v1/control/command (requires DEVICE_ID + CICADA_TOKEN)
  ws-check    Verify unauthenticated WebSocket upgrade is rejected fail-closed
  all         Run all applicable checks for the configured environment variables
  help        Show this help

Environment variables:
  RELAY_URL            Relay base URL (required for live checks, e.g. http://localhost:8787)
  CICADA_ADMIN_TOKEN   Optional admin Bearer token for /devices and /status?device_id=...
  CICADA_TOKEN         Optional client capability token (cicada_tk_*) for /v1/control/command and /mcp
  DEVICE_ID            Optional device ID (MAC_<32 hex>) for control checks
`);
}

async function timedFetch(url, init = {}) {
  const started = Date.now();
  const response = await fetch(url, init);
  const latencyMs = Date.now() - started;
  const text = await response.text();
  let json = null;
  try {
    json = text ? JSON.parse(text) : null;
  } catch {
    json = null;
  }
  return { status: response.status, ok: response.ok, headers: response.headers, text, json, latencyMs };
}

async function checkHealth() {
  const results = [];
  const health = await timedFetch(`${RELAY_URL}/health`);
  results.push({
    check: 'GET /health',
    ok: health.status === 200 && health.json?.ok === true,
    status: health.status,
    latencyMs: health.latencyMs,
  });

  const status = await timedFetch(`${RELAY_URL}/status`);
  results.push({
    check: 'GET /status',
    ok: status.status === 200 && status.json?.ok === true,
    status: status.status,
    latencyMs: status.latencyMs,
  });

  if (ADMIN_TOKEN) {
    const devices = await timedFetch(`${RELAY_URL}/devices`, {
      headers: { Authorization: `Bearer ${ADMIN_TOKEN}` },
    });
    results.push({
      check: 'GET /devices (admin)',
      ok: devices.status === 200 && Array.isArray(devices.json?.devices),
      status: devices.status,
      latencyMs: devices.latencyMs,
      detail: Array.isArray(devices.json?.devices) ? `${devices.json.devices.length} device(s)` : undefined,
    });
  }
  return results;
}

async function checkMcp() {
  const results = [];
  const optionsRes = await timedFetch(`${RELAY_URL}/mcp`, { method: 'OPTIONS' });
  results.push({
    check: 'OPTIONS /mcp',
    ok: (optionsRes.status === 204 || optionsRes.status === 200) && optionsRes.headers.has('mcp-protocol-version'),
    status: optionsRes.status,
    latencyMs: optionsRes.latencyMs,
  });

  const initRes = await timedFetch(`${RELAY_URL}/mcp`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'initialize', params: {} }),
  });
  results.push({
    check: 'POST /mcp initialize',
    ok: initRes.status === 200 && Boolean(initRes.json?.result?.protocolVersion),
    status: initRes.status,
    latencyMs: initRes.latencyMs,
  });

  const listRes = await timedFetch(`${RELAY_URL}/mcp`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 2, method: 'tools/list', params: {} }),
  });
  const toolCount = Array.isArray(listRes.json?.result?.tools) ? listRes.json.result.tools.length : 0;
  results.push({
    check: 'POST /mcp tools/list',
    ok: listRes.status === 200 && toolCount === 6,
    status: listRes.status,
    latencyMs: listRes.latencyMs,
    detail: `${toolCount} tool(s)`,
  });

  if (CLIENT_TOKEN) {
    const devicesRes = await timedFetch(`${RELAY_URL}/mcp`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${CLIENT_TOKEN}`,
      },
      body: JSON.stringify({
        jsonrpc: '2.0',
        id: 3,
        method: 'tools/call',
        params: { name: 'device.list', arguments: {} },
      }),
    });
    results.push({
      check: 'POST /mcp device.list',
      ok: devicesRes.status === 200 && devicesRes.json?.result?.isError === false,
      status: devicesRes.status,
      latencyMs: devicesRes.latencyMs,
    });
  }
  return results;
}

async function checkControl() {
  if (!CLIENT_TOKEN || !DEVICE_ID) {
    return [
      {
        check: 'POST /v1/control/command (ping)',
        ok: false,
        status: 0,
        latencyMs: 0,
        detail: 'Skipped: set DEVICE_ID and CICADA_TOKEN to test live command dispatch',
      },
    ];
  }
  const res = await timedFetch(`${RELAY_URL}/v1/control/command`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${CLIENT_TOKEN}`,
    },
    body: JSON.stringify({
      device_id: DEVICE_ID,
      command: 'ping',
      request_id: `diag-${Date.now()}`,
    }),
  });
  return [
    {
      check: 'POST /v1/control/command (ping)',
      ok: res.status === 200 && res.json?.ok === true,
      status: res.status,
      latencyMs: res.latencyMs,
      detail: res.json?.code ?? res.json?.message,
    },
  ];
}

async function checkWebSocketFailClosed() {
  const wsUrl = `${RELAY_URL.replace(/^http/, 'ws')}/relay/diag-probe`;
  const started = Date.now();
  return await new Promise(resolve => {
    const ws = new WebSocket(wsUrl);
    let settled = false;
    const finish = (ok, status, detail) => {
      if (settled) return;
      settled = true;
      resolve([{ check: 'WS /relay/diag-probe (fail-closed)', ok, status, latencyMs: Date.now() - started, detail }]);
    };
    ws.on('unexpected-response', (_req, res) => {
      const status = res.statusCode ?? 0;
      finish(status >= 400 && status < 500, status, `rejected with HTTP ${status}`);
      ws.terminate();
    });
    ws.on('open', () => {
      ws.close();
      finish(false, 101, 'Unexpectedly accepted unsigned WebSocket without headers');
    });
    ws.on('error', err => {
      finish(false, 0, err.message);
    });
  });
}

async function main() {
  if (command === 'help' || command === '--help' || command === '-h') {
    printHelp();
    process.exit(0);
  }

  if (!RELAY_URL) {
    console.error('Error: RELAY_URL is required (e.g. RELAY_URL=http://localhost:8787).');
    process.exit(1);
  }

  let results = [];
  if (command === 'health') {
    results = await checkHealth();
  } else if (command === 'mcp') {
    results = await checkMcp();
  } else if (command === 'control') {
    results = await checkControl();
  } else if (command === 'ws-check') {
    results = await checkWebSocketFailClosed();
  } else if (command === 'all') {
    results = [
      ...(await checkHealth()),
      ...(await checkMcp()),
      ...(await checkWebSocketFailClosed()),
      ...(CLIENT_TOKEN && DEVICE_ID ? await checkControl() : []),
    ];
  } else {
    console.error(`Unknown command: ${command}`);
    printHelp();
    process.exit(1);
  }

  const allOk = results.every(item => item.ok);
  if (jsonOutput) {
    console.log(JSON.stringify({ ok: allOk, relayUrl: RELAY_URL, results }, null, 2));
  } else {
    for (const item of results) {
      const icon = item.ok ? 'PASS' : 'FAIL';
      const extra = item.detail ? ` (${item.detail})` : '';
      console.log(`[${icon}] ${item.check} — HTTP ${item.status} in ${item.latencyMs}ms${extra}`);
    }
  }
  process.exit(allOk ? 0 : 1);
}

main().catch(error => {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
});
