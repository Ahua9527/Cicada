<div align="center">

# Cicada

**开源自托管的多台 Mac 远程操控、光学隐私幕帘、离席防盗守护与合盖常亮工作台 —— 原生覆盖 macOS、iOS 与 AI Agent。**

<p>
  <a href="./README.md">English</a> &nbsp;·&nbsp; <strong>简体中文</strong>
</p>

<p>
  <img src="https://img.shields.io/badge/Platforms-macOS%2013%2B%20%7C%20iOS%2017%2B%20%7C%20Cloudflare%20Workers-1C1C1E?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/MCP-Streamable%20HTTP%202025--03--26-4F46E5?style=flat-square" alt="Streamable HTTP MCP" />
  <a href="https://ota.ahua.space/products/cicada"><img src="https://img.shields.io/badge/下载安装-macOS%20%26%20iOS%20(AOTA)-059669?style=flat-square" alt="通过 AOTA 下载" /></a>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-MIT-34C759?style=flat-square" alt="MIT License" /></a>
</p>

</div>

---

> [!NOTE]
> **纯自托管与零后门设计**：Cicada 不绑定任何官方云账号、无遥测上报、不提供任意远程 Shell。你可以仅凭局域网或个人 VPN 完全离线使用，也可以用 Cloudflare Workers 免费额度在几分钟内部署属于自己的跨网 Relay 与 MCP 网关。

---

## Cicada 能做什么

- **遮蔽现场视线、不打断远程工作的光学隐私幕帘**：提供 **日照白纱**、**长虹玻璃**、**擦雾雨窗** 三套物理光学材质，随所在地太阳高度角与 Apple WeatherKit 实时天气演化光影。底层通过 `CGEvent` 拦截本机键鼠手势（支持 Touch ID 解锁，连续 3 次验证失败自动升级系统锁屏），同时以 `sharingType = .none` 保持远程桌面、屏幕共享与后台 GUI 自动化顺畅运行。
- **定时常亮与笔记本合盖防休眠**：支持从 Mac、iPhone 或 AI Agent 开启 30 分钟 – 4 小时定时租约或持续常亮。台式机直接采用原生 `IOPMAssertion`；MacBook 按需配合 `SMAppService.daemon` 特权守护（`cicada-sleephold`），以 30 秒短租约 + 15 秒心跳续期安全维护 `SleepDisabled`，合上屏幕也能继续跑编译、渲染与 Agent 任务。
- **离席防盗守护与一步锁屏熄屏**：在 SkyLight 系统锁屏浮层上实时监测合盖、断电、断网等物理异动，触发内置扬声器渐强警报、可选前置摄像头录像留证与 Bark 紧急推送。手机端点击「熄灭屏幕」（`sleep_displays`）会一步完成 **确认系统锁屏（自动撤掉已有幕帘）+ 开启本次离席守护 + 熄灭显示器**，回来唤醒后只需解锁一次即可回到桌面。
- **多台 Mac 掌上工作台（`LAN > VPN > Relay` 自动选路）**：原生 iOS UIKit 客户端（`CicadaClientCore` + `CicadaIOSUI`），支持 Bonjour（`_cicada._tcp`）局域网发现、扫码 / 6 位码两步配对（临时 X25519 + AES-GCM 密文发证，必须经 Mac 本机确认）、Ed25519 设备公钥固定，以及局域网、VPN 与自托管 Relay 间的自动健康探测与高风险指令粘性锁定。
- **统一 Streamable HTTP MCP 网关（`/mcp`）**：在同一个 Cloudflare Worker + Durable Objects 部署单元内提供 `POST /mcp` 接口，让 Claude Code、Codex、Cursor、T3 Code 通过 6 项固定能力工具按 `device_id` 安全操控多台 Mac，设备离线立即快速失败。

---

## 系统架构

<p align="center">
  <img src="./docs/assets/architecture.zh-CN.png" alt="Cicada 系统架构" width="100%" />
</p>

<p align="center">
  <sub>由 <a href="./docs/assets/architecture.zh-CN.html"><code>docs/assets/architecture.zh-CN.html</code></a> 渲染生成。</sub>
