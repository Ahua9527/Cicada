# Cicada Command And Control Contract

`packages/shared` owns the public Relay and local control contract. Remote clients (iOS App, MCP Gateway, CLI) use the unified HTTP Control API (`POST /v1/control/command`, `POST /mcp`, and LAN `POST /v1/local/command`); the Mac agent keeps one outbound WebSocket session open to Relay.

## Current Commands

<!-- commands:begin -->
<!-- 自动生成，改命令后运行 bun run protocol:generate -->
| Command | Description | Risk |
|---|---|---|
| `lock` | 确认系统锁屏后解除幕帘 |  |
| `ping` | 连接测试 |  |
| `sleep_displays` | 锁屏并开启离席守护后熄灭屏幕 |  |
| `status` | 获取设备状态 |  |
| `sentry_start` | 启动离席守护 |  |
| `sentry_stop` | 停止离席守护 | 高风险 |
| `sentry_status` | 获取离席守护状态 |  |
| `sentry_unlock` | 解除离席告警 | 高风险 |
| `wake` | 唤醒显示器 |  |
| `work_session_start` | 持续或定时保持唤醒 |  |
| `work_session_stop` | 结束唤醒保护，默认保留幕帘 |  |
| `privacy_shield_enable` | 启用隐私幕帘 |  |
| `privacy_shield_disable` | 解除隐私幕帘 |  |
<!-- commands:end -->

Commands marked 高风险 (high risk) are listed in `HIGH_RISK_COMMANDS` and in
`high_risk_commands` of `protocol/command-contract.json`. `cicada grant create --commands all`
grants every command except these; name a high-risk command explicitly to grant it, for
example `--commands all,sentry_stop`. Existing grants keep their stored command list.
Approving a phone on the Mac grants all phone controls, including the two
high-risk commands. The pairing page, setup guide, and notification use the
same approval action. Separate CLI and automation grants retain their scopes.

- `lock` releases an existing curtain only after macOS confirms the lock.
  `sleep_displays` locks the Mac (releasing any existing curtain once macOS
  confirms the lock), starts monitoring for this session (when authorized for
  `lock` and `sentry_start`), and then sleeps the displays via
  `/usr/bin/pmset displaysleepnow` so waking requires only one system unlock.
- `work_session_start` with `continuous=true` replaces the timer with a manual
  hold. Otherwise `lease_minutes` starts a timer and replaces the manual hold.
  Mac and iPhone sliders use 30–240 minutes plus an infinity (`∞`) chamber for
  continuous hold. Automation accepts 15–480 minutes.
- Expiry uses the Mac's current auto-lock setting unless the command explicitly
  set `auto_lock`. Manual stop keeps the curtain unless `disable_privacy_shield=true`.
  Neither action stops independent monitoring.
- `status` reports effective protection in `lid_guard_active`, a manual hold in
  `continuous`, and time left in `lease_remaining_sec`. Monitoring can keep the
  machine awake after the manual switch is turned off.

Mac agent command execution is native Swift/macOS API code. The command path
does not require installed shell utilities or third-party binaries. No-sleep mode
uses a native IOPM assertion and can additionally use the vendored
`Lakr233/SleepHoldService` session model through Cicada's own `cicada-sleephold`
helper for lid-close sleep prevention. Permission-sensitive commands fail closed
with a clear error.

Sentinel commands are routed through the Cicada daemon to the local Sentinel
app IPC socket. `sentry_start` monitors the current session. The iPhone locks
first, then starts monitoring. If automatic monitoring is off, a manual start
uses the Mac's default triggers for this session only. Sound, Bark notifications
and recording follow the existing settings.

## Mac CLI Flow

Daily use is intentionally small:

```bash
cicada setup --relay-url https://relay.example.com
cicada start
cicada grant create
cicada status
cicada run ping
```

`cicada grant create` creates a client capability token (for iOS, MCP, or automation) and prints
the endpoint, Authorization header, and JSON body template. The full token is shown only once.
Troubleshooting commands live under `cicada advanced ...` and are not part of the normal user flow.

SleepHold helper management is intentionally advanced-only:

```bash
cicada advanced sleep install
cicada advanced sleep status
cicada advanced sleep ping
cicada advanced sleep create
cicada advanced sleep extend <sessionId>
cicada advanced sleep terminate <sessionId>
cicada advanced sleep uninstall
```

## Agent Registration

The Mac agent connects with a WebSocket upgrade to `GET /relay/<liveSessionId>` and registers in
the request headers:

