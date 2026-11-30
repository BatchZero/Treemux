# # 终端会话持久化 & AI CLI 感知 —— 竞品机制调研（除 t3code / Rex 之外）

调研时间：2026-11-30。所有开源仓库均已 shallow clone 到 `/tmp/research/survey/<name>/`（cmux、waveterm、wezterm、zellij、claude-squad、vibe-kanban、ghostty、tmux-resurrect、tmux-continuum、warp、warp-claude-plugin、emdash、crystal、repo_superset-sh_superset(Paradev)、repo_terragon-labs_terragon-oss）。网页抓取缓存在 `/tmp/research/survey/web/`。
标注规则：**[已验证]** = 在源码 / 官方文档中直接读到；**[推断]** = 由架构或行为推断，未在源码中逐行确认。

---

## 1. 总览对比表

| 产品 | 开源 | 平台 | 持久化机制（谁持有 PTY） | 远程机制 | AI 感知 | 通知 |
|---|---|---|---|---|---|---|
| **cmux** (manaflow-ai) | GPL-3.0-or-later（服务端组件 BUSL-1.1），29.0k★ | macOS(Swift/AppKit, libghostty 进程内) + iOS 伴生 + Rust `cmux-tui` 守护进程 | 默认：GUI 进程内 Ghostty PTY，退出即死；"Session restore" 仅恢复布局/cwd/scrollback(best-effort)/浏览器 + 用 hooks 记录的 session id 重新执行 agent 的 resume 命令。可选：`cmux local-tmux` / `cmux local-zellij` 让 tmux/zellij server 持有 PTY | `cmux ssh` → Go 守护进程 `cmuxd-remote`（`serve --stdio --persistent --slot`，按 slot 的 Unix socket + token；`pty.*` RPC；持久 PTY 跨本地重连/重启仍 IN PROGRESS）；`ssh-tmux`/`mosh-tmux`；SSH 反向 TCP relay + HMAC 让远端 `cmux` CLI 回调本地 app；Cloud VM / 多 Mac 用 `cmux-tui` Rust daemon（iroh/relay/WS/SSH） | 主信号：agent hooks（Claude 用 `--settings` 注入 wrapper；Codex/OpenCode/Pi/Amp/Gemini… 写各自配置）→ Unix socket `agent.hook.enqueue`，以 spawn 时注入的 `CMUX_SURFACE_ID` 绑定；辅助：tty→surface 映射、进程树（`proc_listchildpids`+`KERN_PROCARGS2`）、Vault 自定义 `detect.processName`；明确删除 title/mtime 启发式。状态机 `launching/idle/working/needsInput/ended` | OSC 9/99/777 + BEL（GhosttyKit action）+ hooks；pane 蓝环、侧栏未读、通知面板、macOS 桌面通知、`⌘⇧U` 跳转、notification hooks JSON（可按 agent kind/category 过滤） |
| **Warp** | 2026-04-28 开源客户端：AGPL-3.0（warpui crates MIT），66.2k★；服务器闭源 | macOS/Linux/Windows (Rust) | Session Restoration → SQLite（窗口/tab/pane 快照 + Blocks 输出），退出时进程全部结束（有 quit warning） | "Warpify" SSH extension → `~/.warp/remote-server` 伴生进程（文件树/编辑/索引/completions，不是 PTY 持有者）；旧版 tmux 方案已移除；legacy `warp_ssh_helper` 包装 ssh | 检测：从 block 的命令文本匹配命令前缀（`claude`/`codex`/…），解析 alias、跳过 `FOO=1` 前缀，再加用户配置正则；通知：Claude Code 插件 hooks → **OSC 777 `warp://cli-agent` JSON**；Codex/OpenCode 插件 | tab 状态图标 + 未读 badge、toast(≤2)、通知邮箱(mailbox)、桌面通知；Remote Control / Session Sharing 云端分享 |
| **Wave Terminal** | Apache-2.0，22.8k★ | 跨平台 Electron + Go | 本地：GUI 持有 PTY，无持久化 | Durable sessions（仅 SSH）：远端 Go "job manager" 进程 `setsid` 守护化，Unix socket + JWT/token 鉴权，CirBuf 环形缓冲离线期间输出，`wsh` 二进制安装到 `~/.waveterm/bin/wsh` 并按 semver 比较版本重传 | 自有 shell integration **OSC 16162**（A/C/M/D/I/R）；从 `C;cmd64=` 命令名识别 `claude`/`opencode`（显示 Claude 图标）；`wsh badge` 供用户 hook 调用 | BEL→bell badge；hook 驱动的语义 badge（按优先级 rollup） |
| **WezTerm** | MIT（GitHub API 显示 NOASSERTION），29.7k★ | 跨平台 Rust | mux server（`wezterm-mux-server` / `unix_domains` 自动拉起）持有 PTY **并在服务端维护 termwiz `Terminal`（含 scrollback、user_vars）**；客户端 `ClientPane` 通过 `get_lines/get_changed_since` 同步 | SSH domain（要求远端安装兼容版本 wezterm，`remote_wezterm_path`）、Unix domain（可配 `proxy_command`/`serve_command` 进 WSL）、TLS domain（SSH 引导取证书，断线自动重连）；`SSHMUX:` 域从 ~/.ssh/config 自动生成 | 无内建 agent 感知；提供 Lua API：`pane:get_foreground_process_name()`(tcgetpgrp+进程树)、`get_user_vars()`(OSC 1337 SetUserVar)、`get_semantic_zones()`(OSC 133)、`get_progress()`(OSC 9;4)、`has_unseen_output()` 供用户自写 tab 标题/图标 | 用户通过 `format-tab-title`/`wezterm.format`、`window:toast`? 等自行实现；无 agent 专用通道 |
| **Zellij** | MIT，36.4k★ | Linux/macOS Rust | zellij server 持有 PTY 并维护 VT 状态（Screen/TerminalPane/Scroll）；客户端仅渲染 | 内建 **web client**：`zellij web --start --daemonize --ip --port 8082 --cert/--ssl-key`，`zellij attach https://host:port --token [--remember --ca-cert]`，只读 `--watch`；`--server` 隐藏参数 | 无 | 无（可插件） |
| **tmux + resurrect/continuum** | ISC / MIT | Unix | tmux server 持有 PTY 与 VT 状态 | tmux 原生 ssh；iTerm2 `tmux -CC` 控制模式 | 无 | OSC 9/777、bell |
| **Claude Squad** | AGPL-3.0，8.9k★ | 跨平台 Go TUI | 每个 agent 一个 tmux session（git worktree）；现已加 daemon + web UI | tmux / ssh | **屏幕抓取**：`tmux capture-pane -e` + 字符串匹配（如 "No, and tell Claude what to do differently"），SHA-256 哈希判断是否更新 | TUI 内状态点 |
| **Vibe Kanban** | Apache-2.0，28.9k★（README 宣布 sunsetting） | Web(Rust+React) | 直接 spawn agent 进程于 worktree（非终端） | 无（自托管/云） | 进程退出 + 日志 | web 通知 |
| **Paradev**（原 Superset） | MIT，17.0k★ | Electron | **pty-daemon**：node-pty 守护进程经 Unix socket 持有 PTY；64KB 环形缓冲 replay-on-attach；守护进程升级时通过 stdio **继承 PTY master fd** 交接 | `paradev start --daemon` host service + relay；SSH 添加远端 host | hooks + command wrappers 写入 agent 配置（`~/.paradev/bin`，Paradev 环境变量外 no-op） | 桌面通知、Dock badge、workspace activity strip |
| **Emdash (Classic)** | Apache-2.0，6.3k★ | Electron node-pty | 本地由 app 持有；远端由 `emdash-workspace-server` Node daemon（Unix socket `~/.emdash/workspace-server/run/workspace.sock`，经 SSH streamlocal forward 接入）持有 PTY/agent | 自包含归档（linux-x64/arm64、darwin-arm64），`install.sh` 从 releases.emdash.sh 下载；ACP + TUI agent | hooks 写入 agent 用户配置（仅 app 内启动的 session 生效） | 应用内通知 |
| **Crystal** (stravu) | MIT，3.1k★，2026-02 弃用→Nimbalyst | Electron node-pty | app 持有 PTY，退出即死 [推断] | — | 无专门机制 | — |
| **Conductor** | 闭源（GitHub 404；已被 Meta 收购） | macOS 原生 app | app 直接在本机运行 agent（无沙箱、无 tmux），退出即死；"Big Terminal Mode: terminal sessions restore after restart"（重启命令而非进程）；Cloud workspace："Files and chat history survive sleep; running processes don't" | Cloud VM（Amazon Linux 2023，预装 tmux）；HTTP API | 会话状态 idle/working/errored（app 内），机制未公开 [推断：transcript/hooks] | app 内通知 |
| **Terragon** | 仓库 terragon-labs/terragon-oss 仅官网（Apache-2.0，263★） | 云端编排器 | 远程 cloud 后台 agent；已停止（"formerly known as"） | — | — | — |
| **Opcode (getopcode)** | 未能访问/未找到仓库 | macOS app [未验证] | — | — | — | — |
| **iTerm2** | GPL-2.0 | macOS | **Session Restoration**：作业运行在"long-lived servers"（独立于 iTerm2 的子进程），崩溃/升级后重连；scrollback 由 macOS NSWindow restoration 保存；⌘Q 默认杀掉作业（可改）；重启后作业不恢复 | tmux 控制模式 `tmux -CC`；SSH；Python API | OSC 1337 SetUserVar（键值字典可做字符串替换）、OSC 21337 Session Status（tab 圆点/副标题）、Triggers（按 job 过滤）；Claude Code 集成 = `~/.claude/settings.json` hooks + Python API `cc-status` + Workgroup | 桌面通知、badge、Session Status 面板 |
| **VS Code 终端** | MIT | 跨平台 / Remote | 进程重连(reload) / 进程复活(restart，用原 env 重新启动)；`terminal.integrated.enablePersistentSessions`、`persistentSessionScrollback`、`persistentSessionReviveProcess`；远端窗口时 pty host 位于 VS Code server [推断] | Remote-SSH 的 server 端 pty host | OSC 633 A/B/C/D/E/P（Cwd、HasRichCommandDetection）+ OSC 133 | 命令装饰/概览标尺；无 agent 专用 |
| **JetBrains 终端** | 闭源 | 跨平台 | 保存 tab/会话（名称、cwd、shell history），不保进程 | SSH 会话 | Shell integration（sh/bash/zsh/fish）用于命令历史 | — |
| **Kitty** | GPL-3.0 | 跨平台 | 无守护进程；`kitten @ detach-window/attach-window` 仅同一实例内 | — | 无 | OSC 99（点击可聚焦/回传序列）；remote control `--listen-on unix:` + `allow_remote_control`/`remote_control_password` |
| **Ghostty（上游）** | MIT，64.6k★ | macOS/Linux | GUI 持有 PTY；macOS `window-save-state` 只存 pwd/uuid/title/split 树，不存 scrollback 与进程；无 daemon/persistence 模式 | `+ssh` 包装（仅 terminfo/env 引导） | 无 agent 感知；但 VT 层已解析 OSC 133（prompt/command 边界 → `command_finished` 动作，带 exit code + duration）、OSC 9;4 进度、OSC 7501 program status（仅 libghostty-vt effect，GhosttyKit 未暴露） | OSC 9 / 777 / 99(kitty) / BEL → `GHOSTTY_ACTION_DESKTOP_NOTIFICATION` / `RING_BELL` |

