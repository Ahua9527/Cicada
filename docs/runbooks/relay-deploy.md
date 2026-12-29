# Relay Deploy Runbook

## Preflight

From the monorepo root:

```bash
bun run protocol:check
bun run check:invariants
bun run build:relay
bun run lint:relay
bun run test:relay
bun run --cwd apps/relay test:coverage
bun run deploy:relay:dry-run
```

Agent validation:

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run lint:agent
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run test:agent
```

`bun run build:agent` produces the release CLI, daemon, and SleepHold artifacts, then embeds
them in the release `Cicada.app` under `Contents/Helpers`. It does not install into
`~/.cicada/bin` or replace `/Applications/Cicada.app`.

## Deploy

Cloudflare supports Wrangler on Node only. Confirm Node 24 is installed (`node --version`) before
running the commands below; without Node, `bun run` silently runs Wrangler on Bun instead.

Upload a version without moving production traffic:

```bash
bun run --cwd apps/relay wrangler versions upload
bun run --cwd apps/relay wrangler versions list
```

Record the new version ID and the currently active version ID. Where gradual deployments are
available, deploy the new version with a small percentage first and increase it only after the
smoke checks and observability checks pass. Otherwise, use `wrangler deploy` and keep the previous
version ID ready for immediate rollback.

```bash
bun run --cwd apps/relay wrangler deploy
bun run --cwd apps/relay wrangler deployments list
```

Never deploy from a dirty worktree. Production deployment requires an explicit operator decision;
the validation commands in this runbook do not authorize one.

## Enrolling a new Mac

Deploy the Relay before upgrading the Mac agent. The checked-in Wrangler configuration sets
`CICADA_PAIRED_ENROLLMENT = "true"`. This opens registration of new IDs to anyone who can sign
a pairing statement with their own Mac key. Relay cannot verify a phone independently. For a
private deployment, turn this off before deployment and use the [managed CLI flow](../../apps/relay/README.md#enrollment-codes).

1. Confirm a QR or numeric pairing on the Mac. With no address saved, the Mac stays local.
2. Save the HTTPS address in **Cicada.app → 设置 → 连接**. The Mac connects when it has both
   the address and an active pairing, even if the address was saved first or the daemon restarted.
3. Refresh an already paired iPhone on the same network once. Check that the address appears
   automatically, then verify a remote status request. Clearing the address on the Mac disables
   Relay and clears the iPhone's saved endpoint at the next direct refresh.

The administrator secret only controls management endpoints. A new registration binds the key
without creating any command grants. The agent synchronizes those separately after connecting.
See [Agent Registration](../../packages/shared/COMMANDS.md#agent-registration) for the wire format.

For MCP clients (e.g. Claude Code / Cursor), create an MCP capability grant on each Mac (pass
`--token <same_cicada_tk>` on additional Macs to manage multiple Macs from one MCP config):

```bash
cicada grant create --mcp --name "Claude MCP"
```

## Administrator device recovery

`CICADA_ADMIN_TOKEN` is an optional administrator **secret**. It is required by
`POST /v1/admin/enrollment-codes`, `POST /v1/admin/device-reset`, `GET /devices`, and
`GET /status?device_id=...`; without it these endpoints return 404. `POST /v1/admin/device-reset`
clears a device's identity binding. A new installation with a fresh ID needs no reset.

Run from the monorepo root and enter the secret at Wrangler's interactive prompt;
never put it in `wrangler.toml` or `.dev.vars.example`:

```bash
bun run --cwd apps/relay wrangler secret put CICADA_ADMIN_TOKEN
```

To rotate the token, run the same command with a new value and update the
administrator's Bearer credential. To delete the secret and disable these endpoints:

```bash
bun run --cwd apps/relay wrangler secret delete CICADA_ADMIN_TOKEN
```

Reset only if you must reuse a device ID with a different key. In open enrollment anyone who
knows the released ID can claim it, including the old agent. Use a new ID when possible.

Use placeholder values only in saved examples; replace the token and device ID
for the actual request:

```bash
curl -X POST 'https://relay.example.com/v1/admin/device-reset' \
  -H 'Authorization: Bearer <ADMIN_TOKEN>' \
  -H 'Content-Type: application/json' \
  --data '{"device_id":"MAC_0123456789ABCDEF0123456789ABCDEF"}'
