# Antigravity Context Meter & Context Orb

一套面向 **Google Antigravity** 的实时上下文水位监控与一键压缩工具集，解决长对话注意力稀释（Context Rot / 防降智）问题，包含两个共享同一套配置与遥测逻辑的组件：

1. **`context-orb/` — macOS 原生悬浮加速球（`ContextOrb.app`）**
   - 置顶毛玻璃液面波动悬浮球 + 可折叠右侧仪表翼（实时展示当前 Token、单轮增量、性能水位、硬窗口占比与会话标签）。
   - **双击悬浮球一键触发真实 `/compact`**：自动识别当前焦点或绑定会话属于 **主对话** 还是 **`/btw` 侧边问答**，通过 Carbon `TIS` 临时绕过中文输入法，真实键入 `/compact` 并提交指令芯片，不篡改剪贴板。
   - **自动跟随对话切换**：通过 macOS Accessibility（`AXUIElement`）匹配当前 Antigravity 窗口内可见内容，在侧边栏切换对话或切换主对话/`/btw` 时自动同步，也支持单击悬浮球手动锁定任意会话。
   - **零依赖构建**：纯 Swift（AppKit + ApplicationServices + Carbon）单脚本编译。

2. **`context-meter/` — Antigravity 2.0 MCP App 侧边栏插件**
   - 常驻右侧辅助栏（Side Pane）或全局视图，每 2.5 秒增量读取 `~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl` 真实 API Token 用量与 KV Cache 命中率。
   - 后台轮询工具声明 `visibility: ["app"]`，**对模型零 Token 污染**。
   - 支持 `/compact` 后即时 `CHECKPOINT` 估算回落、Token 增长折线图、多会话对比切换与面板内动态调参。

---

## 防降智水位设计（性能上限 vs 硬窗口）

1M 硬窗口模型（如 Gemini / Claude 1M）不能等到 40%（400k）才压缩，绝对 Token 量到达 `160k ~ 200k` 后推理锐度与规则遵循度就会明显下滑。

因此本工具提供双标尺（可在悬浮球弹窗、插件设置或 `settings.json` 随时调整）：

| 模型硬窗口 | 默认性能上限 (`peak_budget_tokens`) | 🟢 满血区 (`<50%`) | 🟡 注意区 (`50%~80%`) | 🟠 建议 `/compact` (`80%~115%`) | 🔴 建议开新会话 (`>115%`) |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **1M 模型** | `200k` | `< 100k` | `100k ~ 160k` | `160k ~ 230k` | `> 230k` |
| **200K 模型** | `100k` | `< 50k` | `50k ~ 80k` | `80k ~ 115k` | `> 115k` |

---

## 快速安装与使用

### 1. 安装 Antigravity 侧边栏插件（`context-meter`）

`context-meter/ui/app.html` 已内置预构建产物，直接复制插件目录即可使用（依赖 Python 3 标准库，无需额外 pip 包）：

```bash
mkdir -p ~/.gemini/config/plugins
cp -R context-meter ~/.gemini/config/plugins/context-meter
```

然后在 Antigravity 中：
- 刷新或重启 MCP 插件（Plugins Manager 中启用 `context-meter`）；
- 点击右侧辅助栏顶部的 **`+`** → 选择 **`Context Meter`** 固定常驻。

如需自行修改并重新打包插件前端 UI（`ui-src/`）：

```bash
cd context-meter/ui-src
npm install
npm run build
```

### 2. 编译并启动 macOS 悬浮球（`context-orb`）

环境要求：macOS 13+、Xcode Command Line Tools（`swiftc`）。

```bash
cd context-orb
./build.sh
open ContextOrb.app
```

**开启 macOS 辅助功能权限（用于自动跟随窗口切换 & 双击触发 `/compact`）：**
1. 打开 **系统设置 → 隐私与安全性 → 辅助功能**；
2. 点击左下角 **`+`**，选中生成的 `context-orb/ContextOrb.app` 并打开开关；
3. 若重新执行 `./build.sh` 编译（ad-hoc 签名变化导致 macOS TCC 校验刷新），请先在辅助功能列表中选中 `ContextOrb` 点击 **`−`** 删除旧条目，再点 **`+`** 重新添加后重启应用。

---

## 目录结构

```text
.
├── context-orb/                     # macOS 原生悬浮球 (Swift)
│   ├── build.sh                     # 编译打包 ContextOrb.app
│   └── Sources/
│       ├── main.swift               # 浮窗生命周期、菜单栏状态项与后台轮询
│       ├── OrbView.swift            # 液面波动悬浮球 + 右侧毛玻璃仪表翼
│       ├── PopoverView.swift        # 单击弹出面板（会话切换、阈值预设、AX 诊断）
│       ├── Telemetry.swift          # transcript.jsonl 增量解析与 post-compact 估算
│       ├── AntigravityInspector.swift # macOS AXUIElement 窗口跟随与主/btw 输入框定位
│       └── CompactTrigger.swift     # Carbon TIS 切 ASCII + 真实键击触发 /compact
└── context-meter/                   # Antigravity 2.0 MCP App 插件
    ├── plugin.json                  # 插件元信息
    ├── mcp_config.json              # stdio MCP 启动配置
    ├── settings.json                # 共享模型配置与水位阈值（与悬浮球共用）
    ├── bin/context_meter_mcp.py     # Python 3 零依赖 MCP Server
    ├── ui/app.html                  # 预构建单文件 MCP App 前端
    └── ui-src/                      # 前端 TypeScript 源码与 esbuild 打包脚本
        ├── app.ts
        ├── build.mjs
        └── package.json
```
