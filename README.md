# Context Watching Ball · **防降智**上下文悬浮球

查看 **Google Antigravity** 和 **OpenAI Codex** 本地会话的上下文用量。跨平台版沿用原版的液面悬浮球和右侧仪表翼，性能水位、硬窗口占比和当前 Token 一眼可见。仪表翼的会话行标注 `Codex` 或 `Gemini`。不能等到模型主动压缩，这时候已经降智很久了

| 版本 | macOS | Windows |
| --- | --- | --- |
| **Antigravity 版（Gemini）** | 跨平台悬浮球、原生悬浮球、侧边栏插件 | 跨平台悬浮球 |
| **Codex 版** | 跨平台悬浮球 | 跨平台悬浮球 |

## 界面预览

| 悬浮球与右侧仪表翼 | 单击详情与会话切换面板 |
| :---: | :---: |
| <img src="assets/context-orb-wing.jpg" alt="悬浮球与右侧仪表翼" width="480" /> | <img src="assets/context-orb-popover.jpg" alt="单击详情与会话切换面板" width="290" /> |

## 安装跨平台悬浮球

打开 [GitHub Actions 的 Desktop builds](https://github.com/erdan745-ctrl/Context-watching-ball/actions/workflows/desktop.yml)，在最近一次成功运行的 **Artifacts** 下载对应系统的构建。

- **Windows 10/11 x64** 解压整个目录，双击 `ContextWatchingBall.exe`。程序需要同目录的运行库，请保留解压后的目录结构。
- **macOS 13+** 选 Apple Silicon 或 Intel。解压外层下载，再解压里面的应用压缩包，打开 `ContextWatchingBall.app`。Actions 构建未做 Apple 公证。

也可以安装 [Python 3.12](https://www.python.org/downloads/) 后在仓库根目录运行源码。

<details>
<summary>macOS 终端</summary>

```bash
python3.12 -m venv .venv
.venv/bin/python -m pip install -r desktop/requirements.txt
.venv/bin/python desktop/context_orb.py
```

</details>

<details>
<summary>Windows PowerShell</summary>

```powershell
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r desktop/requirements.txt
.\.venv\Scripts\python.exe desktop\context_orb.py
```

</details>

## 使用两个版本

1. 在 Antigravity 或 Codex 打开本地对话，发一条消息让客户端写入 Token 用量。
2. 右键悬浮球，在菜单里选 **Codex** 或 **Gemini**。从源码运行时，也可用 `--source codex` 或 `--source antigravity` 指定启动来源。
3. 单击悬浮球查看详情。保持 **活跃跟随** 会显示最近有用量记录的会话，点击列表中的会话可以锁定。球可以拖动，仪表翼右下角的箭头可折叠或展开仪表翼。
4. 在 Codex 模式可点 **打开 Codex 会话** 跳转到对应的本地桌面会话。跨平台版使用客户端的命令菜单压缩，在目标会话的输入框键入并执行 `/compact`。macOS 的 Antigravity 原生悬浮球另支持双击触发。

### 日志位置

| 来源 | macOS 默认目录 | Windows 默认目录 | 读取的数据 |
| --- | --- | --- | --- |
| Antigravity | `~/.gemini/antigravity/brain` | `%USERPROFILE%\.gemini\antigravity\brain` | 各会话的 `.system_generated/logs/transcript.jsonl` |
| Codex | `~/.codex` | `%USERPROFILE%\.codex` | `sessions/` 中的 `rollout-*.jsonl` 和 `rollout-*.jsonl.zst` |

可以从右键菜单选择 **选择日志目录** 指向其他位置。Codex 请选择包含 `sessions` 的目录，也可在启动前设置 `CODEX_HOME`。Antigravity 请选择 `brain` 目录，也可在启动前设置 `ANTIGRAVITY_BRAIN_DIR`。如果 Codex 在 WSL 中运行，可选择 Windows 能访问的 WSL 日志目录，例如 `\\wsl.localhost\Ubuntu\home\your-name\.codex`。数据随客户端写盘刷新，只有云端记录的会话不会出现在列表里。

### 如何看水位

- **当前 Token** Codex 使用最近一笔 `last_token_usage.total_tokens`，会话累计用量另行显示。Antigravity 使用最近一笔模型响应的输入、缓存读取及输出 Token，总览会标明压缩后的估算。
- **窗口占比** Codex 使用日志上报的模型窗口，窗口大小未知时显示 **—**。Antigravity 使用 `context-meter/settings.json` 中的模型档位，安装了侧边栏插件时优先使用插件的配置。
- **性能水位** 当前用量除以可调的提醒预算。Codex 默认 160k，Antigravity 由模型配置决定。默认在预算的 50%、80%、115% 或窗口的 25%、40%、60% 提醒，以较先触发者为准。可用详情弹窗的预设或右键菜单里的 **设置性能预算** 修改，这些阈值用于提醒，客户端自行管理上下文。
- **压缩后** Codex 保留上一笔读数并提示正在等待新的 Token 样本。Antigravity 收到 `CHECKPOINT` 后先显示估算，下一笔真实响应写盘后更新。

## Antigravity 的 macOS 原生组件

### 原生悬浮球

需要 macOS 13+ 和 Xcode Command Line Tools。在仓库根目录执行：

```bash
./context-orb/build.sh
open context-orb/ContextOrb.app
```

在 **系统设置 → 隐私与安全性 → 辅助功能** 中允许 `ContextOrb.app`。授权后可跟随 Antigravity 当前可见会话，双击触发主对话或 `/btw` 的 `/compact`。重新编译后若权限失效，从列表移除旧条目，再添加新生成的应用并重启。

### 侧边栏插件

需要 Antigravity 2.0 和可通过 `python3` 启动的 Python。插件附带打包好的页面。在仓库根目录执行：

```bash
mkdir -p ~/.gemini/config/plugins/context-meter
cp -R context-meter/. ~/.gemini/config/plugins/context-meter/
```

重启或刷新 Antigravity 的插件列表，启用 **Context Meter**，在右侧辅助栏用 **+** 添加仪表盘。插件内也可以调整 Antigravity 的模型预算。升级插件前可备份修改过的 `settings.json`。

## 开发

- [`desktop/`](desktop/) 跨平台悬浮球与 Codex 日志解析
- [`context-orb/`](context-orb/) Antigravity 的 Swift/AppKit 原生悬浮球
- [`context-meter/`](context-meter/) Antigravity 的 MCP 仪表盘、遥测解析及模型设置

GitHub Actions 在 Windows x64、macOS Apple Silicon 和 macOS Intel 上运行遥测测试，并打包、启动检查跨平台悬浮球。macOS 下也可用 `./context-orb/build.sh` 验证原生构建。

参考 [Codex 桌面端会话链接](https://learn.chatgpt.com/docs/app/commands#deep-links)、[Codex Token 用量定义](https://github.com/openai/codex/blob/main/codex-rs/tui/src/token_usage.rs)和 [Antigravity 上下文文档](https://antigravity.google/docs/learn/context-and-tokens/)。