```

Expected success response:

```json
{"ok":true,"deviceId":"MAC_0123456789ABCDEF0123456789ABCDEF","existed":true}
```

`existed` indicates whether a registry entry was removed (false means none
existed). With the secret configured, a missing or incorrect Bearer token returns
401; malformed JSON or an invalid `device_id` returns 400. A valid device ID is
`MAC_` followed by 32 hexadecimal characters. Re-enroll the Mac, then verify its status with
the administrator token.

## Smoke

1. Start `wrangler dev` or a preview deployment.
2. Start a Swift agent with an address. Check that it waits for pairing, then approve the phone
   and verify the WebSocket upgrade on `GET /relay/:liveSession`. With an existing pairing,
   restarting the agent should reconnect without user input.
3. Confirm `/devices` shows one online device and `/status?device_id=MAC_...` matches it. Both
   need the administrator token:

```bash
curl 'https://relay.example.com/devices' -H 'Authorization: Bearer <ADMIN_TOKEN>'
curl 'https://relay.example.com/status?device_id=MAC_...' -H 'Authorization: Bearer <ADMIN_TOKEN>'
```

   Without the header they return 401; when `CICADA_ADMIN_TOKEN` is not set they return 404.
4. For a separate HTTP smoke client, create a dedicated grant on the Mac:

```bash
cicada grant create --name Smoke --commands ping,status --ttl 30d
```

5. Send a smoke command to the unified control endpoint:

```text
POST https://relay.example.com/v1/control/command
Authorization: Bearer cicada_tk_<token>
Content-Type: application/json
{"device_id":"MAC_...","command":"ping","request_id":"smoke-ping"}
```

6. Confirm the caller receives `ok:true`, `success:true`, and `message:"pong"`.
7. Revoke the token with `cicada grant revoke <grantId>` and confirm the same request returns `grant_revoked`.
8. Stop the agent and confirm the request returns `agent_unavailable`; commands must not be queued.

9. Verify Streamable HTTP MCP gateway (`initialize`, `tools/list`, and `device.list` with a valid
   `cicada_tk_*` token):

```bash
curl -X POST 'https://relay.example.com/mcp' \
  -H 'Content-Type: application/json' \
  --data '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}'

curl -X POST 'https://relay.example.com/mcp' \
  -H 'Content-Type: application/json' \
  -H 'Authorization: Bearer cicada_tk_<token>' \
  --data '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"device.list","arguments":{}}}'
```

10. Send a request with a caller-supplied `X-Request-ID`. Confirm the response and structured
    completion log use the same ID. Do not deliberately generate a production 5xx.

## Log and alert checks

Follow [Relay Observability Runbook](relay-observability.md). Confirm normal request completion,
WebSocket upgrade outcome, Durable Object operation, and request-ID correlation are visible. Verify
that no Authorization value, session secret, nonce, signature, token hash, or complete control
payload appears in sampled logs.

## Rollback

Rollback is a production action and requires operator approval. Identify the last known-good
version before running:

```bash
bun run --cwd apps/relay wrangler deployments list
bun run --cwd apps/relay wrangler versions list
bun run --cwd apps/relay wrangler rollback <LAST_KNOWN_GOOD_VERSION_ID>
```

Repeat the smoke and log checks after rollback. Current Relay releases preserve the Durable Object
class name, binding, storage keys, and serialized schema, so they require no reverse data migration.
If a future release changes Durable Object storage, stop here and follow its dedicated migration
and dual-read rollback plan instead of using an unconditional Worker rollback.

Paired enrollment uses the existing device registry. Rolling back to a code-only Worker keeps
existing bindings and v1 reconnects, but new self-registrations will receive HTTP 401.

## Agent and DMG rollback

Relay-only changes do not require a DMG rebuild. For a Native change, rebuild the app, verify bundled
helpers and code signatures, verify the DMG, and retain the prior signed DMG. Roll back by restoring
the prior signed app/DMG and restarting the existing launchd service; do not mix an agent rollback
with a Relay schema change. Re-run agent status, IPC, reconnect, and command smoke checks.

## Exercise record

For each release or rollback exercise, record commit, Worker version IDs, operator, timestamps,
smoke results, alert delivery result, and Durable Object compatibility conclusion. A dry-run or a
written command is not evidence that a production rollback exercise occurred.

## Protocol Checks

- Agent registrations fail closed when the registry rejects the pairing statement, enrollment code, identity binding, signature, timestamp, or nonce.
- `grant_update` publishes only token hash/preview, never the full token.
- Logs must not contain Authorization, `cicada_tk_` tokens, enrollment codes, token hashes, nonces, signatures, or command payloads.
