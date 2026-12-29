# CicadaRelay

Cloudflare Worker + Durable Objects relay for Cicada Mac agent sessions, the
unified Control HTTP gateway (`POST /v1/control/command`), and the Streamable
HTTP MCP gateway (`POST /mcp`).

Relay is a self-hosted control plane without a separate WebSocket controller
role. Each Mac agent keeps an outbound WebSocket connection open. iOS clients
and MCP clients call Relay over HTTPS with scoped capability tokens
(`cicada_tk_*`). Relay validates tokens, scopes, deadlines, and `device_id`
bindings before forwarding commands; this path is intentionally not E2EE.

## Runtime

- Worker entry: `src/index.ts`
- Agent WebSocket route: `GET /relay/:liveSession`
- Control command route: `POST /v1/control/command`
- MCP gateway route: `POST /mcp`
- Status routes: `GET /status` and `GET /health` (public); `GET /status?device_id=...` and
  `GET /devices` (administrator token)
- Admin routes: `POST /v1/admin/enrollment-codes`, `POST /v1/admin/device-reset`
  (administrator token)
- Durable Object binding: `CICADA_SESSIONS`
- Registry DO name: `__cicada_device_registry__`

The same Durable Object class backs per-device rooms (keyed by normalized
`deviceId`, replacing superseded sockets with close code `4001`) and the global
registry (`__cicada_device_registry__`), which stores
`deviceId -> liveSession/status/agentIdentityPublicKey/clientGrants`.

## Environment

Optional:

| Name | Default | Purpose |
|---|---|---|
| `CICADA_PAIRED_ENROLLMENT` | `"true"` in this repo | Accept a signed pairing statement for a new Mac. Set to `"false"` or omit the binding to require managed enrollment. |
| `RATE_LIMIT_ENABLED` | enabled | Best-effort limit of 100 requests per minute per client IP, counted independently by each Worker instance (isolate), not globally. Set to `false` only for local tests. |
| `ENABLE_CORS` | `false` | Enables configured CORS headers (required for browser-based MCP Inspector clients). |
| `ALLOWED_ORIGINS` | local dev origins | Comma-separated allow list when CORS is enabled. |
| `LOG_LEVEL` | `info` | Minimum structured log level (`debug`, `info`, `warn`, `error`). |
| `DEBUG_MODE` | `false` | Legacy flag that forces `LOG_LEVEL=debug` when `true`. |
| `NODE_ENV` | `production` | Runtime environment label attached to structured logs (`development` / `production`). |

For local development, copy `.dev.vars.example` to the ignored `.dev.vars` file. The
`CICADA_SESSIONS` Durable Object binding comes from `wrangler.toml` and must not be copied into the
variables file.

Do not commit `.env`, `.dev.vars`, secrets, Wrangler state, coverage output,
build output, or local `.cicada` state.

### Pair a Mac

Approve the iPhone on the Mac using the QR or numeric pairing flow. The Mac stays on the local
network until you save an HTTPS Relay address in **设置 → 连接**. Either step can come first.
On startup the agent also picks up an existing active pairing. A paired iPhone learns address
changes, including removal, during its next direct status refresh.

This deployment accepts new devices from other people as well. Relay verifies a statement signed
by the registering Mac. It cannot independently verify the phone. Each device ID is pinned to
its first key, and commands still require a separate grant. Plan capacity accordingly.

### Administrator secret

`CICADA_ADMIN_TOKEN` is an optional **secret**, not an ordinary variable. Requests send it as
`Authorization: Bearer <token>`. It is required by:

- `POST /v1/admin/enrollment-codes` issues a one-time code for managed or CLI-only setup.
- `POST /v1/admin/device-reset` clears a device's identity binding.
- `GET /devices` and `GET /status?device_id=...` read device state.

Without this secret the administrator endpoints return 404. Paired enrollment, public
`GET /status` without `device_id`, and `GET /health` work independently of it.