---

## 2. 每个产品的详细条目

### 2.1 cmux（manaflow-ai/cmux）——与 treemux 最相关

**基本信息 [已验证]**
- 仓库 https://github.com/manaflow-ai/cmux，HEAD `310a2c8` (2026-11-29)，29,013★（`gh api`，2026-11-30）。语言 Swift。
- 许可证：`LICENSE` 第 1–25 行——主体 GPL-3.0-or-later；`web/`、`workers/ci-artifacts/`、`workers/iroh-v2/`、`workers/presence/`、`services/iroh-relay-minter/`、`cmux-tui/relays/cloudflare-do/` 为 BUSL-1.1（生产/自托管需商业许可）。
- 架构：**libghostty 进程内嵌入**，与 treemux 相同。`ghostty.h` 仅 `#include "ghostty/include/ghostty.h"`；`ghostty/` 是子模块指向 **fork** `manaflow-ai/ghostty`（`.gitmodules`），GhosttyKit xcframework 由 GitHub Actions 构建并按 SHA 固定（`docs/ghostty-fork.md`）。`ghostty_app_new()` 在 `Sources/GhosttyTerminalView.swift:994`（该文件 15,193 行，相当于 treemux 的 TerminalController）。
- 仓库体量极大：`Sources/` 数百个 Swift 文件，`CLI/cmux.swift` 单文件 3.5 万+ 行，另有 Go `daemon/remote`、Rust `cmux-tui`、`web/`(Next.js, BUSL)。

**持久化机制**
- 默认（普通 Ghostty PTY）[已验证]：`README.md` "Session restore"：退出时写版本化快照到 `~/Library/Application Support/cmux/`，恢复"窗口/workspace/pane 布局、工作目录、终端 scrollback（best effort）、浏览器 URL/历史"。原文："**cmux does not checkpoint arbitrary live process state.** Ordinary terminals, tmux, vim, shells… reopen as normal terminals."；`File > Reopen Previous Session` / `⌘⇧O` / `cmux restore-session [--from nightly|<path>] [--export]`；每个安装渠道（stable/nightly/rc…）独立快照；新版快照格式会被旧版拒绝。
- 恢复 scrollback 的实现 [已验证]：fork 增加 `ghostty_surface_read_screen_tail_vt`（有界 VT 字节缓冲，按物理行后缀格式化，不会在控制序列/UTF-8 中间截断）——`docs/ghostty-fork.md:1803–1840`（第 9 条）。
- Agent 会话恢复 [已验证]：`README.md` + `docs/agent-hooks.md`——hooks 把 session id / workspace id / surface id / cwd / pid / lifecycle / 脱敏后的启动命令写入 `~/.cmuxterm/<agent>-hook-sessions.json`；重启时 cmux 先重建布局，再执行 agent 原生 resume 命令（`claude --resume <id>`、`codex resume <id>`、`opencode --session <id>`、`pi --session <id>`、`amp threads continue <id>`…）。`terminal.autoResumeAgentSessions: false` 可关闭自动 resume。
- `cmux surface resume set --kind tmux --checkpoint work --shell "tmux attach -t work"`：给 surface 绑定自定义 resume 命令（前缀签名审批，绑定 cwd/env，敏感 env 被丢弃）。
- **本地活体持久化 = 外包给 tmux/zellij（opt-in）** [已验证] `docs/local-tmux.md`：`cmux local-tmux start|list|status|detach|attach|close|cleanup`，在 `~/.cmux/local-tmux` 起一个用户自有 tmux server（每用户一个 socket，目录 0700/文件 0600）；注册表记录 逻辑 session UUID + tmux server 随机"incarnation marker" + 不可变 `$N` session id + 创建时间，attach 时在同一 tmux 请求中校验 marker，server 重启后 "fail closed"；恢复时 attach 命令随快照携带，只在工作目录含 `TMUX= CMUX_LOCAL_TMUX=1` 标记时重放；历史限制 10,000 行；**不能跨越登出/重启/断电**（明确写出："cannot restore process memory, an SSH connection, or exact scrollback"）。`docs/local-zellij.md` 同理，私有 socket 目录 `~/.cmux/local-zellij`。
- 崩溃：`AppDelegate+CrashSessionSnapshotRemoval.swift` 等（有崩溃快照处理）；Agent Hibernation（`docs/agent-hooks.md`）——空闲后台 agent 超过 `maxLiveTerminals`(默认 12) 时 SIGTERM 其进程组，回到 tab 时用 session id 重新 resume。

