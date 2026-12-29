<div align="center">

# Cicada

**Self-hosted multi-Mac remote control, optical Privacy Shield, Away Sentry, and clamshell keep-awake workbench — built natively for macOS, iOS, and AI Agents.**

<p>
  <strong>English</strong> &nbsp;·&nbsp; <a href="./README.zh-CN.md">简体中文</a>
</p>

<p>
  <img src="https://img.shields.io/badge/Platforms-macOS%2013%2B%20%7C%20iOS%2017%2B%20%7C%20Cloudflare%20Workers-1C1C1E?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/MCP-Streamable%20HTTP%202025--03--26-4F46E5?style=flat-square" alt="Streamable HTTP MCP" />
  <a href="https://ota.ahua.space/products/cicada"><img src="https://img.shields.io/badge/Download-macOS%20%26%20iOS%20(AOTA)-059669?style=flat-square" alt="Download via AOTA" /></a>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-34C759?style=flat-square" alt="MIT License" /></a>
</p>

</div>

---

> [!NOTE]
> **Open-Source & Self-Hosted by Design**: Cicada has no mandatory cloud account, no telemetry, and no remote shell backdoor. Use it completely offline over your local network or VPN, or deploy your own zero-cost Cloudflare Workers Relay in minutes.

---

## What Cicada Does

- **Optical Privacy Shield without interrupting remote work**: Cloak all attached displays behind three interactive physical curtain materials — *Sheer Silk* (日照白纱), *Fluted Glass* (长虹玻璃), and *Rain Fog* (擦雾雨窗) — driven by live local solar geometry and Apple WeatherKit lighting. A `CGEvent` tap intercepts local keyboard and pointer input (with Touch ID unlock and automatic system-lock escalation after 3 failed attempts), while `sharingType = .none` keeps VNC, Screen Sharing, remote desktops, and GUI automations unobstructed.
- **Keep-Awake & MacBook clamshell protection**: Start a timed work session (30 minutes – 4 hours) or continuous hold from your Mac, iPhone, or AI Agent. Desktops use native `IOPMAssertion`; MacBooks pair it with an optional `SMAppService.daemon` privilege helper (`cicada-sleephold`) using 30-second self-expiring `SleepDisabled` leases so closing the lid never drops your long-running tasks.
- **Away Sentry & one-tap screen-off guard**: Monitor physical tampering (lid movement, power disconnect, network loss) on a SkyLight lock-screen overlay with an escalating built-in speaker alarm, optional front-camera video capture, and critical Bark push alerts. Tapping **Sleep Displays** (`sleep_displays`) on iPhone atomically confirms macOS system lock (dismissing any active curtain so you never have to unlock twice), arms Away Sentry for the session, and powers down displays.
- **Multi-Mac iOS UIKit workbench (`LAN > VPN > Relay`)**: Discover nearby Macs over Bonjour (`_cicada._tcp`), pair via QR or 6-digit code with explicit Mac-side approval (ephemeral X25519 + AES-GCM encrypted token delivery), and control every Mac with automatic priority routing (`LAN > VPN > Relay`), Ed25519 identity pinning, and high-risk sticky route locks.
- **Unified Streamable HTTP MCP Gateway (`/mcp`)**: Manage multiple Macs from Claude Code, Codex, Cursor, or T3 Code through one self-hosted Cloudflare Worker + Durable Objects endpoint (`POST /mcp`) exposing 6 capability-scoped tools — fail-fast when offline, with zero arbitrary shell execution.

---

## Architecture

<p align="center">
  <img src="./docs/assets/architecture.png" alt="Cicada System Architecture" width="100%" />
</p>

<p align="center">
  <sub>Rendered from <a href="./docs/assets/architecture.html"><code>docs/assets/architecture.html</code></a>.</sub>
</p>

---

## Capability & Security Design

| Area | Design & Boundary |
| :--- | :--- |
| **Zero-Friction Mac Startup** | `Cicada.app` runs `CicadaDaemonRuntime` (Relay client, LAN/VPN HTTP server, and local UDS socket) automatically in-process on launch — no manual LaunchAgent approval in System Settings. Only MacBook lid-close protection (`cicada-sleephold`) requests one-time `SMAppService.daemon` approval when enabled. |
| **Discovery ≠ Authorization** | Bonjour (`_cicada._tcp`) advertises minimal discovery metadata (`device_id`, `name`, `fp`, `v`, `auth=required`) only. First pairing requires a 3-minute one-time 6-digit / QR challenge **and** explicit local user approval on the Mac. |
| **Dual Policy Enforcement** | Cloudflare Relay validates token hashes, scopes, deadlines, and `device_id` bindings in `__cicada_device_registry__`; the Mac runtime re-verifies `ClientGrantStore` (HMAC-SHA256 + timestamp/nonce on LAN/VPN) and `LocalPolicyStore` before executing any action. |
| **Secret & Token Hygiene** | Full capability tokens (`cicada_tk_...`) and enrollment codes (`cicada_enroll_...`) are shown once at creation and never persisted or logged in plaintext — only SHA-256 hashes and short previews are stored. |
| **Fixed Native Execution** | All 13 commands execute through native macOS frameworks (`IOKit`, `ApplicationServices`, `LocalAuthentication`, `Network`, `AVFoundation`). The sole external binary allowed is Apple's `/usr/bin/pmset displaysleepnow` with fixed arguments, enforced by `CommandExecutionDependencyTests`. |
| **Fail-Fast, No Offline Queue** | Offline Macs or expired deadlines fail immediately with `agent_unavailable` or `request_deadline_exceeded`. Commands are never queued for surprise execution later and never broadcast across devices. |