</p>

---

## 核心架构与安全边界

| 维度 | 设计与边界 |
| :--- | :--- |
| **主程序进程内自动就绪** | 打开 `Cicada.app` 即在进程内自动启动 `CicadaDaemonRuntime`（Relay 长连接、局域网/VPN 直连服务与本机 UDS 控制通道），无需去「系统设置 → 登录项与扩展」手动批准后台控制代理；仅笔记本首次开启「合盖防休眠」时才按系统要求批准一次 `cicada-sleephold`。 |
| **发现绝不等于授权** | Bonjour（`_cicada._tcp`）仅广播最小识别元数据（`device_id`、`name`、`fp`、`v`、`auth=required`）。首次配对必须输入 3 分钟有效的一次性 6 位配对码 / 二维码，**且**由用户在 Mac 本机点击「允许控制」后才签发授权。 |
| **云端与本机双重校验** | Relay 在全局注册表 DO（`__cicada_device_registry__`）核验令牌哈希、权限范围、截止时间与设备绑定；Mac 收到指令后再次通过本机 `ClientGrantStore`（同网/VPN 校验 HMAC-SHA256 + 时间戳/Nonce 防重放）与 `LocalPolicyStore` 二次鉴权。 |
| **凭据零明文落盘** | 完整能力令牌（`cicada_tk_...`）与一次性注册码（`cicada_enroll_...`）仅在签发时展示一次，绝不以明文写入磁盘、状态快照或日志，全链路仅保存 SHA-256 哈希与短预览。 |
| **收敛的原生执行边界** | 全部 13 条命令均由原生 macOS 框架执行；唯一允许调用的系统工具是固定参数的 `/usr/bin/pmset displaysleepnow`（不经过 Shell、不接受外部参数），由 `CommandExecutionDependencyTests` 静态护栏强制校验。 |
| **快速失败、离线不排队** | 目标 Mac 离线或超过请求 `deadline` 时立即返回 `agent_unavailable` / `request_deadline_exceeded`，绝不将锁屏或唤醒指令排入离线队列延后突袭执行，也不跨设备广播。 |

---

## 快速安装与配对

### 1. 下载安装（macOS & iOS）

