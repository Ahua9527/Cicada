# Cicada 多设备控制架构决策

状态：核心架构已落地（macOS 本机控制仪 / 三材质 Privacy Shield / Bonjour 局域网直连 / Serverless Relay `/mcp` 网关 / `apps/ios` `CicadaClientCore` + UIKit 工作台）

本文记录 Cicada 在移除 Shortcuts 依赖、支持多台 Mac 后的目标架构。软件保持开源和免费。用户自行部署 Relay，项目不提供强制云服务和 Web 控制台。

## 已确认的产品边界

- iOS App 使用 UIKit。
- Relay 必须 Serverless 化。
- MCP 是统一的智能体控制入口。
- 一个 MCP 入口可以控制多台 Mac。
- Mac Agent 负责执行 macOS 原生操作。
- iOS App 支持局域网、用户自己的 VPN 和用户自部署 Relay。
- 局域网设备可以自动发现，但发现不等于授权。
- 首次配对需要用户确认，不能因为设备出现在局域网中就自动授权。
- Shortcuts、远程 Headless Test 和未来 Web 控制台不属于目标产品形态。

## 总体结构

```text
MCP Client
    │ HTTPS /mcp
    ▼
Serverless Relay
    ├── MCP Gateway
    ├── Client Authentication
    ├── Device Authorization
    ├── SessionManagerDO (Global Registry role: __cicada_device_registry__)
    └── SessionManagerDO (Per-Device Room role: keyed by device_id)
            │ persistent outbound WebSocket
            ▼
        Mac Agent
            ├── local policy check
            ├── WorkSession
            ├── Privacy Shield
            └── power and sleep policy

iOS UIKit App
    └── CicadaClientCore
        ├── LAN transport
        ├── VPN transport
        ├── Relay transport
        ├── route selection
        └── pairing and key storage
```

部署上，MCP 和 Relay 放在同一个 Serverless 部署单元。代码上，MCP 只做协议适配，控制业务仍由统一的应用层和设备路由层处理。

## Relay 的职责

Relay 使用 Worker 处理请求，使用单一 Durable Object 类（`SessionManagerDO`）按两种角色保存需要稳定归属的状态。Worker isolate 不能作为长期状态存储。

### 全局注册表角色（`__cicada_device_registry__`）

保存以下内容：

- `device_id`
- 设备 Ed25519 公钥
- 用户可读的设备名称（`displayName`）
- 一次性注册码哈希（`enrollment_codes`）
- 客户端授权记录（`clientGrants`）
- 设备在线状态、当前 `liveSessionId` 和最近连接时间

### 单设备房间角色（按 `device_id` 命名）

每台 Mac 使用稳定的设备通道，负责：

- 保存该设备的 Agent WebSocket（重连时以 close code `4001` 替换旧连接）
- 管理请求超时与离线宽限（DO Alarm）
- 转发控制请求和结果

Relay 不执行 macOS 系统命令。它负责认证、授权、路由、超时和审计。

## MCP Gateway

Relay 提供一个统一的 `/mcp` 入口。MCP Gateway 的职责是：

1. 解析 MCP 请求。
2. 识别客户端身份。
3. 校验 `device_id` 和权限范围。
4. 转换为内部控制请求。
5. 将请求发送到目标设备通道。
6. 将 Agent 结果转换为 MCP 响应。

MCP Gateway 不直接访问 Unix socket、原始 WebSocket 或 Shell。

### MCP 工具形态

工具按能力划分，设备作为参数传入。不要为每台 Mac 生成一套工具。

```text
device.list
device.status
work_session.start
work_session.stop
privacy_shield.enable
privacy_shield.disable
```

除设备列表外，设备相关工具都必须提供 `device_id`。Relay 不默认选择设备，也不默认向多台设备广播。

## 统一控制请求

MCP、iOS App 和 CLI 都应转换为同一种内部请求模型：

```text
request_id
client_id
device_id
action
scope
arguments
deadline
```

`request_id` 用于请求追踪。设备失联时立即返回设备不可用，不跨设备重试，也不把请求放入离线队列。

## 身份和权限模型

### 设备身份

每台 Mac 的 Agent 在安装或首次初始化时生成 Ed25519 密钥。Relay 保存公钥，私钥留在 Mac 本地受保护存储中。`device_id` 标识单台 Mac，用户界面显示独立的友好名称。

### 客户端身份