**远程持久化机制** [已验证] `docs/remote-daemon-spec.md`（2026-07-18 更新）+ `daemon/remote/README.md`
- `cmux ssh <host>` 创建 remote-tagged workspace；本地探测远端平台（`uname -sm`），校验 **release-pinned `cmuxd-remote` 产物的 SHA-256**（app `Info.plist` 内嵌 manifest：asset URL + digest），缺失则上传，然后 `serve --stdio --persistent --slot <slot>`。产物覆盖 darwin/linux × arm64/amd64；`cmux remote-daemon-status` 可查看当前信任的 manifest 与 `gh attestation verify` 命令。
- 持久 daemon slot：`/tmp/cmuxd-remote-<uid>/cmuxd-<slot-hash>.sock`（鉴权 Unix socket）、`~/.cmux/daemon/<version>/<slot>/auth.token`(32B hex, 0600)、`daemon.lock`、`daemon.log`。stdio 桥只是代理；新的 `bridge_lease_id` 可驱逐旧桥而 **PTY hub 不动**。
- PTY 生命周期：本地 attach 创建/复用命名 `pty.*` session；本地 surface 关闭只 detach 附件，**PTY 进程与有界 scrollback 留在 daemon**；无附件时保持最后尺寸，由 idle TTL 回收；`cmux ssh-session-list/attach/cleanup`。
- 版本协商：daemon `hello` 握手 + capabilities；"Persistent SSH terminals require the `pty.session.persistent_daemon` capability before cmux will restore a saved remote PTY session ID after app relaunch"。**状态：M-011 "Detachable persistent cmux ssh PTY sessions" = IN PROGRESS**（DP-001~005 IN PROGRESS，DP-006 DONE）。
- PTY 尺寸："smallest screen wins"（多附件取 min cols/rows）。
- 传输：交互终端可走 **Mosh**（`cmux mosh` / `--transport mosh`，需本地 Mosh 1.4+ `--experimental-remote-ip`；cmux 不安装 mosh-server），SSH 始终承担 daemon RPC / relay / 上传 / 探测。`cmux ssh-tmux` / `cmux mosh-tmux`：终端内 tmux profile（`terminal_profile: shell|tmux`）。
- CLI relay（远端执行 `cmux` 回调本地 app）：后台 `ssh -N -R 127.0.0.1:PORT:127.0.0.1:LOCAL_RELAY_PORT`（TCP 而非 Unix forward，因为很多服务器禁 `AllowStreamLocalForwarding`），`-S none`、`ExitOnForwardFailure=yes`；地址写入 `~/.cmux/socket_addr`，每会话 `CMUX_SOCKET_PATH`；relay 需 **HMAC-SHA256 challenge-response 双向认证**，`~/.cmux/relay/<port>.auth`(0600)；`RemoteRelayCommandPolicy` 默认拒绝（白名单方法 + 参数 schema + workspace/controller generation 绑定），安全公告 GHSA-9vmv-3hjw-j28c。`cmuxd-remote` 以 `cmux` 名字调用时 busybox 式自动切到 `cli` 子命令；bootstrap 安装 `~/.cmux/bin/cmux` wrapper（也尝试 `/usr/local/bin/cmux`）。
- 多机/Cloud：`cmux-tui`（Rust）是另一套守护进程——`cmux-tui server start --session dev --iroh --remote-ws 127.0.0.1:8443`（iroh P2P / relay / WebSocket / SSH / Unix 多种 provider，设备密钥 + Noise 会话；`cmux-tui/docs/remote.md`）；Cloud VM 内 `serve --ws --auth-lease-file`，WebSocket 鉴权帧 + 二进制 PTY 帧（`daemon/remote/README.md` "Cloud WebSocket PTY transport"）。`docs/multi-machine-sessions.md`（草稿）描述 Mac↔Mac "My Devices"。

**AI 感知机制** [已验证]
- 设计文档 `docs/agent-session-tracking-spec.md`（"Single Source of Truth"）：
  - 绑定键 = `CMUX_SURFACE_ID`（持久、恢复时原样复用），spawn 时作为 **PROTECTED env** 注入（`TerminalSurface+StartupEnvironment.swift:45-62`），远程 shell 用占位符替换注入（`RemoteInteractiveShellBootstrapBuilder.swift:191-196`）。
  - hook 事件解析 surface 的顺序（`CLI/cmux.swift:22901-22935`）：① 显式 `--workspace/--surface` ② env `CMUX_SURFACE_ID` ③ **tty → surface**：agent 的控制 tty 对照 app 的 `debug.terminals` 表 ④ **进程树**：agent pid 落在某 surface 的 `top_level_pids` 下（`system.top`）。
  - 原则："Deterministic binding, no heuristics… Never from terminal-title string matching. Never from newest-file-by-mtime"；已删除 `AgentChatTranscriptService+TitleDetection.swift` 与 `kill(pid,0)` 轮询，改为 `DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit)` 事件驱动置 `ended`。
  - 状态机：`sessionStart→idle`；`userPromptSubmit|preToolUse|postToolUse|todoWrite→working`；`permissionRequest|askUserQuestion|exitPlanMode|notification→needsInput`；`stop→idle`；`sessionEnd→ended`；`subagentStop` 不变。
- 进程树实现：`Sources/CmuxTopSnapshot.swift:476-520`（`descendantPIDs` 用 `proc_listchildpids` 逐层展开）、`Sources/CmuxTopProcessArguments.swift:92`（`sysctl KERN_PROCARGS2` 取 argv/env）。Vault 自定义 agent 可配 `detect.processName`/`argvContains`（`docs/vault.md`）。
- Hook 安装矩阵（`docs/agent-hooks.md`）：Claude Code 由 `cmux-claude-wrapper` 用 `--settings` 注入（合并用户已有 `--settings`，`CMUX_CLAUDE_HOOKS_DISABLED=1` 关闭；远端通过 relay 同样注入，`daemon/remote/README.md` "Claude Code hooks"）；Codex 写 `~/.codex/hooks.json`+`config.toml`，或在 wrapper 中加 `--enable hooks --dangerously-bypass-hook-trust -c hooks.<event>=…`；OpenCode 插件 `~/.config/opencode/plugins/cmux-session.js`；Pi 扩展 `~/.pi/agent/extensions/cmux-session.ts`；Amp 插件；Gemini `~/.gemini/settings.json`；Cursor `~/.cursor/hooks.json`；Copilot `~/.copilot/hooks/cmux.json`；Factory(`droid`) `~/.factory/settings.json`；Antigravity(`agy`) `~/.gemini/config/hooks.json`；Kiro/Copilot/Kimi/Qoder/Muse/Rovo Dev/Grok/CodeBuddy 等亦有。`cmux hooks setup` 自动跳过 PATH 上没有的 agent。
- OSC 层（GhosttyKit action 回调，`Sources/GhosttyTerminalView.swift`）：`GHOSTTY_ACTION_RING_BELL` (3330)、`GHOSTTY_ACTION_PROGRAM_STATUS` (3341-3384，**OSC 7501**，来自 fork 的 C ABI：state working/done/blocked/error/clear，kind permission/question/auth，progress，id/app/title/msg)、`GHOSTTY_ACTION_PWD` (3559，OSC 7，附带 scrollbar 几何用于"跳到通知位置")、`GHOSTTY_ACTION_DESKTOP_NOTIFICATION` (3573，OSC 9/777/99 → `desktopNotificationIngress`)。
- 通知策略（`docs/notifications.md`）：`cmux notify [--desktop false] [--workspace/--surface]`、`cmux list-notifications/dismiss-notification/jump-to-unread`；效果位 `record/markUnread/reorderWorkspace/desktop/sound/command/paneFlash`；`suppressWhenAppFocused`、`suppressOnlyFocusedSurface`；`notifications.hooks`（stdin JSON → stdout JSON）附带只读 `agent{kind,category: turn-complete|needs-permission|idle-reminder,pending,isSubagent}` 与 `origin{kind: ssh-relay|cloud-vm|device-mac}`；Cloud/其他 Mac 的通知经 `cmux-tui` ledger 转发（`read_by` 按客户端记）。
- UI：竖排/横排 tabs（侧栏显示 git 分支、PR 状态、cwd、监听端口、最新通知文本）、pane 蓝环、`⌘I` 通知面板、`⌘⇧U` 跳最新未读、"Feed" 审批卡（侧栏内直接批准 Claude 权限）、Claude Code Teams 变原生 split、Task Manager/`system.top` 资源面板、Vault（agent 会话/checkpoint/fork）。
- 关于用户提到的 "cmux-checkpoint" / "surf"：当前树中 **不存在** `surf` 二进制与 `cmux-checkpoint` 命令 [已验证：`rg` 全库无匹配]；取而代之的是 `cmux vault checkpoint|checkpoints|fork`（`docs/cli-command-tree.txt:1485-1495`）与 `cmux local-tmux`。

**值得借鉴的 UX**：通知面板 + 未读跳转 + 聚焦即已读；`cmux notify` 永远可先 `command -v cmux` 探测再回退 `osascript`；用 scrollbar 几何把通知定位到对应输出行；Agent Hibernation；本地 tmux 作为"显式 opt-in 配置档"而非默认。

---

### 2.2 Warp

**基本信息 [已验证]**
- **开源状态已改变**：2026-04-28 博客 "Warp is now open-source"（https://www.warp.dev/blog/warp-is-now-open-source）——"Warp's source code is now available at github.com/warpdotdev/warp with an AGPL license"；OpenAI 为创始赞助方；`README.md`：`warpui_core`/`warpui` crates 为 MIT，其余 AGPL-3.0（`LICENSE-AGPL`）。`gh api`：66,176★，Rust，仓库 ~700MB，82 个 crates。服务器端（云 agent/Oz）不开源。
- 平台：macOS/Linux/Windows。

**持久化** [已验证] https://docs.warp.dev/terminal/sessions/session-restoration：窗口/tab/pane 与最近 Blocks 写入 SQLite（macOS `~/Library/Group Containers/2BBY89MBSN.dev.warp/Library/Application Support/dev.warp.Warp-Stable/warp.sqlite`），每次退出覆盖；进程不保留——`more-features/quit-warning`："Yes, quit, which will close all the Warp sessions and running processes"。源码 `app/src/persistence/mod.rs:120-121` 把 "Window/tab/pane snapshots and restored blocks" 归类为 session_restoration。Warp Drive（notebooks/workflows/prompts）是知识对象同步，不是 PTY 持久化；"Tab Configs" 保存/恢复 tab 的启动配置（命令+cwd）。

