# Cicada

Cicada 是一个 monorepo，包含 Cloudflare Serverless Relay（含 MCP 网关）、macOS Swift 后台 Agent 与控制中心、iOS UIKit 主控端，以及共享协议契约包。

## 结构

```text
Cicada/
├── apps/
│   ├── relay/   # Cloudflare Worker + Durable Objects + Streamable HTTP MCP 网关
│   ├── agent/   # macOS Swift CLI + daemon + SleepHold + Cicada.app 控制中心与 Privacy Shield
│   └── ios/     # iOS UIKit 主控端（CicadaClientCore + CicadaIOSUI）
├── packages/
│   └── shared/  # TypeScript 协议、命令类型与验证规则
├── tools/       # 协议生成与仓库不变量校验脚本
└── docs/        # 架构文档与部署/可观测性 Runbook
```

## 核心文档

- 架构边界与信任模型：[docs/architecture.md](docs/architecture.md)
- 多设备与 MCP 架构：[docs/architecture-mcp-relay.md](docs/architecture-mcp-relay.md)
- 命令与注册协议契约：[packages/shared/COMMANDS.md](packages/shared/COMMANDS.md)
- Relay 配置与 MCP 接入指南：[apps/relay/README.md](apps/relay/README.md)
- Relay 部署与运维 Runbook：[docs/runbooks/relay-deploy.md](docs/runbooks/relay-deploy.md)

## 开发命令

需要 Bun（版本见 `package.json` 的 `packageManager`）；部署工具 Wrangler 需要 Node 24（Cloudflare 官方只支持在 Node 上运行 Wrangler）。
脚本一律用 `bun run <脚本名>`：直接敲 `bun test`、`bun build` 会调用 Bun 自带的测试器和打包器，绕过这里的脚本和配置。

```bash
bun install

bun run build:relay
bun run lint:relay
bun run test:relay
bun run deploy:relay:dry-run

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run lint:agent
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run test:agent
bun run build:agent

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path apps/ios
```

统一命令：

```bash
bun run build
bun run lint
bun run test
```

## Mac 和 iOS 版本

两端共用 [apps/Version.xcconfig](apps/Version.xcconfig)。发版时只在这里修改版本号 `MARKETING_VERSION` 和递增的构建号 `CURRENT_PROJECT_VERSION`，再从同一提交构建两个安装包。不要在打包命令中单独覆盖版本。

用以下命令预览 AOTA 双端发布。脚本会检查 DMG 和 IPA 里的实际版本号与构建号，两个包都与共享配置一致时才会继续。确认预览后，将 `--dry-run` 换成 `--publish` 即可同批发布。

```bash
bun run release:apple --dry-run Cicada.dmg Cicada.ipa changelog.md
```

## 包边界

- `apps/relay` 负责 Worker、Durable Object、MCP Gateway、Wrangler 配置和 Relay 测试。
- `apps/agent` 负责 macOS Swift CLI、daemon、SleepHold、Cicada.app 控制中心、Privacy Shield、离席守护与打包脚本。
- `apps/ios` 负责 iOS 端 `CicadaClientCore`（Bonjour/LAN/VPN/Relay 选路、两步配对、Keychain 授权）与 `CicadaIOSUI` 原生工作台。
- `packages/shared` 是命令契约唯一来源，Relay 通过 `@cicada/shared` workspace 依赖使用它。
- `tools` 负责协议契约生成（`generate-command-contract.mjs`）与跨语言仓库不变量校验（`check-repo-invariants.mjs`）。
- 本仓库只保留一个根 `.git`，不使用 submodule，也不继续维护双仓库发布链路。