MCP 客户端和 iOS App 使用独立的客户端身份。客户端身份不能代替设备身份，也不能直接获得所有设备权限。

### 授权记录

授权记录至少包含：

```text
client_id
device_ids
scopes
expires_at
```

Relay 先检查客户端是否能访问指定设备和操作范围。Mac Agent 通过 TLS 连接收到命令后，再依据本机 `ClientGrantStore` 与 `LocalPolicyStore` 二次校验 `grantId`、命令白名单和本机策略。高风险操作必须拥有独立 scope，并可要求 Mac 本地确认。

不提供通用远程 Shell 或远程测试执行。

## iOS UIKit App

UIKit 只负责界面和生命周期。网络、配对和路由放入独立的客户端核心模块：

```text
CicadaClientCore
├── DeviceDirectory
├── PairingManager
├── RouteSelector
├── LANTransport
├── VPNTransport
├── RelayTransport
├── AuthorizationStore
└── KeychainStore
```

这样设备状态、网络切换和授权逻辑不会散落在 ViewController 中。

## 网络发现、配对和自动选路

### 局域网发现

使用 Bonjour 或 Network framework 发现 Cicada Agent。发现结果只包含设备元数据和公钥指纹，不能直接获得控制权限。

### 首次配对

推荐流程如下：

1. iOS App 发现局域网中的 Mac。
2. Mac 显示二维码或短配对码。
3. 用户在 iOS App 扫描或输入。
4. Mac 本地确认配对。
5. 双方保存对方的公钥和端点信息。
6. 以后只在已配对路径上自动连接。

自动发现可以开启。配对仍需 Mac 本机确认。

远程地址留空时，Mac 只提供直连。已填写地址时，配对获批、保存地址或后台启动都会使用有效配对自动登记。iPhone 在配对或同网查询状态时核对 Mac 签名，再同步远程地址或关闭状态。

仓库配置允许任何人登记自己的新设备。Relay 验证 Mac 对配对的签名声明，不单独验证手机硬件。登记只绑定设备公钥，已有绑定不能换密钥，控制命令仍需有效的客户端授权。

### 路径优先级

只在已配对端点中选择网络路径：

```text
已配对的局域网
    ↓
已配对的 VPN
    ↓
用户自部署 Relay
```

选择器需要健康探测、设备公钥验证、粘性路径和切换抑制。高风险操作进行中时，不因短暂网络波动切换到未经验证的路径。

MCP 请求通常直接进入 Relay。iOS App 可以优先使用局域网或 VPN，失败后再使用 Relay。三种路径最终都使用相同的请求模型和权限检查。

## 迁移状态与兼容说明

1. 共享协议已补齐 `device_id`、`client_id`、`scope`、`request_id` 与 `deadline`（见 [control.types.ts](../packages/shared/src/types/control.types.ts) 与 [Models.swift](../apps/agent/swift/Sources/CicadaCore/Models.swift)）。
2. Relay 已提供统一控制入口 `POST /v1/control/command`（[control.route.ts](../apps/relay/src/presentation/routes/control.route.ts)）与 Streamable HTTP MCP 网关 `POST /mcp`（[mcp.route.ts](../apps/relay/src/presentation/routes/mcp.route.ts)），并完成 [architecture.md](./architecture.md) 信任模型同步。
3. Mac Agent 已落地原生 `LocalControlServer`（LAN/VPN `/v1/local/*`）、`LocalPairingCoordinator`（两步显式确认）、`LocalPolicyStore`（本机策略门禁）与配对自助登记、受管 CLI 登记及重连验签。
4. iOS UIKit 端（`apps/ios`）已落地 `BonjourDeviceBrowser`、`LocalHTTPPairingClient`、`HTTPHealthRouteProber`、`RouteSelector` 与统一 `/v1/control/command` 传输。
5. 旧 `/v1/shortcuts/command` 路由、Shortcuts 命名与 Headless Test 已彻底移除，全链路统一为 `POST /v1/control/command`、`POST /mcp` 与 `cicada_tk_*` 客户端能力令牌（共 13 条收敛命令）。

## 非目标

- 不建立官方云端控制服务。
- 不建立 Web 控制台。
- 不依赖 Shortcuts。
- 不提供远程任意 Shell 或远程测试执行。
- 不自动授权局域网内发现的设备。
- 不把 MCP 工具复制成每台 Mac 一套。