**远程** [已验证] https://docs.warp.dev/terminal/warpify/ssh：首次 SSH 连接弹出 "Install Warp's SSH extension" → 在远端 home 安装 companion server 到 `~/.warp/remote-server`（Preview 渠道 `~/.warp-preview/remote-server`），以后台用户进程运行、经既有 SSH 连接通信、不开网络端口、不需要 root；多个会话/窗口共享一个 server；扩展版本跟随 Warp 版本自动升级；要求 Linux/macOS、x86_64/aarch64、glibc ≥ 2.31、bash/zsh；安装脚本从 `app.warp.dev` 下载（无 curl/wget 则经 SSH 上传二进制）。**它的职责是文件树/编辑器/code review/索引/completions，不是 PTY 持有者**。旧版 "tmux-based Warpification" 已移除；legacy `warp_ssh_helper` 包装 `/usr/bin/ssh` 并接管 prompt（`warpify/ssh-legacy`）。

**AI 感知** [已验证]
- 检测：`app/src/terminal/cli_agent.rs:215-245` `command_prefixes()`（`claude`,`gemini`,`codex`,`amp`,`droid`,`opencode`,`copilot`,`pi`,`omp`,`auggie`,`agent`(Cursor),`goose`,`hermes`,`vibe`,`agy|antigravity`,`grok`,`kiro-cli|kiro`,`muse`…）；`detect(command, escape_char, aliases, ctx)`（504-540）取命令首个词、解析 alias、跳过 `env`/`FOO=1` 前缀；调用点 `app/src/terminal/view/use_agent_footer/mod.rs:359-400`——**输入是 "active block 的命令文本"**（Warp 自己接管输入框，所以能拿到精确命令），再回退到用户在 Settings 配置的正则（`settings_view/cli_agents_page.rs`）。不是进程树，也不是 OSC。
- 通知：Claude Code 官方插件 `warpdotdev/claude-code-warp`（`plugins/warp/hooks/hooks.json`：SessionStart/Stop/Notification(idle_prompt|agent_needs_input)/PermissionRequest/UserPromptSubmit/PostToolUse/StopFailure）→ `scripts/warp-notify.sh`：**`printf '\033]777;notify;%s;%s\007' "warp://cli-agent" "$BODY"`**，BODY 为 JSON（`build-payload.sh`：`{v, agent, event, session_id, cwd, project, query, response, transcript_path, summary, tool_name, tool_input, plugin_version, error_type, background_task_count, session_cron_count}`）；投递方式：Claude Code ≥ 2.1.141 用 hook 输出 `{"terminalSequence": "<seq>"}`，否则写 `/dev/tty`（`scripts/emit-terminal-sequence.sh`）。协议版本由 env `WARP_CLI_AGENT_PROTOCOL_VERSION` 协商（本地 tty 注入：`crates/warp_terminal/src/local_tty/unix.rs:388`；schema：`crates/warp_core/src/cli_agent_protocol.rs:6-42`，`CLI_AGENT_NOTIFICATION_SENTINEL = "warp://cli-agent"`）。Codex 用 `warpdotdev/codex-warp` 插件，OpenCode 用 `@warp-dot-dev/opencode-warp` 插件。
- UI：tab 状态图标（working/blocked/completed/errored）+ 未读 badge、右上角 toast（最多 2 个）、通知邮箱（All/Unread/Errors，键盘导航）、进入 tab 自动已读、agent toolbelt（Ctrl-G 富输入、code review、Remote Control 一键发布到云）。第三方 CLI agent **不出现在** Conversation Panel / Agent Management Panel（那两个只给 Warp 自家 agent 与 cloud runs）。

---

### 2.3 Wave Terminal（wavetermdev/waveterm）

**基本信息 [已验证]** Apache-2.0，22,762★，Electron(xterm.js)+Go，HEAD `9f1c967`(2026-10-05)。本地的 "waveserver" 即 app 内 Go 进程（`cmd/server`），GUI 持有本地 PTY。

**Durable sessions** [已验证] `docs/docs/durable-sessions.mdx`（v0.14 起）：**仅限 SSH 远程**；"Wave launches a lightweight job manager on the remote server… Keeps your shell process running independently… Buffers terminal output while disconnected… Survives Wave restarts"；shield 图标四态（Standard/Durable Attached/Detached/Awaiting）；配置层级 global `term:durable` → connections.json → block meta；状态 Exited/Lost/Failed to Start；关闭 block 即终止远端会话，离线时关闭的会在下次重连时清理孤儿会话。
- 实现：`pkg/jobmanager/jobmanager.go:31-52` `SetupJobManager(clientId, jobId, publicKey, jobAuthToken, readyFile)`；`jobmanager_unix.go:17-60` `daemonize`：`setsid`、stdin→`/dev/null`、stdout/stderr→`~/.waveterm/.../log`、`signal.Ignore(SIGHUP)`；`jobmanager.go:379-410` `MakeJobDomainSocket`：`/tmp/waveterm-<uid>/`(0700) 下监听 Unix socket；鉴权 = JWT 公钥 + job auth token（`mainserverconn.go:46-85` 双向 `AuthenticateToJobManager`/`authenticateSelfToServer`）；离线输出缓冲 = `pkg/jobmanager/cirbuf.go`（CirBuf，支持流控窗口）。
- 远端二进制 `wsh`（wavify 的继任者）：`pkg/wavebase/wavebase.go:66` `RemoteFullWshBinPath = "~/.waveterm/bin/wsh"`；安装 `pkg/remote/connutil.go:84-110`（`mkdir -p; cat > tmp; mv; chmod +x`，经 SSH stdin 流式写入）；版本检查 `pkg/remote/conncontroller/conncontroller.go:312-330`（`wsh version` 输出 `wsh v0.10.4` 或 `not-installed [os] [arch]`，semver 低于 Wave 版本则重装）；每客户端持久 socket `~/.waveterm/client/<clientId>/waveterm.sock`（`wavebase.go:188`）。官方 docs `connections.mdx`/`wsh.mdx`。
- 本地终端/WSL 不做持久化（docs 明说）。

**AI 感知** [已验证]
- 自有 shell integration **OSC 16162**（`aiprompts/wave-osc-16162.md`：`ESC ] 16162 ; command [;json] BEL`，A=prompt start、C=`{"cmd64"}` 命令开始、D=exitcode、M=元信息、I=input、R=重绘）。`frontend/app/view/term/osc-handlers.ts:28` `ClaudeCodeRegex = /^claude\b/`，`normalizeCmd` 去掉 `env `/`VAR=` 前缀；`isClaudeCodeCommand` (91-95)；在 `handleShellIntegrationCommandStart` (120-122) 设置 `claudeCodeActiveAtom` → tab 显示 Claude 图标与 "Claude Code Detected"（`term-model.ts:407-429`）。也识别 `opencode` 仅用于遥测。
- Badge：`docs/docs/claude-code.mdx`——用户在 `~/.claude/settings.json` 配 hook 调 `wsh badge bell-exclamation --color … --priority 20 --beep`；badge 聚焦即清除；tab 上按优先级 rollup。BEL → `setBadge({icon:"bell"})`（`termwrap.ts:246-259`）。
- 其他 OSC：7(cwd)、52(clipboard)（`termwrap.ts:174-190`）。

---

### 2.4 WezTerm（wezterm/wezterm）

**基本信息 [已验证]** Rust，29,744★，HEAD `b65608c`(2026-11-29)；许可证文件为 MIT（GitHub API 返回 NOASSERTION）。