- **直接安装预编译包（推荐）**：在 Mac（Apple Silicon `.dmg`，支持 macOS 13+）或 iPhone（`.ipa`，支持 iOS 17+）上打开 **[Cicada AOTA 安装页](https://ota.ahua.space/products/cicada)** 扫码或直接下载安装。
- **从源码构建**：见下方 [仓库结构与本地验证](#仓库结构与本地验证)（`bun run build:agent` 与 `apps/ios/CicadaIOS.xcodeproj`）。

### 2. 三步完成 iPhone 同网配对

1. 在 Mac 上打开 **`Cicada.app`**，控制服务会随主程序自动就绪（可在引导页顺手打开「开机自动启动」）。
2. 进入引导页的「配对手机」步骤或主界面 **「配对」** 标签页，展示实时二维码与 6 位数字配对码。
3. 打开 iPhone 端 **Cicada**，点击 **「添加电脑」** 扫码（或点选附近电脑输入 6 位配对码），随后在 Mac 弹窗或刘海灵动岛通知上点击 **「允许控制」** 即可。

> [!TIP]
> 在同一 Wi-Fi 或自建 Tailscale / WireGuard VPN 下，**无需部署 Relay** 即可直接控制。后续若需要跨公网控制，只需在 Mac 端「设置 → 连接」填入自建 HTTPS Relay 地址并保存，已配对的 Mac 会自动完成 Relay 登记，并在下次同网刷新时把签名后的 Relay 地址自动同步给 iPhone。

---

## 部署自托管 Relay（Cloudflare Workers）

使用 Cloudflare Workers + SQLite Durable Objects 部署你自己的跨网控制平面与 `/mcp` 网关（兼容 Cloudflare Workers 免费额度）：

```sh
git clone https://github.com/Ahua9527/Cicada.git
cd Cicada
bun install

# 登录 Wrangler（需 Node 24）并部署 apps/relay
bun run --cwd apps/relay deploy
```

可选配置管理员密钥（用于无配对手机的纯 CLI 设备签发一次性注册码 `POST /v1/admin/enrollment-codes`、设备重置 `POST /v1/admin/device-reset` 与查看设备列表 `GET /devices`）：

```sh
bun run --cwd apps/relay wrangler secret put CICADA_ADMIN_TOKEN
```

- **配对自助登记**：[`apps/relay/wrangler.toml`](apps/relay/wrangler.toml) 默认开启 `CICADA_PAIRED_ENROLLMENT = "true"`，已在 Mac 本机确认过手机配对的设备首次连上 Relay 时会用 Ed25519 私钥签发 `x-agent-pairing` 声明完成设备公钥绑定；纯私有环境可将其改为 `"false"`，强制要求管理员一次性注册码。
- **详细部署与运维文档**：[`apps/relay/README.md`](apps/relay/README.md) · [`docs/runbooks/relay-deploy.md`](docs/runbooks/relay-deploy.md) · [`docs/runbooks/relay-observability.md`](docs/runbooks/relay-observability.md)

---

## 接入 AI Agent（Streamable HTTP MCP）

Relay 在 `POST /mcp` 提供标准 Streamable HTTP MCP 网关（`MCP-Protocol-Version: 2025-03-26`）。单个令牌可授权一台或多台 Mac，工具按能力固定划分，不会随设备数量膨胀。

### 1. 在 Mac 上签发 MCP 能力令牌

```sh
"/Applications/Cicada.app/Contents/Helpers/cicada" grant create --mcp --name "Claude MCP"
```

*（可选将 `/Applications/Cicada.app/Contents/Helpers/cicada` 软链到 `/usr/local/bin/cicada`。在多台 Mac 上执行时传入 `--token <同一条_cicada_tk>`，即可用一个 MCP 配置同时管理多台 Mac。）*

### 2. 在 Agent 客户端注册 `/mcp`

**Claude Code**：

```sh
claude mcp add --transport http cicada "https://your-relay.workers.dev/mcp" \
  --header "Authorization: Bearer cicada_tk_<你的令牌>"
```

**Cursor / 通用 MCP JSON**（`~/.cursor/mcp.json` 或 `.mcp.json`）：

```json
{
  "mcpServers": {
    "cicada": {
      "type": "http",
      "url": "https://your-relay.workers.dev/mcp",
      "headers": {
        "Authorization": "Bearer cicada_tk_<你的令牌>"
      }
    }
  }
}
```

### 3. MCP 工具与控制命令一览

| MCP 工具 | 权限范围 | 说明 |
| :--- | :--- | :--- |
| `device.list` | `read:status` | 列出当前令牌已获授权的 Mac 列表及在线状态 |
| `device.status` | `read:status` | 查询指定 Mac 的电量、运行时长、唤醒剩余租约、哨兵状态与离席模式（`awake` / `privacy_shield` / `system_lock`） |
| `work_session.start` | `control:work_session` | 开启持续防休眠（`continuous: true`）或 `15–480` 分钟定时唤醒，可同时联动开启隐私幕帘与指定材质 |
| `work_session.stop` | `control:work_session` | 结束手动常亮或定时唤醒（默认保留幕帘，传 `disable_privacy_shield: true` 时一并撤帘） |
| `privacy_shield.enable` | `control:privacy_shield` | 开启指定 Mac 的隐私幕帘（支持 `sheer_silk`、`fluted_glass`、`rain_fog`） |
| `privacy_shield.disable` | `control:privacy_shield` | 解除指定 Mac 的隐私幕帘 |

底层统一控制接口（`POST /v1/control/command` 与局域网 `POST /v1/local/command`）收敛为 13 条强类型命令：`lock`、`ping`、`sleep_displays`、`status`、`sentry_start`、`sentry_stop`*、`sentry_status`、`sentry_unlock`*、`wake`、`work_session_start`、`work_session_stop`、`privacy_shield_enable`、`privacy_shield_disable`（带 `*` 的两条为高风险命令，`--commands all` 默认不包含，须显式点名授权）。完整契约见 [`packages/shared/COMMANDS.md`](packages/shared/COMMANDS.md)。

---

## 仓库结构与本地验证

```text
Cicada/
├── apps/
│   ├── relay/           # Cloudflare Worker + Durable Objects + Streamable HTTP MCP 网关
│   ├── agent/           # macOS Swift CLI、CicadaDaemonRuntime、SleepHold 与 Cicada.app 主程序
│   ├── ios/             # iOS UIKit 主控端（CicadaClientCore + CicadaIOSUI）
│   └── Version.xcconfig # Mac 与 iOS 唯一共享版本号（MARKETING_VERSION / CURRENT_PROJECT_VERSION）
├── packages/
│   └── shared/          # TypeScript 协议权威源、命令契约、跨语言传输夹具与校验器
├── tools/               # 协议生成脚本（generate-command-contract.mjs）与仓库不变量检查
├── scripts/             # DMG 打包与 AOTA 双端版本一致性发布脚本（release-apple.sh）
└── docs/                # 信任模型、多设备 MCP 架构决策、部署与可观测性 Runbook
```

### 本地开发命令

需要安装 **Bun**（`bun@1.4.2`）、**Node 24**（Wrangler 官方运行环境要求）以及 **Xcode**（编译与测试 macOS / iOS 原生工程）。请始终通过 `bun run <脚本名>` 调用工作区脚本（直接运行裸 `bun test` / `bun build` 会绕过工作区配置）。

```sh
bun install

# 跨语言契约校验 + Relay 与 macOS Agent 全量检查/测试/构建
bun run lint
bun run test
bun run build

# 分模块独立验证
bun run protocol:check
bun run test:relay
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer bun run test:agent
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path apps/ios
```

### 双端统一版本号与 AOTA 发版

macOS 与 iOS 共用 [`apps/Version.xcconfig`](apps/Version.xcconfig)。发版时只在此处递增 `MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION`，从同一提交打包 DMG 与 IPA 后通过发布脚本核验双端版本并推送至 AOTA：

```sh
bun run release:apple --dry-run dist/Cicada.dmg dist/Cicada.ipa changelog.md
bun run release:apple --publish dist/Cicada.dmg dist/Cicada.ipa changelog.md
```

### 核心文档索引

- 领域边界与信任模型：[`docs/architecture.md`](docs/architecture.md)
- 多设备控制与 MCP 架构：[`docs/architecture-mcp-relay.md`](docs/architecture-mcp-relay.md)
- 命令与设备注册协议契约：[`packages/shared/COMMANDS.md`](packages/shared/COMMANDS.md)
- Relay 配置与 MCP 接入说明：[`apps/relay/README.md`](apps/relay/README.md)
- macOS Agent 与 CLI 手册：[`apps/agent/README.md`](apps/agent/README.md) · [`apps/agent/daemon/README.md`](apps/agent/daemon/README.md)
- 共享协议契约包说明：[`packages/shared/README.md`](packages/shared/README.md)

---

## 致谢与开源协议

- 离席守护监测与 SkyLight 锁屏浮层基线源自 **[Ahua9527/Sentry](https://github.com/Ahua9527/Sentry)**（MIT，代码溯源记录于 [`apps/agent/native/sentinel-app/ThirdParty/Sentry/VENDOR.md`](apps/agent/native/sentinel-app/ThirdParty/Sentry/VENDOR.md)，可通过 `bun run vendor:audit` 审计）。
- `cicada-sleephold` 合盖防休眠 `SleepDisabled` 租约设计参考 **[Lakr233/SleepHoldService](https://github.com/Lakr233/SleepHoldService)**（MIT，许可声明保留于 [`apps/agent/swift/ThirdParty/SleepHoldService-NOTICE.md`](apps/agent/swift/ThirdParty/SleepHoldService-NOTICE.md)）。
- 本项目基于 **[MIT 协议](./LICENSE)** 开源。