| Header | Value |
|---|---|
| `x-device-id` | `MAC_` followed by 32 hexadecimal characters |
| `x-device-name` | Optional URL-encoded or UTF-8 human-readable Mac host name |
| `x-agent-identity-public-key` | Ed25519 public key: the raw 32 bytes in standard base64 |
| `x-agent-registration-timestamp` | Unix time in milliseconds; Relay accepts ±90 seconds |
| `x-agent-registration-nonce` | Random string; each value is accepted once per device |
| `x-agent-registration-signature` | Ed25519 signature over the transcript below, standard base64 |
| `x-agent-pairing` | Mac-signed pairing statement, only with v1 |
| `x-agent-enrollment-code` | One-time code for managed CLI enrollment with v2 |

The signed transcript is the fields below in this order, each encoded as UTF-8 and preceded by its
byte length as a 4-byte big-endian unsigned integer:

| # | v1 (no enrollment code) | v2 (with `x-agent-enrollment-code`) |
|---|---|---|
| 1 | `cicada-agent-registration-v1` | `cicada-agent-registration-v2` |
| 2 | device ID | device ID |
| 3 | live session ID (the `/relay/<id>` path segment) | live session ID |
| 4 | identity public key, exactly as sent in the header | identity public key |
| 5 | timestamp as a decimal string | timestamp |
| 6 | nonce | nonce |
| 7 | — | enrollment code, exactly as issued |

1. With `CICADA_PAIRED_ENROLLMENT = "true"`, an unbound device can send a signed v1 registration
   and `x-agent-pairing: <grantId>.<expiresAtMs>.<signatureBase64>`. The agent uses an active
   pairing approved on this Mac. The grant ID is `grant-` followed by a lowercase UUID and the
   expiry is in the future, at most 180 days away.
2. The Mac signs four length-prefixed UTF-8 fields with the same Ed25519 key, in order:
   `cicada-agent-pairing-v1`, the exact base64 v1 registration signature, the grant ID, and the
   decimal expiry. This binds the Mac's statement to the current handshake. Relay does not
   independently attest the phone. The statement contains no phone token or token hash and
   creates no grant. The agent publishes current grants after the WebSocket opens.
3. An unbound device using the managed CLI flow signs v2. Relay verifies and consumes the code.
   A supplied code takes precedence over a pairing statement.
4. Either path binds the device ID to the first key. Reconnects require that key and a fresh
   registration signature. A v1 reconnect needs no pairing statement. A v2 retry after a lost
   success response does not consume the code again.
5. Use a new ID for a reinstalled Mac with a new key. An administrator reset releases the ID for
   first registration under the deployment's current policy.

The administrator issues codes with `POST /v1/admin/enrollment-codes` and
`Authorization: Bearer <CICADA_ADMIN_TOKEN>`. The response
`{"ok":true,"enrollmentCode":"cicada_enroll_<22 base64url characters>","expiresAt":<unix ms>}` is
the only place the code appears; Relay stores only its SHA-256 hash. A code is valid for 10
minutes, works once, and is not tied to a device ID in advance. Trim surrounding whitespace before
signing and sending it, because HTTP strips it from header values.

A rejected registration answers the upgrade with a semantic HTTP status (`400` invalid headers,
`426` missing WebSocket upgrade, `401` missing/expired enrollment code or signature, `403` invalid
code/signature/identity mismatch, `409` already-used enrollment code, `503` registry unavailable)
and `{"ok":false,"success":false,"error":"...","code":"..."}`:

| Code | Meaning |
|---|---|
| `agent_enrollment_code_required` | Unbound device without a code or enabled pairing statement |
| `invalid_pairing_approval` | Invalid, expired or mismatched pairing statement (403) |
| `agent_enrollment_code_invalid` | Code was never issued, or was already pruned |
| `agent_enrollment_code_expired` | Code is older than 10 minutes |
| `agent_enrollment_code_used` | Code already enrolled a device |
| `agent_registration_signature_required` | Timestamp, nonce, or signature header is missing |
| `agent_registration_expired` | Timestamp is outside ±90 seconds |
| `agent_registration_replayed` | Nonce was already used |
| `invalid_agent_registration_signature` | Signature does not match the presented key and transcript |
| `agent_identity_mismatch` | Device ID is bound to a different key |

`protocol/fixtures/agent_enrollment.json` is a complete first registration: the headers, the
ordered v2 transcript fields, and the transcript bytes in base64. Its key pair was generated only
for the fixture and the private key was discarded. Relay tests check that the fields, bytes, and
signature agree and that Relay accepts the request; a Swift transcript builder must reproduce the
same bytes from the same fields.

### Local Relay address synchronization