---

## Install & Pair in Minutes

### 1. Install on Mac & iPhone

- **Prebuilt Releases (Recommended)**: Open the **[Cicada AOTA Install Page](https://ota.ahua.space/products/cicada)** on your Mac (Apple Silicon `.dmg`, macOS 13+) or iPhone (`.ipa`, iOS 17+).
- **Build from Source**: See [Monorepo Structure & Development](#monorepo-structure--development) below (`bun run build:agent` and `apps/ios/CicadaIOS.xcodeproj`).

### 2. Pair Your iPhone Over Local Wi-Fi

1. Launch **`Cicada.app`** on your Mac — the local control service starts automatically in-process.
2. Open the **Pairing (配对)** tab (or the first-run onboarding guide) on your Mac to display the live QR code and 6-digit pairing code.
3. Open **Cicada** on your iPhone, tap **Add Mac (添加电脑)**, scan the QR code (or select the discovered Mac and enter the 6-digit code), and tap **Allow Control (允许控制)** on the Mac prompt or notch banner.

> [!TIP]
> You do **not** need a Relay server for same-Wi-Fi or Tailscale/WireGuard VPN control. Once you later save an HTTPS Relay URL in **Cicada → Settings → Connection** on your Mac, the paired Mac automatically enrolls itself with Relay and syncs the signed Relay endpoint to your iPhone on the next LAN status refresh.

---

## Deploy Self-Hosted Relay (Cloudflare Workers)

Deploy your own global Relay + Streamable HTTP MCP gateway on Cloudflare Workers + SQLite Durable Objects (compatible with the Cloudflare Workers Free / Paid plan):

```sh
git clone https://github.com/Ahua9527/Cicada.git
cd Cicada
bun install

# Authenticate Wrangler (requires Node 24) and deploy apps/relay
bun run --cwd apps/relay deploy
```

Optional administrator secret (enables `POST /v1/admin/enrollment-codes` for headless CLI-only Macs, `POST /v1/admin/device-reset`, and `GET /devices`):

```sh
bun run --cwd apps/relay wrangler secret put CICADA_ADMIN_TOKEN
```

- **Paired Auto-Enrollment**: Enabled by default (`CICADA_PAIRED_ENROLLMENT = "true"` in [`apps/relay/wrangler.toml`](apps/relay/wrangler.toml)). Any Mac with an approved local iPhone pairing signs an `x-agent-pairing` Ed25519 statement to bind its `device_id` on first connection; private deployments can set `"false"` to require one-time admin enrollment codes.
- **Full Relay & Operations Guides**: [`apps/relay/README.md`](apps/relay/README.md) · [`docs/runbooks/relay-deploy.md`](docs/runbooks/relay-deploy.md) · [`docs/runbooks/relay-observability.md`](docs/runbooks/relay-observability.md)

---

## Connect Your AI Agent via MCP

Cicada's Relay exposes a Streamable HTTP MCP endpoint at `POST /mcp` (`MCP-Protocol-Version: 2025-03-26`). One token can authorize one or multiple Macs without duplicating tool definitions per machine.

### 1. Issue a Scoped MCP Token on Your Mac

```sh
"/Applications/Cicada.app/Contents/Helpers/cicada" grant create --mcp --name "Claude MCP"
```

*(Optional: symlink `/usr/local/bin/cicada -> /Applications/Cicada.app/Contents/Helpers/cicada` for quick CLI access. Pass `--token <existing_cicada_tk>` on a second Mac to control multiple Macs with a single MCP entry.)*

### 2. Add `/mcp` to Your Agent Client

**Claude Code**:

```sh
claude mcp add --transport http cicada "https://your-relay.workers.dev/mcp" \
  --header "Authorization: Bearer cicada_tk_<your_token>"
```

**Cursor / Generic MCP JSON** (`~/.cursor/mcp.json` or `.mcp.json`):

```json
{
  "mcpServers": {
    "cicada": {
      "type": "http",
      "url": "https://your-relay.workers.dev/mcp",
      "headers": {
        "Authorization": "Bearer cicada_tk_<your_token>"
      }
    }
  }
}
```

### 3. Available MCP Tools & Control Commands

| MCP Tool | Scope | Purpose |
| :--- | :--- | :--- |
| `device.list` | `read:status` | List Macs authorized for this capability token and their online state |
| `device.status` | `read:status` | Fetch live battery, uptime, active keep-awake lease, Sentry, and Away Mode (`awake` / `privacy_shield` / `system_lock`) |
| `work_session.start` | `control:work_session` | Start continuous keep-awake (`continuous: true`) or a timed lease (`15–480` min), optionally engaging Privacy Shield |
| `work_session.stop` | `control:work_session` | End manual keep-awake / timed lease (retains Privacy Shield unless `disable_privacy_shield: true`) |
| `privacy_shield.enable` | `control:privacy_shield` | Engage Privacy Shield (`sheer_silk`, `fluted_glass`, or `rain_fog`) |
| `privacy_shield.disable` | `control:privacy_shield` | Disengage Privacy Shield on the target Mac |

The underlying unified Control API (`POST /v1/control/command` and LAN `POST /v1/local/command`) supports 13 strictly typed commands (`lock`, `ping`, `sleep_displays`, `status`, `sentry_start`, `sentry_stop`*, `sentry_status`, `sentry_unlock`*, `wake`, `work_session_start`, `work_session_stop`, `privacy_shield_enable`, `privacy_shield_disable`; `*` = high-risk, excluded from `--commands all` unless explicitly named). See [`packages/shared/COMMANDS.md`](packages/shared/COMMANDS.md).

---

## Monorepo Structure & Development

```text
Cicada/
├── apps/
│   ├── relay/           # Cloudflare Worker + Durable Objects + Streamable HTTP MCP gateway
│   ├── agent/           # macOS Swift CLI, CicadaDaemonRuntime, SleepHold & Cicada.app (AppKit/SwiftUI)
│   ├── ios/             # iOS UIKit controller (CicadaClientCore + CicadaIOSUI)
│   └── Version.xcconfig # Single shared MARKETING_VERSION & CURRENT_PROJECT_VERSION for Mac & iOS
├── packages/
│   └── shared/          # Authoritative TypeScript command protocol, types, fixtures & validators
├── tools/               # Contract codegen (generate-command-contract.mjs) & invariant checks
├── scripts/             # DMG packaging & dual-platform AOTA release verification (release-apple.sh)
└── docs/                # Trust model, multi-Mac MCP architecture & deployment/observability runbooks
```

### Local Build, Lint & Test

Requires **Bun** (`bun@1.4.2`), **Node 24** (for Wrangler), and **Xcode** (for macOS/iOS native builds). Always invoke workspace scripts via `bun run <script>` (bare `bun test` / `bun build` bypasses workspace configurations).

```sh
bun install

# Cross-language invariants, Relay & Agent lint/build/test
bun run lint
bun run test
bun run build

# Individual targets
bun run protocol:check
bun run test:relay
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run test:agent
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path apps/ios
```

### Dual-Platform Versioning & Release

macOS and iOS share [`apps/Version.xcconfig`](apps/Version.xcconfig). Bump `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` once, build both artifacts from the same commit, and verify/publish through AOTA:

```sh
bun run release:apple --dry-run dist/Cicada.dmg dist/Cicada.ipa changelog.md
bun run release:apple --publish dist/Cicada.dmg dist/Cicada.ipa changelog.md
```

### Core Documentation

- Domain Boundaries & Trust Model: [`docs/architecture.md`](docs/architecture.md)
- Multi-Device & MCP Gateway Architecture: [`docs/architecture-mcp-relay.md`](docs/architecture-mcp-relay.md)
- Command & Registration Wire Contract: [`packages/shared/COMMANDS.md`](packages/shared/COMMANDS.md)
- Relay & MCP Setup Reference: [`apps/relay/README.md`](apps/relay/README.md)
- macOS Agent & CLI Reference: [`apps/agent/README.md`](apps/agent/README.md) · [`apps/agent/daemon/README.md`](apps/agent/daemon/README.md)
- Shared Contract Package: [`packages/shared/README.md`](packages/shared/README.md)

---

## Credits & License

- Away Sentry monitoring & SkyLight lock-screen overlay adapted from **[Ahua9527/Sentry](https://github.com/Ahua9527/Sentry)** (MIT; provenance tracked in [`apps/agent/native/sentinel-app/ThirdParty/Sentry/VENDOR.md`](apps/agent/native/sentinel-app/ThirdParty/Sentry/VENDOR.md) and verified by `bun run vendor:audit`).
- Clamshell `SleepDisabled` lease model in `cicada-sleephold` adapted from **[Lakr233/SleepHoldService](https://github.com/Lakr233/SleepHoldService)** (MIT; attribution preserved in [`apps/agent/swift/ThirdParty/SleepHoldService-NOTICE.md`](apps/agent/swift/ThirdParty/SleepHoldService-NOTICE.md)).
- Released under the **[MIT License](./LICENSE)**.
