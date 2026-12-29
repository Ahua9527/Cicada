# Cicada Daemon（Swift）

`CicadaDaemonRuntime`（桌面端由 `Cicada.app` 进程内自动托管，纯命令行环境也可由独立二进制 `cicada-agent` 运行）负责：

1. 与 CicadaRelay 建立 agent WebSocket 长连接
2. 发布客户端能力授权（client capability grants）
3. 接收 `control_command`（Relay）和局域网 `/v1/local/command` 请求并在本机执行
4. 通过 UDS 将结果发送到 `Cicada.app` 内置 notifier / sentinel socket
5. 可选配合 root `cicada-sleephold` helper 实现笔记本合盖防睡眠

## 配置文件

守护进程读取：

`~/.cicada/config.json`

最小配置示例：

```json
{
  "relayURL": "https://your-cicada-relay.workers.dev",
  "deviceId": "MAC_0123456789ABCDEF0123456789ABCDEF",
  "autoConnect": true,
  "showNotifications": true,
  "enableAutoReconnect": true,
  "reconnectInterval": 5000,
  "heartbeatInterval": 30000,
  "connectionTimeout": 10000
}
```

## 用户流程

在 Mac 上确认 iPhone 的扫码或验证码配对即可同网直连。需要异地控制时，在 Mac 的「设置 → 连接」保存 HTTPS 远程地址。地址和有效配对齐备后，后台自动登记。先配对再填地址也可以，iPhone 下次同网刷新时会同步。清空地址并保存即可关闭远程转发。

