# Context Meter (Antigravity Aux Pane MCP App)

常驻在 Antigravity 2.0 **右侧辅助栏（Side Pane）** 的实时上下文监控仪表盘：

- **精确 Token 遥测**：直接读取 `~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl` 最新真实 API 用量（`input_tokens + cache_read_tokens + output_tokens`），按文件 mtime 缓存，每 2.5 秒增量刷新。
- **双维度水位标尺**：同时展示 **性能水位**（1M 模型默认 200k / 200K 模型默认 100k，防 1M 窗口误判降智区）与 **硬窗口占比**。
- **零上下文污染**：后台轮询工具 `get_context_telemetry` 声明了 `visibility: ["app"]`，对模型完全不可见，不会增加任何 Token 开销。
- **实用功能**：自动追踪最新活跃会话 / 下拉框锁定任意历史会话、Token 增长折线图（标出 80% 压缩线与 compaction 点）、KV Cache 命中率监控、面板内一键调整上限（写入 `settings.json`）、以及带二次确认的一键 `/compact` 按钮。

## 打开方式

1. 点击右侧辅助栏（Side Pane）顶部的 **`+`** 菜单 → 选择 **`Context Meter`**（常驻不随聊天滚动）。
2. 或在左侧全局导航栏点击 **`Context Meter`** 全屏查看。
3. 或在对话里直接让 Agent 调用 `open_context_meter` 自动打开。

## 配置文件

- 阈值与模型上限配置：`~/.gemini/config/plugins/context-meter/settings.json`（也可在面板右上角 `⚙` 内直接调整）
- MCP 服务入口：`~/.gemini/config/plugins/context-meter/bin/context_meter_mcp.py`
- 界面单文件：`~/.gemini/config/plugins/context-meter/ui/app.html`