**多路复用 = 自家 mux server** [已验证] `docs/multiplexing.md`：
- 概念 "multiplexing domains"：默认 local domain 管理窗口/tab；可配置 `unix_domains`（`name`、`socket_path`、`no_serve_automatically`、`skip_permissions_check`、`proxy_command`、`serve_command`、`local_echo_threshold_ms`），`config.default_gui_startup_args = {'connect','unix'}` 让 GUI 启动即 attach；`wezterm connect <domain>`。
- **服务端持有 VT 状态**：`mux/src/localpane.rs:115-120` `LocalPane { terminal: Mutex<Terminal>, pty, writer, … }`，`get_lines`/`get_changed_since`/`get_current_seqno` (202-220) 直接读服务端 `Terminal`（含 scrollback 与 `user_vars`）；客户端 `wezterm-client/src/pane/clientpane.rs:31-40, 301-318` `ClientPane { renderable: Mutex<RenderableState> }` 用 `hydrate_lines` 同步。因此断开再 attach 时屏幕与 scrollback 都在服务端（不像 tmux 那样只重放字节）。
- SSH domain：`ssh_domains = { {name, remote_address, username, remote_wezterm_path?, ssh_option?} }`；"**A compatible version of wezterm must be installed on the remote system**"；连接后 "attempt to spawn the wezterm multiplexer daemon on the remote host and connect via a unix domain socket"；自 20230408 起从 `~/.ssh/config` 自动生成 `SSH:` 与 `SSHMUX:` 域。`docs/config/lua/SshDomain.md:36`。
- TLS domain：`tls_clients{ remote_address, bootstrap_via_ssh }` + `tls_servers{ bind_address }`——先用 SSH 启动 mux server 并取证书，之后 TCP+TLS；断线自动用证书重连。Unix domain 还支持 `serve_command = {'wsl','wezterm-mux-server','--daemonize'}` 进 WSL1。
- 前台进程感知：`mux/src/localpane.rs:82-130` `CachedLeaderInfo`：`tcgetpgrp(fd)` + `LocalProcessInfo::executable_path/current_working_dir`，`PROC_INFO_CACHE_TTL` 缓存（注释提到 tcgetpgrp 700µs 会卡 tab bar）；Windows 用进程树最年轻子进程推断。Lua：`pane:get_foreground_process_info()/get_foreground_process_name()/get_tty_name()/get_user_vars()/get_semantic_zones()/get_progress()/has_unseen_output()`（`docs/config/lua/pane/*.md`）。
- 无内建 agent 感知/通知；可由用户用 `wezterm.on('format-tab-title')` + user_vars（OSC 1337 SetUserVar）或 `pane:get_lines_as_text()` 自行实现。

---

### 2.5 Zellij（zellij-org/zellij）

**基本信息 [已验证]** MIT，36,351★，Rust，HEAD `29fbeb1`(2026-11-27)，最新 0.46.1 (2026-11-24)。

**持久化** [已验证]
- 架构 `docs/ARCHITECTURE.md`：zellij server 的 PtyBus 读 PTY → Screen → TerminalPane（VT 解释 + Scroll 缓冲），客户端只渲染；`zellij-utils/src/cli.rs:55-56` 隐藏参数 `--server <socket path>`。
- **会话复活**（类似 tmux-resurrect，内建）：`zellij-utils/src/input/options.rs:357-384`：`session_serialization`(默认 true)、`serialize_pane_viewport`(默认 false)、`scrollback_lines_to_serialize`、`serialization_interval`；`zellij attach --force-run-commands`；`zellij action set-resurrection-command`（CHANGELOG 0.46.1 #5769）让程序自定义复活命令。只恢复布局/命令/视口文本，不保进程。
- **Web client / 远程 attach**（新）：`cli.rs:153-156` `Web(WebCli)`；`cli.rs:794-880` `zellij web --start|--stop|--status [--daemonize] [--ip 127.0.0.1] [--port 8082] [--cert --ssl-key(非 loopback 必需)] --create-token[--token-name] --create-read-only-token --revoke-token --revoke-all-tokens --list-tokens`；`cli.rs:546-568` `zellij attach https://host:port --token … [--remember(4 周)] [--forget] [--ca-cert] [--insecure]`；`cli.rs:592-600` `--watch`（只读跟随第一个客户端）、`--headless`。实现：`zellij-client/src/web_client/`（WebSocket、HTTP handlers、IPC listener）与 `zellij-client/src/remote_attach/`（auth、websockets）。
- 无 AI 感知。

---

### 2.6 tmux + tmux-resurrect / tmux-continuum

- tmux（ISC，50.7k★）：server 持有 PTY 与 VT/scrollback；`tmux -CC` 控制模式（iTerm2 集成）。
- **tmux-resurrect**（MIT）[已验证]：`save_command_strategies/{pgrep,ps,gdb,linux_procfs}.sh`——例如 `pgrep.sh` 用 `pgrep -lf -P "$PANE_PID"` 取 pane 前台命令全文；保存 session/tab/pane 布局、pid、cwd、命令到 `~/.tmux/resurrect/`；恢复只重跑**保守白名单**命令（`vi vim nvim emacs man less more tail top htop irssi weechat mutt`），`@resurrect-processes` 可加 `ssh psql`、`"git log"`、`~name`、`cmd->restore-cmd`、`*` 展开，`:all:` 危险；`@resurrect-capture-pane-contents 'on'` 用 capture-pane 存视口文本再回放；vim/nvim 有 SessionMaster 策略。
- **tmux-continuum**（MIT）[已验证]：`scripts/variables.sh`：`@continuum-save-interval` 默认 15 分钟，`@continuum-restore`（tmux server 启动时自动恢复，`~/tmux_no_auto_restore` 可临时禁用），`@continuum-boot`（登入自启 tmux：systemd 用户单元 `~/.config/systemd/user/tmux.service`，macOS launchd `~/Library/LaunchAgents/Tmux.Start.plist`，并对 iTerm/kitty/alacritty/Terminal.app 做启动集成脚本）。
- 结论：reboot 后只能"重跑命令"，不能恢复进程；与 cmux `local-tmux` 定位一致。

---

### 2.7 Claude Squad（smtg-ai/claude-squad）

[已验证] AGPL-3.0，8,891★，Go TUI，HEAD `070eb93`(2026-11-13)；现含 `daemon/`、`web/`(Next.js)。机制：每实例一个 tmux session（git worktree），attach 时创建 tmux client 并用 ptmx 转发（`session/tmux/tmux.go:270-300`，Ctrl-Q detach）。**状态检测 = 屏幕抓取**：`HasUpdated()` (204-268) `CapturePaneContent()`（`capture-pane -e` 保留 ANSI）→ `strings.Contains(content, "No, and tell Claude what to do differently")`（Claude）、`"(Y)es/(N)o/(D)on't ask again"`(aider)、`"Yes, allow once"`(Gemini) 判定 hasPrompt；SHA-256 哈希判断内容是否变化。状态枚举 `Running/Ready/Loading/Paused`（`session/instance.go:18-29`）。

### 2.8 Vibe Kanban（BloopAI）

[已验证] Apache-2.0，28,857★；README 顶部 "**Vibe Kanban is sunsetting**"。Web 应用（Rust + React），直接 spawn agent 进程于 worktree（`crates/services`），非终端，无 PTY 持久化意义。

### 2.9 Paradev（原 Superset，ParadevAI/Paradev）

[已验证] MIT，16,954★，Electron。**`packages/pty-daemon`**（`src/main.ts:1-17`）：`pty-daemon --socket=PATH [--buffer-bytes=65536]`，Node + node-pty；`--handoff --snapshot=… --socket=…`："PTY master fds are inherited via stdio; control fd is 'ipc'"（守护进程升级不丢会话）；`src/SessionStore/SessionStore.ts:26-36, 102-118`：每 session 64KB 环形缓冲 "replay-on-attach; in-memory only, never persisted"，"Larger scrollback is the renderer's xterm.js responsibility"；`snapshot.ts:1-20`：handoff 快照复用 wire framing。文档 https://docs.paradev.com/keep-agents-running："Agents in Paradev run in terminals that belong to a background terminal daemon, not to the app window. Closing the window, quitting the app, or installing an update does not stop them. When you open Paradev again, each terminal reattaches with its scrollback."；`paradev start --daemon` 让 host service 脱离桌面 app 持续可达（relay），`paradev stop` 停 host 但保留终端，`--terminals` 才杀。/agent-status："Paradev installs lifecycle hooks and command wrappers into each agent's config (entries in ~/.paradev/bin…)… hooks no-op outside Paradev terminals (they check for a Paradev-supplied env var)"；桌面通知、Dock badge。

### 2.10 Emdash Classic（generalaction/emdash）

[已验证] Apache-2.0，6,317★，Electron + node-pty 1.1.0（`apps/emdash-desktop/package.json:77`）。README："For agents that support lifecycle hooks, the app adds marked entries to the agent's user config… They do nothing outside sessions started in the app." 远程：`apps/workspace-server/docs/daemon.md`——per-user Node daemon `emdash-workspace-server serve --socket ~/.emdash/workspace-server/run/workspace.sock`（0700 目录）或 `--stdio`，`start/stop/status`（pid 文件），"spawn provider CLIs and PTYs"；`docs/client-connection.md`：桌面端通过 `openssh_forwardOutStreamLocal`（SSH streamlocal 转发）连 Unix socket，`reconnectingTransport` 重连后重新 attach topics；自包含归档 linux-x64/arm64、darwin-arm64（`docs/packaging.md`），`install.sh` 从 `https://releases.emdash.sh/workspace-server` 下载并校验 sha256。ACP（Agent Client Protocol）+ TUI agent 两种宿主方式。

### 2.11 Crystal / Conductor / Terragon / Opcode / Factory

