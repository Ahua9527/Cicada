# Cicada Domain Boundaries & Trust Model

## Trust Model
- **Relay is a trusted control plane, not E2EE for Shortcuts HTTP.** iOS Shortcuts sends HTTPS requests to `POST /v1/shortcuts/command`; Relay inspects command names, params, and results. This is intentional for a no-iOS-app workflow.
- **No offline queueing.** When the Mac agent is offline, Relay returns `agent_unavailable` immediately.
- **Dual authorization.** Relay checks grant validity and command scope in the global registry DO, and the Mac daemon re-checks local `ShortcutGrantStore` before execution. Full tokens (`cicada_sc_...`) and enrollment codes (`cicada_enroll_...`) are never stored or logged in plaintext; only SHA-256 hashes and previews are persisted.

## Non-Obvious Architecture Decisions
- **Single Durable Object class, two roles (`SessionManagerDO`).** One global registry instance (`__cicada_device_registry__`) owns device identity bindings, one-time enrollment codes, and shortcut grants; per-session room instances (`/relay/:liveSession`) hold live agent WebSockets.
- **First-registration enrollment binding.** Unbound devices must present a one-time `x-agent-enrollment-code` and sign the v2 length-prefixed transcript (`packages/shared/protocol/fixtures/agent_enrollment.json`); already-bound devices sign v1 without a code. Trim whitespace on enrollment codes before signing/sending.
- **Cross-language contract parity.** `packages/shared` is the TypeScript source of truth; Swift mirrors (`RemoteCommand`, `isHighRisk`, transport fixtures) are maintained manually and verified by `node tools/check-repo-invariants.mjs`, `CommandContractTests`, and `RelayTransportFixtureTests`.
- **Native Mac execution boundary.** `CicadaSystem` must call macOS native frameworks (CoreGraphics, CoreAudio, IOKit, AppKit/NSPasteboard, vendored Bluetooth bridge) rather than shelling out to external CLI binaries (`CommandExecutionDependencyTests`).
- **SwiftPM vs Xcode host.** Reusable CLI/daemon/IPC/system/UI code lives in `apps/agent/swift`; `apps/agent/native/sentinel-app` holds only AppKit host lifecycle, permissions, camera, alarm overlay, and notch notification windowing over `~/.cicada/run/notifier.sock`.
