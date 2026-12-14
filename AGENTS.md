# Repository Guidelines

- Use `bun run <script>` (bare `bun test`/`bun build` skips workspace scripts). Wrangler requires Node 24.
- macOS agent tests/lint: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run test:agent` (or `bash apps/agent/scripts/test.sh swiftpm`).
- Protocol changes: edit `packages/shared/src/protocol/commands.ts` and `packages/shared/src/constants/commands.ts`, mirror in `apps/agent/swift/Sources/CicadaCore/Models.swift` and `MacOSCommandGateway.swift`, then run `bun run protocol:generate` and `node tools/check-repo-invariants.mjs`.
- See [docs/architecture.md](docs/architecture.md) for non-obvious domain boundaries and trust assumptions.
