# CicadaAgent

Native macOS components for Cicada. The SwiftPM package under `swift/` builds the CLI (`cicada`), reusable control runtime (`CicadaDaemonRuntime` in `CicadaRelayClient` and standalone `cicada-agent`), SleepHold privilege helper (`cicada-sleephold`), SwiftUI gallery views (`CicadaUI`), and shared IPC/system modules.

## Cicada.app Host (`native/sentinel-app`)

The AppKit/SwiftUI host lives in `native/sentinel-app` and builds `/Applications/Cicada.app`. On launch, `Cicada.app` automatically starts:

- In-process `CicadaDaemonRuntime` (`EmbeddedDaemonHost`) for Relay outbound WebSocket, Bonjour/LAN/VPN local control (`_cicada._tcp`), and `~/.cicada/run/daemon.sock` — requiring zero manual `SMAppService.agent` background approval.
- Sentinel control socket (`~/.cicada/run/sentinel.sock`) for Away Sentry, SkyLight lock-screen overlay, and full-screen optical Privacy Shield windows.
- Notch notification socket (`~/.cicada/run/notifier.sock`) for dynamic-island style status banners.

Bundled helper binaries (`cicada`, `cicada-agent`, `cicada-sleephold`) are embedded under `Contents/Helpers`, and `Contents/Library/LaunchDaemons/com.cicada.sleephold.plist` supports one-click `SMAppService.daemon` registration for MacBook lid-close sleep prevention. `~/.cicada` is reserved strictly for user config, logs, sockets, and runtime state.

## Upstream Provenance & Validation

The Sentry source baseline originates from `Lakr233/Sentry` (pinned mirror commit `7961a0365f39d1e72ba4e587c79f6ef147fd613e`); local Cicada adaptations are recorded in `native/sentinel-app/ThirdParty/Sentry/VENDOR.md`. The quarterly update workflow is documented in `../../docs/maintenance/dependency-and-vendor-updates.md`.

From the repository root:

```bash
bun run vendor:audit
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run lint:agent
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run test:agent
bun run build:agent
```