以下命令用于配置后台和创建额外的客户端授权。没有手机的受管 CLI 首次登记见 [Relay 说明](../../relay/README.md#enrollment-codes)。

```bash
cicada setup --relay-url https://your-cicada-relay.workers.dev
cicada start
cicada grant create
cicada status
cicada run ping
```

## CLI 能力边界

| 命令 | 能力边界 |
|---|---|
| `cicada setup [--relay-url <url>]` | 创建或更新 `~/.cicada/config.json`，生成 `deviceId`，写入 Relay URL；不启动 daemon。 |
| `cicada start` | 安装缺失的 daemon/Sentinel 并启动本机 agent 服务；远程地址和配对均已就绪时自动连接 Relay。 |
| `cicada stop` / `cicada restart` | 停止或重启 daemon/Sentinel（`stop` 会卸载当前会话的 LaunchAgent 任务，保留 plist，下次登录仍会自启）。 |
| `cicada status [--json]` | 合并 config、daemon、Sentinel、runtime snapshot 和原生权限/能力摘要；不是完整端到端网络 smoke。 |
| `cicada grant create [--name <name>] [--commands <csv|all>] [--ttl <duration>]` | 创建客户端能力 token（`cicada_tk_...`），默认授权 `ping,status`、30 天；`all` 不含高风险命令；完整 token 只显示一次。 |
| `cicada grant list` / `cicada grant revoke <id>` | 查看或撤销客户端授权；通过 `~/.cicada/run/daemon.sock` 请求 daemon，daemon 不运行时失败。 |
| `cicada run <command>` | 本机直接执行受控 Mac 命令，用于测试和手动操作；绕过 Relay 与客户端 token。 |

排障入口集中在 `advanced` 下：

```bash
cicada advanced config get|set|validate|path
cicada advanced daemon install|start|stop|restart|status|uninstall|logs
cicada advanced sleep install|uninstall|status|ping|create|extend|terminate
cicada advanced doctor --json
```

## Mac 命令边界（13 条收敛命令）

| 命令 | 能力边界 |
|---|---|
| `ping` / `status` | 连通性探测与结构化本机快照（在线态、电量、防合盖、Privacy Shield、哨兵与工作会话租约）。 |
| `lock` | 使用 CoreGraphics/Accessibility 触发系统锁屏；缺少辅助功能权限时失败关闭。 |
| `wake` | 使用 IOKit 唤醒显示器。 |
| `sleep_displays` | 确认系统锁屏（自动撤掉已有幕帘）并开启本次离席守护后，调用 macOS 自带的 `/usr/bin/pmset displaysleepnow` 熄灭显示器，不修改电源设置。 |
| `work_session_start` / `work_session_stop` | 开启/结束带租约计时的离开工作会话（IOPM no-sleep assertion + 可选 SleepHold 合盖防睡眠 + 可选 Privacy Shield），到期自动释放并按本机策略锁屏。 |
| `privacy_shield_enable` / `privacy_shield_disable` | 开启/关闭全屏透光白纱隐私幕帘（支持 3 套材质主题，连续 3 次解锁失败自动升级系统锁屏）。 |
| `sentry_start` / `sentry_stop` / `sentry_status` / `sentry_unlock` | 哨兵布防、撤防（高风险）、查询状态、解除告警（高风险）。 |

只有熄屏可以直接调用系统工具，路径和参数固定，不经过 shell，也不接受客户端传入的执行参数。其他命令均使用原生框架，无需安装额外工具。合盖防睡眠能力参考 `Lakr233/SleepHoldService` 的 MIT 许可实现，源码随 agent 编译为 `cicada-sleephold`。`lock` 受 macOS 辅助功能 TCC 权限控制，权限不足时按 fail-closed 返回明确错误。

## SleepHold Helper

`cicada-sleephold` 是可选 root LaunchDaemon，用于覆盖普通 IOPM assertion
无法保证的“合盖仍不睡眠”场景。日常命令树不自动安装它；需要时显式执行：

```bash
cicada advanced sleep install
cicada advanced sleep status
```

安装后：

1. LaunchDaemon: `/Library/LaunchDaemons/com.cicada.sleephold.plist`
2. Binary: `/Applications/Cicada.app/Contents/Helpers/cicada-sleephold`
3. Local socket: `~/.cicada/run/sleephold.sock`

SleepHold helper 随 `Cicada.app` 集成；`cicada advanced sleep install` 只在
用户显式授权后安装 root LaunchDaemon，并让它指向 app bundle 内的 helper。
这一步不发生在 build 阶段。

完整控制能力：

```bash
cicada advanced sleep ping
cicada advanced sleep create
cicada advanced sleep extend <sessionId>
cicada advanced sleep terminate <sessionId>
cicada advanced sleep uninstall
```

每个 SleepHold session 默认 30 秒租约；daemon 执行 `work_session_start` 后会每
15 秒续租，`work_session_stop` 或租约过期会恢复系统可睡眠状态。

## 客户端能力授权（Client Grants）

agent daemon 在线后，在 Mac 上创建客户端 token（用于 iOS App 或 MCP 客户端）：

```bash
cicada grant create --name iPhone --commands ping,status --ttl 30d
```

输出包含完整 token，且只显示这一次：

```json
{
  "ok": true,
  "clientToken": "cicada_tk_xxx",
  "clientGrant": {
    "grantId": "grant-...",
    "tokenPreview": "cicada_tk_xx...1234",
    "allowedCommands": ["ping", "status"]
  }
}
```

完整 token 不写入 `daemon.log`、stdout/stderr 持久日志、`daemon.state.json`
或 Relay registry。agent 和 Relay 只保存 token hash 与 preview。

管理命令：

```bash
cicada grant list
cicada grant revoke <grantId>
```

默认命令范围是 `ping,status`。`--commands all` 会授权
[命令表](../../../packages/shared/COMMANDS.md#current-commands)中除高风险命令外的全部命令。
高风险命令包括 `sentry_stop`（停止哨兵）和 `sentry_unlock`（解除哨兵告警），必须逐个点名才会授权，例如 `--commands all,sentry_stop`。
这一规则只影响新建的授权，已有授权的命令范围不变。

## 远程控制调用（Relay / MCP）

iOS 客户端与外部调用方统一走 `POST /v1/control/command`（MCP 客户端走 `POST /mcp`）：

```text
URL: https://relay.example.com/v1/control/command
Method: POST
Headers:
  Authorization: Bearer cicada_tk_<token>
  Content-Type: application/json
Body:
  {"device_id":"MAC_...","command":"ping","request_id":"control-ping"}
```

读取响应里的 `ok`、`success`、`message` 和可选 `data`。

## 运行形态（进程内托管与可选独立 LaunchAgent）

日常桌面使用无需单独注册 LaunchAgent：打开 `/Applications/Cicada.app` 即会在主程序进程内自动启动控制运行时（若检测到旧版遗留的 `SMAppService.agent` 或 `~/Library/LaunchAgents/com.cicada.agent.plist`，首次启动时会自动卸载并接管锁）。

仅在无 GUI 的受管/纯 CLI 场景下，可通过 `cicada advanced daemon install` 使用传统用户级 LaunchAgent：

1. Label: `com.cicada.agent`
2. plist: `~/Library/LaunchAgents/com.cicada.agent.plist`
3. binary: `/Applications/Cicada.app/Contents/Helpers/cicada-agent`

CLI 对外入口建议使用 symlink，例如：
`/usr/local/bin/cicada -> /Applications/Cicada.app/Contents/Helpers/cicada`。
真实 binary 归属于 `Cicada.app`，`~/.cicada` 只存配置、日志、状态、socket
和缓存。

## 日志

1. `~/.cicada/daemon.log`
2. `~/.cicada/daemon.stdout.log`
3. `~/.cicada/daemon.stderr.log`
4. `~/.cicada/daemon.state.json`
5. 本机控制 socket: `~/.cicada/run/daemon.sock`
