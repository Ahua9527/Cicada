# 调试与诊断脚本

CicadaRelay v2 诊断、命令冒烟与日志监控工具集。

## 可用脚本

- `lib/relay-diagnostic.mjs`（`bun run --cwd apps/relay diagnostic`）- Relay v2 诊断与冒烟检查（`/health`、`/status`、`/devices`、`/mcp`、`/v1/control/command`、WebSocket fail-closed 探测）
- `debug-commands.sh` - 通过 `POST /v1/control/command` 逐条冒烟测试设备命令
- `debug-logs.sh`（`lib/debug-logs.js`）- 实时解析 `wrangler tail --format json` 与本地结构化日志文件

WebSocket fail-closed 探测使用开发依赖 `ws`。

## 使用示例

```bash
# Relay 全量诊断（按环境变量自动启用 admin/client 检查）
RELAY_URL=https://relay.example.com \
  CICADA_ADMIN_TOKEN=<admin-token> \
  CICADA_TOKEN=cicada_tk_<token> \
  DEVICE_ID=MAC_0123456789ABCDEF0123456789ABCDEF \
  bun run --cwd apps/relay diagnostic all

# 逐条命令冒烟测试
RELAY_URL=https://relay.example.com \
  DEVICE_ID=MAC_0123456789ABCDEF0123456789ABCDEF \
  CICADA_TOKEN=cicada_tk_<token> \
  bash apps/relay/scripts/debug-commands.sh ping,status

# 实时日志监控（支持按级别与 request_id 过滤）
./apps/relay/scripts/debug-logs.sh monitor --level error
```