An approved local pairing response and the `data` of an authorized local `status` response carry
`relay_url`, `relay_public_key` and `relay_signature`. The Mac signs the UTF-8 string
`cicada-relay-url-v1|<device_id>|<request_id>|<relay_url>` with its Ed25519 identity. The request ID
comes from the pairing request or the iPhone's current command. iOS checks the paired fingerprint
and signature before saving an HTTPS origin. A signed empty string clears the address. Missing
or invalid metadata cannot change an existing endpoint during a refresh.

## Agent WebSocket Messages

Shared wire examples live in `packages/shared/protocol/fixtures/`: `control_command.json`,
`control_result_success.json`, `control_result_failure.json`, `grant_update.json`,
and `grant_update_ack.json`. Relay integration tests and Swift `RelayMessageCodec`
tests both read these files and check field names and values against the actual messages.
Missing fixtures fail the tests; field renames must be coordinated across both languages.
Request IDs and timestamps are normalized where generated dynamically. All token values are fake.

Visible Relay envelopes:

```json
{"type":"hello","from":"agent","sent_at":1704067200000}
{"type":"grant_update","from":"agent","sent_at":1704067200000,"data":{"state":"active","grant":{"grantId":"grant-1","deviceId":"MAC_...","name":"iPhone","tokenHash":"base64url","tokenPreview":"cicada_tk_ab...1234","allowedCommands":["ping","status"],"expiresAt":1706659200000,"createdAt":1704067200000,"updatedAt":1704067200000}}}
{"type":"grant_update_ack","ok":true,"grantId":"grant-1","state":"active","sent_at":1704067200001}
{"type":"control_command","id":"req-1","sent_at":1704067200000,"data":{"requestId":"req-1","grantId":"grant-1","command":"ping"}}
{"type":"control_result","id":"req-1","from":"agent","sent_at":1704067200001,"data":{"requestId":"req-1","command":"ping","ok":true,"success":true,"message":"pong"}}
{"type":"ping","id":"ping-1","sent_at":1704067200000}
{"type":"pong","id":"ping-1","sent_at":1704067200001}
{"type":"error","code":"agent_unavailable","error":"Agent is not connected.","sent_at":1704067200001}
```

Close codes:

| Code | Name | Meaning |
|---|---|---|
| `4000` | `INVALID_SESSION_OR_ROLE` | Invalid relay target or removed role |
| `4001` | `AGENT_REPLACED` | Previous agent socket was replaced |
| `4002` | `AGENT_UNAVAILABLE` | Agent is unavailable |
| `4004` | `AGENT_TEMPORARILY_UNAVAILABLE` | Reserved for temporary agent absence |

## Unified Control HTTP API

```http
POST /v1/control/command
Authorization: Bearer cicada_tk_<token>
Content-Type: application/json
```

```json
{
  "device_id": "MAC_...",
  "command": "work_session_start",
  "action": "work_session_start",
  "params": { "lease_minutes": 120 },
  "arguments": { "lease_minutes": 120 },
  "scope": "work_session",
  "client_id": "ios",
  "request_id": "optional",
  "deadline": 1704067215000
}
```

Response:

```json
{"ok":true,"request_id":"req-1","command":"ping","success":true,"message":"pong","latency_ms":14,"timestamp":1704067200001}
```

Failure codes include `invalid_token`, `grant_expired`, `grant_revoked`,
`command_not_allowed`, `agent_unavailable`, `request_deadline_exceeded`, and `command_timeout`.

Streamable HTTP MCP clients use `POST /mcp` with `Authorization: Bearer cicada_tk_<token>`
(`initialize`, `ping`, `tools/list`, `tools/call` across the 6 capability tools: `device.list`,
`device.status`, `work_session.start`, `work_session.stop`, `privacy_shield.enable`,
`privacy_shield.disable`).

## Authoritative Files

1. `src/types/relay-transport.types.ts`
2. `src/types/control.types.ts`
3. `src/protocol/commands.ts`
4. `src/types/command.types.ts`
5. `src/validators/command.validator.ts`
6. `apps/agent/swift/Sources/CicadaCore/Models.swift`
7. `apps/agent/swift/Sources/CicadaCore/ClientGrant.swift`

## Validation

```bash
bun run build:relay
bun run lint:relay
bun run test:relay
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run lint:agent
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run test:agent
```

`bun run build:agent` builds the release CLI, daemon, and SleepHold helper, then
builds `Cicada.app` and embeds those helpers under `Contents/Helpers`. The app
artifact is in `apps/agent/native/sentinel-app/.build/DerivedData/Build/Products/Release/`
with the default configuration. This command does not install into `~/.cicada/bin`
or replace `/Applications/Cicada.app`.
