# @cicada/shared

Shared TypeScript contracts for Cicada Relay transport, unified Control API, MCP Gateway, command names, validation, errors, and utilities.

## Scope

`@cicada/shared` is the TypeScript source of truth for:

1. Relay agent transport and grant/control envelopes: `src/types/relay-transport.types.ts`
2. Command names and command request types: `src/types/command.types.ts`
3. Command validation: `src/validators/command.validator.ts`
4. Shared API envelopes and errors.
5. Agent registration headers and signed transcript (v1/v2): [`COMMANDS.md`](./COMMANDS.md#agent-registration) and `protocol/fixtures/agent_enrollment.json`.

Swift mirrors the command and client grant contract in `apps/agent/swift/Sources/CicadaCore` and `apps/agent/swift/Sources/CicadaRelayClient`.

## Development

```bash
cd /path/to/Cicada/packages/shared
bun run build
bun run dev
bun run clean
```

## Change Flow

1. Update the relevant type or validator under `src/`.
2. Run `bun run protocol:generate` from the monorepo root to regenerate the contract JSON and the command table in `COMMANDS.md`.
3. Update Swift mirrors when command or client grant payload shape changes.
4. Run Relay and Agent validation from the monorepo root.

```bash
bun run build:relay
bun run lint:relay
bun run test:relay
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run lint:agent
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run test:agent
```

## Related Docs

1. [Command And Control Contract](./COMMANDS.md)
2. [Domain Boundaries & Trust Model](../../docs/architecture.md)
3. [Relay README](../../apps/relay/README.md)
4. [Relay Deploy Runbook](../../docs/runbooks/relay-deploy.md)
