# Context Watching Ball · **防降智**上下文悬浮球

查看 **Google Antigravity** 和 **OpenAI Codex** 本地会话的上下文用量。跨平台版沿用原版的液面悬浮球和右侧仪表翼，性能水位、硬窗口占比和当前 Token 一眼可见。仪表翼的会话行标注 `Codex` 或 `Gemini`。不能等到模型主动压缩，这时候已经降智很久了

| 版本 | macOS 13+ | Windows 10/11 x64 |
| --- | --- | --- |
| **Codex** | 原生 `CodexContextOrb.app` | `ContextWatchingBall.exe` → Codex |
| **Gemini** | 原生 `ContextOrb.app`，另有 Antigravity 侧边栏插件 | `ContextWatchingBall.exe` → Gemini |

macOS 的两个版本直接使用仓库的 `OrbView.swift` 和 `PopoverView.swift`。Windows 使用从同一份 AppKit 界面导出的液面纹理，并在右键菜单中切换来源。

## 界面预览

| 悬浮球与右侧仪表翼 | 单击详情与会话切换面板 |
| :---: | :---: |
| <img src="assets/context-orb-wing.jpg" alt="悬浮球与右侧仪表翼" width="480" /> | <img src="assets/context-orb-popover.jpg" alt="单击详情与会话切换面板" width="290" /> |

## 下载和启动

打开 [GitHub Actions 的 Desktop builds](https://github.com/erdan745-ctrl/Context-watching-ball/actions/workflows/desktop.yml)，选最近一次成功运行，登录 GitHub 后在 **Artifacts** 下载对应构建。

- **macOS** 选 Apple Silicon 或 Intel。解压下载包和其中的应用压缩包，然后打开 `CodexContextOrb.app` 或 `ContextOrb.app`。Actions 构建采用临时签名。
- **Windows** 解压整个目录，运行 `ContextWatchingBall.exe`。右键悬浮球，选择 **监控 Codex** 或 **监控 Gemini**。保留可执行文件旁的运行库目录。

## 使用

1. 打开本地会话并发一条消息，让客户端写入 Token 用量。悬浮球可以拖动，仪表翼右下角的箭头可以展开或折叠。
2. 单击悬浮球查看详情。可以自动跟随，也可在列表中锁定特定会话。右键一次即可看到全部菜单选项。菜单靠近屏幕边缘时会调整打开位置。
3. 双击悬浮球或选择右键菜单的 **立即触发 /compact**。Codex 版打开监控的本地会话并选择客户端的内置压缩命令。请等会话空闲并保存草稿后再触发。读到客户端写入的压缩记录后，悬浮球显示 **已清理**。
4. **macOS** 首次使用双击压缩时，在 **系统设置 → 隐私与安全性 → 辅助功能** 中允许对应的悬浮球应用。若重新编译后权限失效，移除旧条目并重新添加。
5. **Gemini** macOS 原生版支持主会话和 `/btw`。Windows 请先打开监控的主会话，`/btw` 的压缩命令可从侧边问答的输入框执行。

### 日志和水位

| 来源 | macOS 默认目录 | Windows 默认目录 | 读取的数据 |
| --- | --- | --- | --- |
| Codex | `~/.codex` | `%USERPROFILE%\.codex` | `sessions/` 里的 `rollout-*.jsonl` 与 `rollout-*.jsonl.zst` |
| Gemini | `~/.gemini/antigravity/brain` | `%USERPROFILE%\.gemini\antigravity\brain` | 各会话的 `.system_generated/logs/transcript.jsonl` |

Codex 使用最近一笔 `last_token_usage.total_tokens` 计算当前用量，并使用日志报告的模型窗口。Gemini 使用最近一笔模型响应，收到 `CHECKPOINT` 后会先标注估算值。**性能水位**用可调的提醒预算计算，**硬窗口占比**用模型窗口计算。Codex 默认提醒预算为 160k。

如需自定义 Codex 日志路径，可以在启动前设置 `CODEX_HOME`。Windows 也可以右键选择 **选择日志目录**，Codex 请选择包含 `sessions` 的目录，Gemini 请选择 `brain` 目录。Windows 上的 WSL 日志需要指向 Windows 可访问的目录。

## 从源码运行

macOS 需要 Xcode Command Line Tools。在仓库根目录执行：

```bash
./context-orb/build.sh --codex
open context-orb/CodexContextOrb.app

./context-orb/build.sh
open context-orb/ContextOrb.app
```

Actions 编译的 Codex 应用包含 `zstd`。源码构建时，原生悬浮球从系统路径查找 `zstd` 来读取压缩会话。

Windows 安装 [Python 3.12](https://www.python.org/downloads/)，在仓库根目录的 PowerShell 执行：

```powershell
py -3.12 -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r desktop\requirements.txt
.\.venv\Scripts\python.exe desktop\context_orb.py
```

如果修改了原版悬浮球的绘制代码，可在 Mac 上运行 `./context-orb/export-windows-skin.sh` 更新 Windows 纹理。

## Antigravity 侧边栏插件

需要 Antigravity 2.0 和可通过 `python3` 启动的 Python。插件附带打包好的页面，在仓库根目录执行：

```bash
mkdir -p ~/.gemini/config/plugins/context-meter
cp -R context-meter/. ~/.gemini/config/plugins/context-meter/
```

重启或刷新 Antigravity 的插件列表，启用 **Context Meter**，然后在右侧辅助栏用 **+** 添加仪表盘。升级插件前可备份修改过的 `settings.json`。

参考 [Codex 桌面端会话链接](https://learn.chatgpt.com/docs/app/commands#deep-links)、[Codex 斜杠命令](https://learn.chatgpt.com/docs/reference/slash-commands)和 [Antigravity 上下文文档](https://antigravity.google/docs/learn/context-and-tokens/)。