- **Crystal**（stravu/crystal，MIT，3,128★）：README "Crystal Is Now Nimbalyst… Deprecated: February 2026"；Electron + `@homebridge/node-pty-prebuilt-multiarch`（`main/src/services/panels/cli/AbstractCliManager.ts`），进程归 app，退出即死 [推断]。
- **Conductor**（conductor.build）：闭源（`github.com/conductor-build/conductor` 404；无公开仓库）；页脚 "Conductor from Meta"（已被收购，"joining MetaSkip"）。FAQ [已验证]："Agents run directly on your system without sandboxing"；捆绑 Claude Code/Codex 于 `~/Library/Application Support/com.conductor.app/bin`；数据在 `~/Library/Application Support/com.conductor.app` 与 `~/conductor`。`reference/big-terminal-mode`："Terminal sessions restore after restart"（重启后恢复，但按其 cloud 文档口径是文件/聊天记录而非进程 [推断]）。Cloud workspaces（Amazon Linux 2023 沙箱，预装 tmux）："Files and chat history survive sleep; running processes don't."；HTTP API `GET /v0/sessions/{id}/status` → idle/working/errored。内部状态机制未公开 [推断：基于 transcript/hook]。
- **Terragon**：仓库 `terragon-labs/terragon-oss`（Apache-2.0，263★）描述："This is the website formally known as Terragon Labs. It **was** a remote background agent orchestrator for running Claude Code, Codex… in the cloud."（2026-02 后无更新）→ 云端产品，已停止。
- **Opcode (getopcode)**：本环境无法完成 TLS 连接，未找到公开仓库（`getopcode/opcode` 404）——**未验证**。
- **Factory droid**：仅作为被 cmux/Warp 支持的 CLI（`~/.factory/settings.json` hooks）出现，未单独调研。

---

### 2.12 iTerm2

[已验证] https://iterm2.com/documentation-restoration.html："Session restoration works by running your jobs within long-lived servers rather than as child processes of iTerm2. If iTerm2 crashes or upgrades, the servers keep going. When iTerm2 restarts, it searches for running servers and connects to them. The OS's window restoration feature preserves the content of your window, including scrollback history."；需开启系统窗口恢复且 "Prefs > General > Startup > Use system window restoration settings"；"**Quitting iTerm2 with Cmd-Q will terminate your jobs and they won't be restored**"（Advanced 可改）；"If you reboot, your jobs will terminate and not be restored"；未恢复进程的会话显示反色 "Session Restored" 横幅。
- tmux 控制模式（`documentation-tmux-integration.html`）：`tmux -CC`，iTerm2 退出/SSH 断开 tmux 继续，`tmux -CC attach` 重开同样窗口。
- 转义序列：OSC 1337 `SetUserVar=Ps1=Ps2`（base64 值，进入字符串替换字典，`documentation-escape-codes.html` SetUserVar 节）；**OSC 21337 `indicator=#rrggbb;status=text;status-color=#rrggbb`** 设置 tab 圆点/副标题（Session Status）；OSC 1337 `CurrentDir=`、`SetMark`、`StealFocus`；支持 FinalTerm OSC 133。
- Claude Code 集成（https://iterm2.com/claude-code-integration.html）：安装器启用 **Python API**，向 `~/.claude/settings.json` 加 hooks（`cc-status`，位于 iTerm2 配置目录的稳定路径），Session Status 工具显示每会话彩色点+标签（busy/working/idle，含后台任务未完成时保持 working），按优先级排序、点击跳转；"Claude Code Workgroup"（Diff/Code Review Peer 会话）；可选 Auto-Enter Workgroup 触发器——"The triggers filter on the claude job"；检测到 `settings.json` 被改写丢 hook 时提示重装。

### 2.13 VS Code / JetBrains / Kitty

- **VS Code** [已验证] https://code.visualstudio.com/docs/terminal/advanced："Process reconnection: When reloading a window… reconnect to the previous process and restore its content"；"Process revive: When restarting VS Code, a terminal's content is restored and the process is relaunched using its original environment"；设置 `terminal.integrated.enablePersistentSessions`、`persistentSessionScrollback`、`persistentSessionReviveProcess`。Shell integration（/docs/terminal/shell-integration）：OSC 633 A/B/C/D[;exitcode]/E;\<cmdline\>[;nonce]/P;Property=Cwd|IsWindows|HasRichCommandDetection，并兼容 OSC 133；Remote 窗口下 pty host 在 VS Code server 进程内（`terminal.integrated.localEchoExcludePrograms` 默认 `['vim','vi','nano','tmux']`）。
- **JetBrains** [已验证] https://www.jetbrains.com/help/idea/terminal-emulator.html："The terminal saves tabs and sessions when you close the project… preserves tab names, the current working directory, and even the shell history"；`settings-tools-terminal.html`："Shell integration: … properly keep track of your command history…(sh, bash, zsh, fish)"；不保进程。
- **Kitty** [已验证] https://sw.kovidgoyal.net/kitty/remote-control/：`kitty -o allow_remote_control=yes --listen-on unix:/tmp/mykitty`，`kitten @` 子命令（含 `detach-window/attach-window/detach-tab`，仅同一 kitty 实例的 OS window 间），`remote_control_password`；/kitty/desktop-notifications/：`OSC 99 ; metadata ; payload`（`i=`、`d=`、`p=body|title`，点击可聚焦并回传转义序列）；shell integration（OSC 133 prompt marks、cursor、title、sudo、ssh 引导）。无守护进程，退出即结束。

### 2.14 mosh / Eternal Terminal / abduco+dtach / dvtm