From the monorepo root, set it interactively (enter the value at Wrangler's prompt):

```bash
bun run --cwd apps/relay wrangler secret put CICADA_ADMIN_TOKEN
```

Do not put the value in `wrangler.toml` or `.dev.vars.example`. To rotate it, run
the same `secret put` command and enter a new value; update the administrator's
Bearer credential to match. To remove it and disable the endpoint:

```bash
bun run --cwd apps/relay wrangler secret delete CICADA_ADMIN_TOKEN
```

#### Enrollment codes

For a CLI-only Mac with no paired iPhone, issue a code before the first connection. The
normal app flow skips this step.

```bash
curl -X POST 'https://relay.example.com/v1/admin/enrollment-codes' \
  -H 'Authorization: Bearer <ADMIN_TOKEN>'
```

Returns HTTP `201 Created`:

```json
{"ok":true,"enrollmentCode":"cicada_enroll_<random>","expiresAt":1704067800000}
```

The code appears only in this response, which is sent with `Cache-Control: no-store`; Relay stores
only its SHA-256 hash and never logs it. It is valid for 10 minutes (`expiresAt` is Unix
milliseconds), works once, and is not tied to a device ID in advance. The Mac sends it in the
`x-agent-enrollment-code` header and signs it in the v2 registration transcript (see
[Agent Registration](../../packages/shared/COMMANDS.md#agent-registration)). After the first
successful registration the code is void and the device ID stays bound to that identity key; later
connections need no code. Devices bound before enrollment codes existed are not affected.

A rejected first registration fails the WebSocket upgrade with a semantic status (`401`, `403`,
`409`, or `503`) and a `code` such as `agent_enrollment_code_required`,
`agent_enrollment_code_invalid`, `agent_enrollment_code_expired`, `agent_enrollment_code_used`, or
`invalid_agent_registration_signature`. Guessing codes is not practical: each code has 128 random
bits, every attempt is a WebSocket upgrade under the per-IP rate limit, and invalid, expired, or
used codes are logged as `security_event=agent_enrollment_rejected` (without the code).

#### Device reset

A reset releases the ID for first registration. In an open deployment, any client with the ID
can race to claim it, including the old Mac. Prefer a fresh device ID after reinstalling.

Example with placeholder credentials and device ID (replace both before use):

```bash
curl -X POST 'https://relay.example.com/v1/admin/device-reset' \
  -H 'Authorization: Bearer <ADMIN_TOKEN>' \
  -H 'Content-Type: application/json' \
  --data '{"device_id":"MAC_0123456789ABCDEF0123456789ABCDEF"}'
```

Successful response:

```json
{"ok":true,"deviceId":"MAC_0123456789ABCDEF0123456789ABCDEF","existed":true}
```

`existed` is false if no registry entry existed. A missing or incorrect Bearer
token returns 401 when the secret is configured; malformed JSON or an invalid
`device_id` returns 400. Device IDs must be `MAC_` followed by 32 hexadecimal
characters. See the [deployment runbook](../../docs/runbooks/relay-deploy.md#administrator-device-recovery)
for the recovery procedure.

Production logging, alert definitions, and request-ID diagnosis are documented in
[`docs/runbooks/relay-observability.md`](../../docs/runbooks/relay-observability.md).

## Agent WebSocket

```bash
wscat -c "wss://relay.example.com/relay/live-random-session" \
  -H "x-device-id: MAC_1234567890ABCDEF1234567890ABCDEF" \
  -H "x-device-name: Studio%20Mac" \
  -H "x-agent-identity-public-key: <ed25519-public-key-base64>" \
  -H "x-agent-registration-timestamp: <unix-ms>" \
  -H "x-agent-registration-nonce: <random>" \
  -H "x-agent-registration-signature: <ed25519-signature-base64>"
```

The example shows a reconnect. First registration also requires a signed `x-agent-pairing`
statement or a managed v2 enrollment code. See [Agent Registration](../../packages/shared/COMMANDS.md#agent-registration).

Visible control messages:

```json
{"type":"grant_update","from":"agent","data":{"state":"active","grant":{"grantId":"grant-1","deviceId":"MAC_...","name":"iPhone","tokenHash":"base64url","tokenPreview":"cicada_tk_ab...1234","allowedCommands":["ping","status"],"expiresAt":1706659200000,"createdAt":1704067200000,"updatedAt":1704067200000}}}
{"type":"grant_update_ack","ok":true,"grantId":"grant-1","state":"active","sent_at":1704067200001}
{"type":"control_command","id":"req-1","data":{"requestId":"req-1","grantId":"grant-1","command":"ping"}}
{"type":"control_result","id":"req-1","from":"agent","data":{"requestId":"req-1","command":"ping","ok":true,"success":true,"message":"pong"}}
{"type":"ping","id":"ping-1","sent_at":1704067200000}
{"type":"pong","id":"ping-1","sent_at":1704067200001}
```

Relay close codes:

| Code | Meaning |
|---|---|
| `4000` | Invalid session or removed role |
| `4001` | Previous agent connection replaced |
| `4002` | Agent unavailable |
| `4004` | Reserved temporary agent absence |

## Client Grant Setup

Pairing creates the iPhone grant automatically. For a separate CLI or MCP client:

1. Start the Mac agent. On an unbound CLI-only Mac, supply the [one-time code](#enrollment-codes)
   after starting the daemon. Skip the code step on an already enrolled Mac.

```bash
cicada setup --relay-url https://relay.example.org
cicada start
cicada setup --enrollment-code '<ONE_TIME_CODE>'
cicada status
```

2. Create a scoped grant and store its one-time token in the client.

```bash
cicada grant create --name CLI --commands ping,status --ttl 30d
```

3. Send a control command over HTTPS (supports unified `ControlRequest` fields `action`,
   `arguments`/`params`, `scope`, `client_id`, and `deadline`):

```text
URL: https://relay.example.com/v1/control/command
Method: POST
Headers:
  Authorization: Bearer cicada_tk_<token>
  Content-Type: application/json
Body:
  {"device_id":"MAC_...","command":"ping","request_id":"control-ping"}
```

4. Read `ok`, `success`, `message`, `latency_ms`, and optional `data` from the JSON response.

## MCP Client Setup

Relay exposes a Streamable HTTP MCP gateway at `POST /mcp` (`MCP-Protocol-Version: 2025-03-26`)
with 6 fixed capability tools (`device.list`, `device.status`, `work_session.start`,
`work_session.stop`, `privacy_shield.enable`, `privacy_shield.disable`).

1. Create an MCP capability token on your Mac (pass `--token <same_cicada_tk>` on additional Macs
   to manage multiple Macs from one MCP entry):

```bash
cicada grant create --mcp --name "Claude MCP"
```

2. Add the HTTP MCP server to your MCP client (e.g. Claude Code / Cursor):

```json
{
  "mcpServers": {
    "cicada": {
      "type": "http",
      "url": "https://relay.example.com/mcp",
      "headers": {
        "Authorization": "Bearer cicada_tk_<token>"
      }
    }
  }
}
```

3. For browser-based MCP Inspector clients, set `ENABLE_CORS=true` and add the inspector origin to
   `ALLOWED_ORIGINS` (for example `http://localhost:6274`).

Grant management:

```bash
cicada grant list
cicada grant revoke <grantId>
```

Default grant scope is `ping,status`. `--commands all` grants every command in the
[command table](../../packages/shared/COMMANDS.md#current-commands) except the ones marked
high risk: `sentry_stop` (stop Sentinel) and `sentry_unlock` (clear the Sentinel alarm).
Name a high-risk command explicitly to grant it, for example `--commands all,sentry_stop`.
Grants created before this change keep their existing command list.

## Local Validation

From the monorepo root:

```bash
bun run build:relay
bun run lint:relay
bun run test:relay
bun run --cwd apps/relay test:coverage
bun run deploy:relay:dry-run
```