[已验证 官网] mosh.org：SSP over UDP， roaming/睡眠/断网可续，本地预测回显；"Mosh was designed from scratch and supports just one connection per mosh-server"；eternalterminal.dev：TCP 自动重连，"maintaining your tmux session even when the TCP connection dies"，并指出 "mosh … does not support native scrolling nor tmux control mode (tmux -CC)"。brain-dump.org：abduco 只做 attach/detach（`abduco -c name cmd`，`Ctrl-\` 脱离），dvtm 明确 "doesn't have session support built in. Use abduco instead"。它们解决的是"连接/终端分离"，不解决 GUI 退出后的 PTY 归属、无 scrollback 服务端模型、也无 AI 感知。

---

## 3. 按机制归类

### 3.1 会话持久化的典型架构

| # | 架构 | 代表 | PTY 持有者 | 退出/崩溃/重启 | 屏幕状态 | 优点 | 缺点 |
|---|---|---|---|---|---|---|---|
| A | **GUI 进程内 PTY + 快照重放/重跑** | treemux 现状、cmux 默认、Warp、Ghostty、VS Code revive、JetBrains、tmux-resurrect、Zellij resurrection | GUI | 退出即死；重启后恢复布局/cwd/scrollback 文本，agent 用 session id 重跑 resume | 客户端 VT，scrollback 以文本/VT 字节持久化后重放 | 零依赖、实现简单、与原生渲染一致 | 进程真的死了；SSH 连接、vim、dev server 无法恢复；"恢复"是幻觉 |
| B | **本地守护进程持有 PTY（GUI 只是客户端）** | WezTerm unix domain、Paradev pty-daemon、iTerm2 Session Restoration（long-lived servers）、Warp 旧 plan 无 | 本地 daemon（Unix socket） | GUI 退出/升级不影响；机器重启全丢 | 服务端持有 VT（WezTerm）或字节环形缓冲 replay（Paradev 64KB） | 真正的后台存活；可做 fd 交接升级（Paradev） | 需要守护进程生命周期/升级/鉴权；macOS TCC 归属问题（cmux 文档专门讨论 "Operation not permitted"）；重启后仍要靠 A 补充 |
| C | **外包给 tmux/zellij** | cmux `local-tmux`/`local-zellij`、Claude Squad、tmux-continuum、Wave(无)、iTerm2 `tmux -CC` | tmux/zellij server | 存活到登出/重启； resurrect 只重跑命令 | tmux 服务端 VT | 成熟、跨机器一致、用户已熟悉 | 双重 keymap/鼠标/图形协议冲突（Ghostty #424 讨论）；嵌套渲染损失；状态绑定要靠 tty/进程树 |
| D | **远端守护进程持有 PTY（SSH 场景）** | cmux `cmuxd-remote`、Wave job manager、WezTerm ssh/tls domain、Emdash workspace-server、Paradev host-service | 远端 daemon | 本地断网/关 app 不影响；远端重启全丢 | 服务端 VT（WezTerm）或环形缓冲（Wave/Paradev） | 真正的远程持久化 + 多客户端尺寸协商 | 二进制分发/版本/校验/鉴权/审计复杂（cmux 的 GHSA 公告即例） |
| E | **云 VM/中继** | cmux Cloud(cmux-tui + iroh/relay)、Warp Remote Control、Conductor Cloud、Terragon | 云端 daemon | 永久（计费） | 服务端 | 手机可看 | 成本、隐私 |
| F | **仅连接层保活** | mosh、ET、autossh | 仍是本地 ssh 的对端 shell（无 detach） | 客户端退出即结束（mosh-server 超时退出） | mosh 维护 SSP 屏幕状态同步 | 简单 | 不解决 app 退出 |

### 3.2 远程持久化的做法（可归纳为 4 个子问题）

1. **二进制投递与版本**：cmux — app 内嵌 manifest（URL+SHA-256），GitHub Releases 多平台产物 + attestation，按版本目录 `~/.cmux/daemon/<version>/`；Wave — `wsh` 单二进制到 `~/.waveterm/bin/wsh`，`wsh version` semver 比较后 `cat > tmp; mv` 覆盖；WezTerm — 要求远端已装同版本 wezterm（`remote_wezterm_path`）；Emdash — 自包含 Node 归档 + `install.sh` sha256；Warp SSH extension — 跟随客户端版本自动升级，glibc 门槛检测，无 curl 则 SSH 上传。
2. **鉴权**：Unix socket 文件权限（0700/0600）+ 随机 token（cmux、Wave、Emdash、Paradev）；JWT 公钥（Wave）；HMAC 挑战-响应（cmux relay）；TLS 证书经 SSH 引导（WezTerm）；设备密钥 + Noise（cmux-tui/iroh）。
3. **传输**：SSH exec stdio 作为管座（cmux/Emdash/WezTerm unix-socket over ssh）；反向 TCP forward（cmux relay 因 `AllowStreamLocalForwarding` 常被禁）；WebSocket/TLS（WezTerm、cmux Cloud、Zellij web、Paradev relay）；Mosh 仅承载交互 PTY。
4. **attach 语义**：多客户端 "smallest screen wins"（cmux、tmux）；无附件时保持最后尺寸、idle TTL 回收（cmux、Paradev）；scrollback：服务端 VT（WezTerm）vs 字节环形缓冲（Wave/Paradev/cmux "bounded scrollback"）。

### 3.3 AI 感知的检测信号类别

| 信号类别 | 代表产品 | 说明 |
|---|---|---|
| ① **Agent hooks → 本地 IPC**（最可靠、 richest） | cmux（Unix socket `agent.hook.enqueue`）、Paradev、Emdash、Conductor[推断]、Warp(Codex/OpenCode 插件) | 需要逐个 agent 适配（写 settings.json / plugin / extension）；以 spawn 时注入的 env（`CMUX_SURFACE_ID`、Paradev env）绑定 surface；tmux 内启动的 agent 环境变量来自 tmux server，需用 "attached client 的环境" 回溯（cmux 的 `claude-hook install` 做法） |
| ② **Hooks → OSC 转义序列**（零 IPC、远端可用） | Warp（`OSC 777;notify;warp://cli-agent;<json>`）、Wave（`wsh badge`）、cmux（兼容 OSC 9/99/777 + OSC 7501） | 仅需 PTY 字节流，天然跨 SSH；Claude Code ≥ 2.1.141 可用 hook 输出 `terminalSequence` 投递，否则写 `/dev/tty`；缺点：无结构化绑定（只能按 pane），需要协议版本协商（env） |
| ③ **Shell integration 命令边界**（prompt/command 开始/结束 + exit code） | Ghostty（OSC 133 → `command_finished`）、VS Code（OSC 633）、WezTerm（semantic zones/progress）、Wave（OSC 16162 `cmd64`）、iTerm2 | 可做 "回合结束" 通知与 tab 命令名，但不能区分 agent 的 working/needsInput |
| ④ **命令名/进程树识别 agent 种类** | Warp（命令文本 + alias）、Wave（`claude` 前缀）、cmux（`proc_listchildpids`+`KERN_PROCARGS2`，Vault `detect.processName`）、WezTerm（`tcgetpgrp`） | 用于图标/工具栏；需要 cwd/pid→surface 映射；cmux 的教训：别用 title/mtime 当真相 |
| ⑤ **屏幕抓取/正则** | Claude Squad、（cmux 已废弃的 title 检测） | 脆弱，仅作兜底 |
| ⑥ **统一 VT 协议** | **OSC 7501 Program Status**（Rex 提出，Ghostty 上游已实现解析器 `src/terminal/osc/parsers/program_status.zig`，spec 指向 https://www.superlogical.com/rex/docs/build/program-status；cmux fork 通过 `GHOSTTY_ACTION_PROGRAM_STATUS` 暴露到 app） | `state=idle|working|done|blocked|error`，`kind=permission|question|auth`，`progress`、`app`、`id`、`title`、`msg`；程序可用 `?` 查询终端是否支持（terminfo `Pst`） |

通知渠道：macOS UNUserNotification（cmux/Warp/Paradev/iTerm2）+ 应用内未读模型（cmux 通知面板、Warp mailbox、iTerm2 Session Status、Paradev activity strip/Dock badge）+ 声音/pane 闪烁 + 聚焦自动已读 + "跳到最新未读"快捷键。

---

## 4. 与 Ghostty / libghostty 直接相关的事实 [全部已验证于 `/tmp/research/survey/ghostty`，HEAD `1d15433`(2026-11-29)]

### 4.1 C API（`include/ghostty.h`）
- 读取屏幕文本：`ghostty_surface_read_text(surface, ghostty_selection_s, ghostty_text_s*)` (1265) + `ghostty_surface_free_text` (1268)；`ghostty_selection_s{top_left,bottom_right,rectangle}`，点 tag `GHOSTTY_POINT_ACTIVE/VIEWPORT/SCREEN/SURFACE` (473-478)，坐标 `EXACT/TOP_LEFT/BOTTOM_RIGHT`；`ghostty_text_s{tl_px_x, tl_px_y, offset_start, offset_len, text, text_len}` (465-472)。macOS app 自身用它取屏幕/视口文本（`macOS/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift:255-297`）。无 "VT 字节导出" 的上游 API（cmux fork 加了 `ghostty_surface_read_screen_tail_vt`）。
- 进程/身份：`ghostty_surface_foreground_pid` (1220)、`ghostty_surface_tty_name` (1221)、`ghostty_surface_process_exited` (1212)、`ghostty_surface_config_s{platform_tag, platform{nsview|uiview}, userdata, scale_factor, font_size, working_directory, command, env_vars[], initial_input, wait_after_command, context}` (524-537)。**Surface 必须绑定平台视图（NSView/UIView），没有 headless surface API**；`src/apprt/none.zig` 是无 UI 的 App（`Surface = struct {}`），仅用于测试/基准。另有无 PTY、无 apprt 的纯 VT 库 **libghostty-vt**（`src/terminal/stream_terminal.zig`，独立 `vt-X.Y.Z` 版本，`build.zig:11-12`），其 `Handler.effects` 含 `program_status`、`progress_report` 回调 (252-275)。
- 运行时回调：`ghostty_runtime_config_s{wakeup_cb, action_cb(app,target,ghostty_action_s), read/confirm/write_clipboard_cb, close_surface_cb}` (1115-1123)。
- 动作（`ghostty_action_tag_e`，1005-1034）：`DESKTOP_NOTIFICATION`(1005)、`SET_TITLE`(1006)、`PROMPT_TITLE`(1009)、`PWD`(1010)、`RING_BELL`(1025)、`SHOW_CHILD_EXITED`(1031)、`PROGRESS_REPORT`(1032，`ghostty_action_progress_report_s{state, progress -1..100}`)、**`COMMAND_FINISHED`(1034，`ghostty_action_command_finished_s{exit_code -1|0..255, duration ns}`)**。`COMMAND_FINISHED` 由 `src/Surface.zig:1194-1222` 的 `.start_command/.stop_command` 触发（来自 OSC 133 C/D 语义提示，`src/terminal/stream_terminal.zig:3844-4357` 测试可见 `133;D;1`、`133;D;-2;err=boom`）。**`GHOSTTY_ACTION_PROGRAM_STATUS` 不在上游 ghostty.h**，仅 cmux fork（`docs/ghostty-fork.md:125-144`，基于上游 commit `bae2c3cdb` cherry-pick + ABI）。
- OSC 支持：`src/terminal/osc.zig`——OSC 9（含 ConEmu 9;1..9;11，9;4 进度，9;5 wait input）、OSC 99 kitty 桌面通知 (169)、OSC 777、OSC 133 semantic prompt (21,48-49)、OSC 7/8、OSC 7501 program status (22,176-190,470)；配置 `desktop-notifications = true`（`src/config/Config.zig:3900-3902`，"OSC 9 or OSC 777"）。官方 VT 参考 https://ghostty.org/docs/vt/reference（列出 OSC 7/8/9/9;4/11/52…）。
- Shell integration：https://ghostty.org/docs/features/shell-integration；功能：prompt 处不确认关闭、新终端继承 cwd、prompt 重绘、Ctrl/⌘+三击选输出、prompt 处 bar 光标、`jump_to_prompt`、Alt+点击移动光标、`sudo` 包装、`ssh` 包装（默认关）。`GHOSTTY_SHELL_FEATURES` 取值 `cursor`、`cursor:steady`、`title`、`path`（把 `GHOSTTY_BIN_DIR` 加进 PATH）、`sudo`、`ssh-env`、`ssh-terminfo`（`src/shell-integration/zsh/ghostty-integration:259-338`、`bash/ghostty.bash:83-161`）。`ghostty +ssh` 是 ssh 包装，仅解决远端 terminfo/env 的"鸡生蛋"问题（https://ghostty.org/docs/features/ssh），**不是**持久化或多路复用。

### 4.2 持久化 / daemon 现状
- macOS `window-save-state = default|always|never`（`Config.zig:2280-2302`）只恢复 pwd/uuid/title/split 树：`SurfaceView_AppKit.swift:1892-1935` `CodingKeys{pwd, uuid, title, isUserSetTitle}`；**不恢复 scrollback，不恢复进程**。Linux 无官方会话恢复。
- 上游议题：
  - #424 "design: use cases 1. persistent sessions with multiplexers…" (2023-09)——摘要："**native multiplexing is a path preferred to be avoided**, but mitchell would love to enable these features in tools like Zellij"；提到 WezTerm mux "neither solves sessions persistence"。https://github.com/ghostty-org/ghostty/issues/424
  - #2010 "Daemon mode" (2024-07, closed/completed)：仅为 Linux GTK 预加载/single-instance 启动速度。https://github.com/ghostty-org/ghostty/issues/2010
  - #10219 "ghostty daemon doesn't start until a window is created" (2026-01)：用户自建 systemd 单元的激活问题，源码中无 daemon（`rg -i daemon src/` 无命中）。https://github.com/ghostty-org/ghostty/issues/10219
  - #12962 "Adds session & scrollback restore support on Linux" (PR, 2026-06, 当日关闭未合并；作者称官方立场是等 GTK 自己支持，见 discussion #12055)。https://github.com/ghostty-org/ghostty/pull/12962
  - #12870/#12869 "[codex] add surface attach/detach C API" (PR, 2026-05-31 关闭未合并)：提出 `ghostty_surface_attach/detach`，"renderer can be detached and reattached without tearing down the PTY/terminal state"。https://github.com/ghostty-org/ghostty/pull/12870
  - PR #1701 "wip - tcp: implement initial framework for running a tcp server with ghostty" (早期 wip，关闭)。
- cmux fork 对 GhosttyKit 的扩展（`docs/ghostty-fork.md`）：`ghostty_surface_read_screen_tail_vt`、`ghostty_surface_set_link_filter`、OSC 7501 → `GHOSTTY_ACTION_PROGRAM_STATUS`、`ghostty_surface_set_renderer_realized`（Darwin）、"Hidden macOS renderer reclamation"、"PTY reader and child lifecycle teardown"、"External redraw delivery and surface lifetime" 等——说明 **进程内嵌入时 renderer/surface 生命周期、隐藏 surface 回收、PTY 读线程拆除** 都需要 fork 级补丁。

---

## 5. 对 treemux 的启示（要点，非实施方案）

1. **"恢复"分层表述**：cmux 的措辞值得照搬——布局/cwd/scrollback 是"快照重放"，agent 是"用 session id 重跑 resume"，活体进程只能靠 daemon/tmux。UI 上要把这三件事分清，别让用户以为进程没死。
2. **本地活体持久化两条路**：(a) 自建本地 daemon 持有 PTY（Paradev/WezTerm 模式，真正解决；但 libghostty surface 需要平台视图，daemon 内无 headless surface——需 fork 或在 daemon 里只用 libghostty-vt/自写 VT）；(b) 显式 opt-in 的 `tmux`/`zellij` 配置档（cmux 模式，零风险、快速落地；需处理 keymap/鼠标/图形协议降级，以及用 "server incarnation marker + 不可变 session id" 防 attach 错会话）。
3. **远程**：参考 cmux 的"manifest 内嵌 SHA-256 + 多平台 Release 产物 + 版本目录 + 每 slot Unix socket + token"投递，和 "SSH 走管理面、Mosh 只走交互面" 的分层；若只做 tmux 则参考 `ssh-tmux` + "smallest screen wins"。反向 relay 的 HMAC 挑战-响应 + 方法白名单是必要的安全基线（cmux 有真实 GHSA）。
4. **AI 感知组合拳**：① 保留并强化 OSC 9/777/99/BEL（libghostty 已给 `GHOSTTY_ACTION_DESKTOP_NOTIFICATION/RING_BELL`）；② 用 **OSC 133 → `GHOSTTY_ACTION_COMMAND_FINISHED`**（上游已实现，带 exit code + duration）做"回合结束"兜底；③ spawn 时注入 `TREEMUX_SURFACE_ID` env，并提供 `treemux notify / hooks <agent> setup`（写 Claude `--settings`/hooks、Codex hooks.json、OpenCode 插件、Pi 扩展、Amp 插件、Gemini settings），hook 事件经 Unix socket 回传并以 env 优先、tty→surface、进程树（`proc_listchildpids` + `KERN_PROCARGS2`）为回退绑定——cmux 已踩过坑：**不要用 title/mtime 当真相**；④ 用 `ghostty_surface_foreground_pid/tty_name` + 进程树识别 agent 种类画 tab 图标；⑤ 可考虑实现 **OSC 7501 program status**（Rex 规范，上游 parser 已有；GhosttyKit 未暴露，需 fork 暴露或改用 libghostty-vt）。
6. **通知 UX**：未读模型（record/markUnread/desktop/sound/paneFlash 效果位）、聚焦即已读、`⌘⇧U` 跳最新未读、按 `agent.kind/category/isSubagent/pending` 过滤、`suppressWhenAppFocused`、通知携带 scrollbar 几何以跳回对应输出行；用 `command -v treemux && treemux notify … || osascript` 作为文档范式。
7. **会话 id 持久化**：agent resume 的关键是"稳定 surface id + hook 记录 session id + 脱敏启动命令"，并在 hooks 里处理 tmux 场景（环境变量来自 tmux server 而非当前客户端）。
8. **Agent Hibernation**（cmux）是差异化功能：靠 session id 可安全 SIGTERM 空闲 agent 并按需 resume。

---

## 6. 未解决问题清单

1. **libghostty 在 daemon 中无 headless surface**：上游 surface 必须绑定 NSView；要做 "本地 daemon 持有 PTY" 需确认是否能 (a) 在 daemon 进程里用 offscreen NSView/IOSurface 渲染或仅持有 VT（libghostty-vt 无 PTY/termio），或 (b) 接受 daemon 内用自写 VT（termwiz/自定义）。cmux fork 的 "Hidden macOS renderer reclamation / External redraw delivery" 说明进程内隐藏 surface 已需大量补丁。
2. **PTY master fd 交接**（Paradev 的 stdio 继承）在 Swift/XPC/launchd 场景下的可行性与 TCC 归属（cmux `local-tmux.md` 记录的 `Operation not permitted` 问题：daemon 的 responsible process 判定）。
3. **OSC 7501 的暴露路径**：上游只在 libghostty-vt 暴露 `program_status` effect，GhosttyKit 无 action；cmux 通过 fork 暴露——treemux 若不 fork 可否通过 `ghostty_surface_read_text` 或 APC/DCS 旁路获得，待验证。Rex 侧规范细节由另一调研覆盖。
4. **Claude Code hook 输出 `terminalSequence`** 的可用范围（≥2.1.141）与 `PermissionRequest` 等事件在各 agent 版本中的稳定性；Codex `notify`/hooks 的 `--dangerously-bypass-hook-trust` 取舍（cmux 文档）。
5. **Warp 的 "Agent Monitor/Agents panel"**：当前文档里第三方 CLI agent 明确不进 Agent Management Panel；用户提到的 "Warp Drive workflows" 与持久化无关——若需要可再查 Warp 源码 `app/src/terminal/cli_agent_sessions/listener` 的 OSC 监听实现（已定位未细读）。
6. **WezTerm 发布状态**（稳定版是否停更、仅 nightly）未核实。
7. **Opcode / Factory droid / Termius / Tabby / Hyper** 未深入（Opcode 站点本环境不可达）；Tabby/Hyper/Termius 预期均为 "GUI 持有 PTY、无持久化"[推断]。
8. **Emdash 的 "Emdash Classic" vs 新闭源版** 的差异、以及其 ACP 宿主是否保留 PTY 未验证。
9. **cmux 远程持久 PTY（M-011）** 仍 IN PROGRESS；其 `pty.session.persistent_daemon` 能力在最新 release 中是否已开启，需在 release notes/CHANGELOG 进一步确认。
10. **Zellij web client** 的 token 文件格式、TLS 终止方式与性能（iTerm2 的 tmux -CC 对照）未实测。
