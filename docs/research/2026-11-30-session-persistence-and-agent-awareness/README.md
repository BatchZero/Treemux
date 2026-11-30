# 终端会话持久化与 AI 工具感知：竞品调研与实施建议

- 日期：2026-11-30
- 作者：pi（代 卡皮巴拉 调研）
- 分支 / worktree：`research/session-persistence-and-ai-integration` → `.worktrees/research+session-persistence-and-ai-integration`
- 基线：`main` @ `7ab1dbe`（`chore: release 0.0.31`）。调研期间 `main` 已前进到 `f0c34ff`（与本题无关的编辑器 / 性能合并），本分支只新增文档，合并不会有冲突
- 性质：**纯调研文档，未改动任何产品代码**

## 1. 摘要（TL;DR）

**问题**：对标 T3 Code、Rex 等产品，让 treemux 做到 (1) 关闭软件后本地/远程终端不中断；(2) 识别终端里运行的 AI 工具（Claude Code / Codex / pi / opencode …），显示图标与状态，并在任务完成 / 需要确认时通知。

**结论一：两个能力在架构上是同一件事——PTY 的所有权必须离开 GUI 进程。**
只要 PTY 还由 `Treemux.app` 持有，“恢复”就只能是重新启动命令（treemux 现状，也是 cmux 的现状）。认真做了持久化的产品（Rex、T3 Code、Paradev、WezTerm、iTerm2 Session Restoration）无一例外是“独立进程持有 PTY，GUI 只是显示器”；其中 T3 Code 与 Paradev 明确使用**原始字节回放 + 剥离查询序列**（T3 的 `sanitizeTerminalHistoryChunk`、Paradev 的环形缓冲；Rex 从其日志与符号推断同理），WezTerm / tmux 则在服务端再养一个屏幕模型——两条路都通，前者与 treemux 的 libghostty 渲染天然契合、开发量小一个数量级。上游 Ghostty 明确不做这件事（#424，相关 PR 被关闭）。**建议：自研一个极小的 `treemux-server` 守护进程（launchd 按需拉起、空闲退出）持有 PTY，GUI 里的 libghostty surface 以“启动一个 attach 客户端”的方式接入**（第 6.1–6.8 节）。远程按 L1（本地守护进程跑 ssh）→ L2（远端 tmux，自动探测）→ L3（自研远端 helper，后续立项）的阶梯推进。tmux 不作为本地默认引擎（macOS 默认没有、嵌套冲突、额外一层屏幕模型），但保留为远端引擎与用户自用场景。

**结论二：AI 感知这件事，行业标准已经出现了——OSC 7501 Program Status Protocol。**
Rex 公开发布的 7501 已被 **Claude Code（≥ 2.1.295）、Codex、pi、Qwen Code、Goose、Kiro CLI 原生实现**，程序自己上报 `idle / working / blocked / done / error`（含 `kind`、`progress`、一行 `msg`）。treemux **不需要往任何 AI 工具的配置里写 hook**，只需要“应答探测 + 解析序列”——而 libghostty 不暴露这两样（上游完整版把 `program_status` 列为 Unimplemented），**所以这件事同样落在守护进程身上**。两个需求在同一个进程里合流。零安装的另一条红利：Claude Code 靠 `TERM=xterm-ghostty` 已经把 treemux 认成 Ghostty，默认就会发 OSC 777 桌面通知（SSH 下有效），这条序列今天已经到达 treemux，只是没有接线。注意 tmux 内 Claude Code 不做 7501，而“SSH → tmux → claude”是本机的主要工作方式之一，所以标题 / 屏幕文本启发式是长期必需的兜底，不是过渡方案。

**结论三：treemux 今天离目标并不远。**
布局/工作目录的持久化、shell integration（OSC 133/7/标题）、`DESKTOP_NOTIFICATION` / `COMMAND_FINISHED` / `RING_BELL` 的 action 处理、`ghostty_surface_read_text` 都已存在；缺的是 (a) 把这些信号接进一个状态模型并画到 UI 上，(b) 把 PTY 移出 GUI。2026-04 那套“私有 OSC 777 协议 + hook 安装器 + 横幅”被整体移除的教训是：侵入式改用户配置与打扰式引导不可取；本方案全部基于零安装信号与公开协议，hook 只保留为 Settings 里显式 opt-in 的增强项（仅为 Claude Code / Codex 补“重启后恢复会话”）。

**建议路线（单人 + AI 编码的粗估）**

| Phase | 内容 | 工作量 |
|---|---|---|
| 0 | 零守护进程的 AI 感知 + 通知：接线 OSC 777/9/133/响铃/进度，标题归一化与工具识别，屏幕文本启发式，面板/标签/侧边栏徽标，系统通知 + Dock 角标，清理遗留 | 3–4 人日 |
| 1 | 本地会话守护进程 MVP：`treemux-helper`（server / attach）、字节回放 + 过滤、`PaneSnapshot.sessionID` 恢复、“后台会话”侧边栏分组、退出/关闭语义；同时落地 **OSC 7501** 消费端 | 8–11 人日 |
| 2 | OSC 7577 程序恢复（重启后 `claude --resume` 等）、守护进程侧进程识别、图标目录与“活动”视图、远程 L1/L2 | 6–8 人日 |
| 3 | `treemux` CLI（给 agent 用）、headless libghostty-vt、非 7501 工具的可选 hook | 4–6 人日 |
| 4+ | 远端 helper（L3）、libghostty fork 评估、Agent 原生 API 深度集成 | 另行立项 |

**需要你拍板的问题**见第 8.3 节（最关键的三个：退出时默认保留后台会话？远端是否默认自动启用 tmux？是否同意把 vendored libghostty 升级到 1.4.0）。

## 2. 调研范围与方法

**问题拆解**

“关闭软件后终端不中断”其实有五个层级，竞品宣传里经常混为一谈，本报告统一用下面的口径：

| 层级 | 含义 | 竞品里的叫法 |
|---|---|---|
| P1 | 关掉窗口但 App 进程还在 | T3 / Electron 系“关窗不退出” |
| P2 | 退出 App（Cmd-Q / 崩溃 / 升级重启）后会话仍在 | Rex、Paradev、WezTerm、iTerm2 Session Restoration |
| P3 | 断网 / 换网 / Mac 休眠后远程会话仍在 | 远端守护进程（Rex server / T3 runtime / cmuxd / Wave job manager）、tmux、mosh |
| P4 | 机器重启后进程仍在 | 任何本地方案都做不到（内核不再管这些进程） |
| P5 | 机器重启后把程序“原地复活” | tmux-resurrect / Zellij resurrection / Rex 的 OSC 7577 程序恢复 / cmux 的 agent resume |

“AI 工具感知”同样分层：身份识别（是哪个工具）→ 状态（working / blocked / done）→ 通知（系统通知 / 角标 / 声音）→ UI（面板 / 标签 / 侧边栏 / 活动视图）。

**调研对象与方法**

| 对象 | 方法 | 证据 |
|---|---|---|
| T3 Code（pingdotgg/t3code） | 浅克隆仓库（HEAD `a6c4d640`），读架构文档与关键源码 | `raw/t3code.md`（含文件路径 + 行号） |
| Rex（Superlogical） | 全部官方文档（`llms-full.txt` 13,039 行）+ 本机安装的只读实测（`launchctl` / `lsof` / `strings` / `otool` / SQLite 快照副本 / `rex` 只读命令） | `raw/rex.md` |
| 其它终端与编排工具 | 浅克隆 cmux / waveterm / wezterm / zellij / claude-squad / vibe-kanban / Paradev / Emdash / Crystal / tmux-resurrect / continuum / warp / ghostty 上游，闭源产品读官方文档 | `raw/survey.md` |
| 各 AI CLI | 本机二进制 / 源码 / 官方文档的只读检查（未启动交互会话、未发送 prompt、未改任何配置） | `raw/ai-cli-integration.md` |
| treemux 现状 | 通读 `main` 的终端 / 持久化 / 侧边栏相关源码与历史设计文档 | 第 4 节（含文件位置） |
| libghostty 能力边界 | 逐条核对 vendored `ghostty.h` 与上游 v1.3.1 / v1.4.0 / HEAD 源码（`Exec.zig`、`Surface.zig`、`stream_handler.zig`、`pty.zig`、`osc.zig`） | 第 5 节 |

**证据等级**：正文里凡是写“已验证”的，都在源码 / 文档 / 二进制里有直接证据，关键条目由我二次抽查（T3 的 `sanitizeTerminalHistoryChunk`、Rex 的 OSC 7501 规范原文、Ghostty 的 `env_override` 与 `foreground_pid` 实现、Claude Code 二进制里的探测日志字面量、上游 PR #14560 等）；写“推断”的是由架构推出的结论。

**没有做的事**（阅读结论时请记住）：没有在真机上跑 treemux GUI（`TERM_PROGRAM` 等环境值以源码为准，Phase 0 第一天实测）；没有让任何 AI CLI 真实运行（标题 / 通知的实际字节来自二进制与文档字面量）；没有抓 Rex 数据流的包（其回放方式为推断）； Opcode / Factory 等未能访问。

## 3. 竞品机制详解

> 三个小节分别对应 T3 Code、Rex、以及其它终端 / 编排工具。每条结论后的括号是证据位置；“已验证 / 推断”的口径见第 2 节。完整的子调研原始输出在 `raw/`。

### 3.1 T3 Code（pingdotgg/t3code）

> 证据：仓库 HEAD `a6c4d640`（2026-11-29）克隆至 `/tmp/research/t3code/repo`，行号均基于该 HEAD；元数据来自 GitHub API。完整子报告见 `raw/t3code.md`。

**定位与规模**：自述为 “The open-source control plane for coding agents”——**它不是通用终端，而是反过来“由 server 通过 SDK 直接驱动 agent”**（Claude Agent SDK、Codex app-server JSON-RPC、ACP、Cursor/Grok/Kiro/Pi/Muse 等 SDK），终端只是每个 thread 的附属物。MIT（仅源代码，名称/logo 是商标），84k stars，TypeScript monorepo（server ≈35 万行、web ≈38 万行、mobile ≈21 万行，2331 个测试文件），每天约 2 个 nightly 发版，是生产级代码。

**进程模型（已验证）**

```
t3 server (Node.js + node-pty)  ← 持有全部 PTY、provider 子进程、SQLite 状态；HTTP :3773 + WebSocket RPC
   ▲ 由 Electron 桌面端 spawn 为子进程 (ELECTRON_RUN_AS_NODE=1)     ▲ web / 手机 / 另一台电脑直接连接
   ▲ 或由 `t3 service install` 装成 launchd LaunchAgent / systemd user unit / 计划任务
```

- 终端仿真核心与 treemux 同源：Web/Android 用 **libghostty-vt 编成 WASM/JNI**（不含 kitty graphics），iOS 用 **GhosttyKit 的 fork**（`Yash-Singh1/ghostty` 分支 `t3code/custom-io-ordered-feed`，加了 `use_custom_io` / `ghostty_surface_feed_data` / `ghostty_surface_set_write_callback`，让 surface **不持有 PTY、由外部喂字节**——上游 GhosttyKit 没有这两个 API）。

**会话持久化（已验证）**

| 场景 | 行为 | 证据 |
|---|---|---|
| 客户端断开/重连 | PTY 归 server，客户端只是 viewer；再 attach 时 server 推 **快照（history 原始字节 + cwd/pid/cols/rows）+ 后续输出事件** | `packages/contracts/src/terminal.ts:338-362`、`Manager.ts:3636-3700` |
| **Re-attach 方式** | **字节回放（byte replay），不是 server 端屏幕模型**。server 不维护屏幕网格，只有 `BoundedTerminalHistory`（5000 行 / 8 MiB 双上限） | `Manager.ts:1034+` |
| 回放前的清理 | `sanitizeTerminalHistoryChunk` 剥掉 DA / DSR / CPR / DECRQM / XTVERSION / kitty `?u` / DECRQSS / XTGETTCAP 查询以及 OSC 10/11/12、OSC 4 调色板查询（注释原话：*replaying queries triggers fresh replies without visual value*）；`neutralizeInheritedHistory` 负责退出备用屏幕、重置鼠标/括号粘贴/kitty 键盘模式 | `Manager.ts:1258-1360`、`1524+` |
| 桌面 App 退出（Cmd-Q） | `before-quit` → `stopAllPoolInstances` → 对子 server **SIGTERM**（5 s 后 SIGKILL）→ PTY 全部死亡 | `DesktopApp.ts:164-175`、`DesktopLifecycle.ts:284` |
| 桌面 App 只关窗口（macOS） | `window-all-closed` 不退出（仅非 darwin 才 `app.quit`）→ server 仍在，会话仍在（等价于第 6.1 节的方案 E） | `DesktopLifecycle.ts:296-306` |
| 真正后台常驻 | `t3 service install`：macOS LaunchAgent（`RunAtLoad`、`KeepAlive`、`ProcessType Interactive`、`ExitTimeOut 90`）、systemd user unit（`Restart=always`、`KillMode=mixed`）、Windows 计划任务 | `apps/server/src/cloud/bootService.ts:104-207` |
| server 重启 / 机器重启 | PTY 不保；只有 scrollback（原始 PTY 字节）追加落盘在 `~/.t3/userdata/logs/terminals/*.log`，重开终端时作为“继承历史”回放到新 shell 之前 | `Manager.ts:2136-2160`、`2440-2475`、`3480-3500` |
| “单 home 单 owner” | 同一 T3 home 只能被一个 server 持有（SQLite 锁）；桌面端遇到后台服务占用时**直接报错**要求卸载服务或换 home | `DesktopHomeOwner.ts:38-137` |

**远程 SSH（已验证，是 warpify 式的“远程 helper”而非 tmux）**：自举脚本在远端 `~/.t3/runtime/versions/<ver>/` 下载自包含 tarball（约 70 MB，平台仅 darwin-arm64 / linux-x64 / linux-arm64），`nohup t3 serve --host 127.0.0.1 --port <p>` 只绑 loopback，本地 `ssh -L` 转发（可复用用户的 ControlMaster）；`managed` 文件区分“自己拉起的”与“本来就在跑的”server；**桌面端断开时会 kill 掉自己拉起的远端 server**（`packages/ssh/src/tunnel.ts:471-595, 1035, 1097-1127`）——即用桌面端的 SSH 环境时，退出 App = 远端 agent 一起死；想常驻要在远端 `t3 service install`。没有 SFTP 实现，文件读写走远端 server 的 HTTP RPC。

**AI 工具识别与通知（已验证）**

- **状态来自协议事件**，不是终端探测：Claude 走 Agent SDK 的 `query({ prompt, canUseTool, resume, includePartialMessage… })`（`ClaudeAdapterV2.ts:1886-1896, 2704-2720`），Codex 走 app-server（`CodexAdapterV2.ts:100-102`）。run 状态：`preparing | queued | starting | running | waiting | completed | interrupted | failed | cancelled | rolled_back`；需要用户介入的事件为 `pendingRuntimeRequest{kind: approval | user_input | dynamic_tool_call | auth_refresh, blocking, userOnly}`（`contracts/orchestrationV2.ts:773-785, 2481-2489`）。
- **终端内的“感知”只有进程树轮询**：每约 1 s（失败指数退避至 60 s）执行一次 `ps -eo pid=,ppid=,comm=`（或 Rust `resource-monitor` 的快路径）并对整台机器的进程表做一次快照共享给所有终端，再用 `ps -o tpgid=` 取前台进程组；`deriveSubprocessInspectResult` 从 shell PID 出发找子进程，排除 `exec cmd` 替换掉 shell 的情况、排除提示符主题 fork 出来的无子进程同名 shell helper（`Manager.ts:852-913, 1956-2021`）。结果只是 `{hasRunningSubprocess, childCommand}`：**用进程名当 tab 标题 + 一个青色脉冲小图标，没有 Claude/Codex 的专门图标映射**（`ThreadStatusIndicators.tsx:789-858`、`PersistentThreadTerminals.tsx:101, 316`）。
- **完全没有 shell integration**：全仓库没有 OSC 133/633/7/1337 的注入或消费；终端 env 设 `TERM_PROGRAM=t3code`，并**剔除 `TMUX/TMUX_PANE/STY/WINDOW/ZELLIJ*`**（这些变量会让工具误以为自己在多路复用器里）；fish 会加 `no-query-term` 避免 fish 4.1+ 等 DA1 应答 10 s（`Manager.ts:134-146, 1743-1793`）。
- **通知**：`ThreadNotificationCoordinator` 观察所有环境的 thread → 系统通知（浏览器 `Notification` API，`silent: true`，tag 去重）+ 应用内 toast + 两种提示音（完成 / 需要输入）+ 徽标（Electron `app.setBadgeCount` → macOS Dock）；前台且聚焦时走 toast，点击跳转；设置项 `notificationMode: off | notifications | sound | notifications-and-sound`（`apps/web/src/components/ThreadNotificationCoordinator.tsx:59-230`）。
- **聚合状态的优先级**值得照抄：`approval > input > request > connecting/reconnecting/offline > waiting > preparing > working > failed/limited > ready`（`apps/web/src/components/Sidebar.logic.ts:933-1018`）。
- **per-tool 图标**定义在各 provider 包里（内联 SVG path，light/dark 两套），注册表在 `packages/client-runtime/src/providerClients.ts:31-66`；用在 thread 行/模型选择器，**与终端 tab 无关**。
- server 升级后的 agent 续跑：`continueThreadsAfterServerUpdate` + 最多重试 3 次 + 阻塞中的请求不自动继续（`ProviderRuntimeRecoveryService.ts:447-500, 1005-1045`）。

**对 treemux 的启示**

1. **字节回放 + 查询过滤是被 84k star 的生产产品验证过的路线**（尽管它们用于“客户端重连”而非“server 重启”）。`sanitizeTerminalHistoryChunk` / `neutralizeInheritedHistory` 可以几乎逐行翻译成 Swift；treemux 的场景要多过滤 OSC 52 `?`（否则附着瞬间弹剪贴板授权框）和 `CSI … t` 类尺寸查询。
2. **“继承历史”是重启后的好体验**：新 shell 启动前先把上次日志的尾部回放出来（T3 在重开终端时读磁盘日志），用户不会“一觉醒来屏幕一片空”。
3. **进程树感知是最小可行信号**，而且 T3 自己也只做到“显示进程名”。treemux 在它之上加一张 `basename → 工具图标` 表就能在“终端内识别”这一项上超过 T3；而且 libghostty 1.4.0 直接提供了 `ghostty_surface_foreground_pid`（见第 5 节），不需要像 T3 那样 spawn `ps`。
4. **桌面端退出会杀掉自己拉起的 server / 远端 server**，这与“关掉 App 会话不中断”的诉求正好相反（T3 的文档因此把 `t3 service install` 作为无人值守的官方解法）。treemux 应该反过来：守护进程默认不随 App 退出，并且 GUI 永远“连接已有守护进程”而不是要求独占所有权（避免 T3 的“单 home 单 owner”式报错）。
5. T3 证明了**给 GhosttyKit 打补丁（custom I/O）是可行且值得的**：surface 不再需要 PTY，GUI 可以直接连守护进程喂字节。这是 treemux 在 Phase 2 之后可以考虑的优化项（需要维护一个 Ghostty fork 的 xcframework）。
6. T3 的 env 清理（剔除 `TMUX`/`STY`/`ZELLIJ*`）应写进 treemux 守护进程的 spawn 逻辑：从 tmux 里启动的 Treemux 现在会把这些变量带给所有子进程。

### 3.2 Rex（Superlogical）

> 证据：公开文档（`https://www.superlogical.com/rex/docs/llms-full.txt`，13,039 行）+ 本机安装实测（`/Applications/Rex.app` 0.1.0-preview.37；Rex Server 0.1.0-preview.25，API revision 24）。只读命令：`ps`、`launchctl print`、`lsof -U`、`otool -L`、`strings`、`assetutil --info`、`rex ls / session inspect / block inspect / block call process|program_status|program_resume_records / capture / api list / server status` 等。证据文件在 `/tmp/research/rex/`。

**一句话**：Rex 是把 **tmux 的“server 持有 PTY、client 只是显示器”模型用现代技术栈重做了一遍**，再叠加一层给 AI 程序用的自报状态协议。它的持久化能力不是因为“终端跑在后台”，而是因为 **PTY 的所有者是一个不随 GUI 退出的进程**。

**进程模型（本机实证）**

```
launchd (PPID 1)
 ├─ rex server run --listen unix:///Users/<me>/Library/Application Support/rex/server.sock
 │     --max-sessions 64 --max-blocks 1024 --max-windows 64 --max-panes 64 …    ← Go，launchd LaunchAgent
 │    └─ /usr/bin/login -flp <me> /bin/bash --noprofile --norc -c '… exec -a "-$name" -- "$@"' … zsh   × N（PTY 由 server 持有）
 └─ /Applications/Rex.app/Contents/MacOS/Rex                                        ← GUI，瘦客户端
      └─ rex __internal ssh-tunnel ssh://<user>@<remote-host>
      │     └─ ssh -N -T -o ExitOnForwardFailure=yes -o StreamLocalBindUnlink=yes -o StreamLocalBindMask=0177
      │           -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -L "<本地 unix socket>:<远端 unix socket>"
      └─ rex server logs --follow
```

- **GUI 退出不影响 server（实证）**：server 日志 `09:03:18 Rex server ready …`；`10:12:20 data connection lost, waiting for resume` / `control connection lost, keeping client for reconnect`；`10:12:21 control opened`（GUI 重启后重新连上，server 进程未重启，终端全部保留）。客户端断开后 server **保留 client 60 秒**等待重连。
- server 二进制随 App 分发：`Rex.app/Contents/Helpers/Rex Server.rex` → 复制到 `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/<build>/Rex Server.app`（按 build 号分目录的稳定副本），再向 launchd `bootstrap` 一个 `gui/<uid>` 的 LaunchAgent（plist 是临时写出的，磁盘上不存在 → 注销/重启后需要 App 或 CLI 再次拉起）。App 设置里有 “Compatibility / Restart Server…” 用于升级换代，协议层有 **API revision 协商**。
- **IPC**：Unix socket（0600）上的 HTTP + WebSocket：控制流 `rex.control.v1`（JSON 帧），数据流 `rex.data.terminal.v1`（CBOR + zstd，推断）；准入方式是 **peer credentials（对端 uid）**；默认**不监听任何 TCP/UDP**；远程接入 = `ssh -L` 做 **Unix socket 转发**（或内置 Tailscale）。
- **渲染分工**：server 内为每个终端跑一个 **headless 的 libghostty-vt**（Go 绑定 `go.mitchellh.com/libghostty`，654 个符号；用于 `capture`/`format`（text / HTML / VT）、`modes`、进程与 OSC 解析、kitty graphics 中转），同时保留约 64 MiB 的**原始字节压缩 scrollback**并以字节流转发给客户端；客户端 `Rex.app` 自己内嵌 libghostty（Swift 包 `swift-ghostty` + Metal）做真正的渲染，并且维护了一个带 `PROGRAM_STATUS` action 的 libghostty fork。**客户端 attach = 字节回放**（文档：“restores all your sessions as-is with full history”）。

**会话恢复（server 重启 / 机器重启之后）**

- 状态库：`~/Library/Application Support/rex/servers/<server-id>/snapshot/snapshot.db`（SQLite，WAL）：`meta(clean_shutdown, host_id, server_build…)`、`sessions(id, position, label, revision, layout JSON)`（`session.view` 形态：windows → tiled 二叉 split 树 → blocks（cwd / size / theme / path_prepend））、`blocks(…, options BLOB, options_cipher)`，每个 block 另有 `state.json{pwd, process_cwd, size}`。日志实证：`restored saved sessions … sessions=2` → `starting restored blocks blocks=9` → `started restored blocks blocks=9 fresh_blocks=0`。
- **程序恢复三选一**（`features/session-restore`）：① 程序通过 OSC 7577 上报过恢复命令 → 重跑；② 命中 `detect` 规则（看前台进程命令行）→ 重跑；③ 否则在该 pane 的原 cwd 开一个 shell。失败一次不再重试。
- **内置信任规则**：`claude --resume <uuid>`（保留 44 个 flag / 丢弃 12 个）、`codex resume <uuid>`、`opencode --session <id>`、`pi --session <uuid>`、`copilot`、`crush`、`gemini`；可用 `rex.set("resume.trust.<x>", …)` 调整。规则模型 = 命令白名单 + flag keep/drop/refuse + 目录限制 + `except` 子命令 + 防 `npx <any>`。
- 空闲时 server **暂停 PTY 读取并把 scrollback 封存落盘**（`REXSEAL` 文件头，按进程密钥封装），重新 attach 时读回（推断自符号与日志）。

**远程主机**

- 不是 tmux：**远端跑同一个 Rex Server**（Linux / FreeBSD / Windows 版），本地客户端经 `ssh -L <本地 unix socket>:<远端 unix socket>` 连接（上面 ps 实测的那条 ssh 命令）；`rex server install ssh://host` 一键安装；Linux 的 personal server 随登出消失，需 `loginctl enable-linger`。`askpass` 走本地 socket 回传给 GUI。
- 迁移工具里提供“从 ghostty / tmux / zellij 导入”，但自身不依赖任何复用器。

**AI 工具识别（三层，已验证）**

| 层 | 机制 | 细节 |
|---|---|---|
| 进程级（程序无需配合） | server 侧读每个 PTY 的前台进程：`{pid, name, path, invoked_path, argv0, cwd, ancestors}` → `terminal.process_changed` 事件 | 用于 tab 标题、按程序名映射图标、恢复用的 `detect` 规则、端口发现。实测 `rex block call <id> process` → `foreground:{pid, name:"node", argv0:"pi", cwd, …}`，`ancestors:[zsh, login]` |
| **状态级：OSC 7501 Program Status Protocol**（公开规范） | 程序自报：`ESC ] 7501 ; state=working\|done\|blocked\|error\|idle\|clear [:kind=permission\|question\|auth][:progress=0-100][:app=<id>][:id=<path>][:title=<b64>][:msg=<b64>] ESC \` | 记录按 `id` 成树、每次 report 整体替换、限额 4096 B / 256 条；**working / blocked 在进程退出或下一个提示符（OSC 133;A）时清除，done / error 存活到用户查看**；feature detect：`OSC 7501;?` → 终端应答 `?:states=…:kinds=…`；terminfo `xterm-rex` 含 `Pst=\E]7501;%p1%s\E\\`。server 发 `program_status_changed / removed` 事件，`program_status` 方法可查询 |
| **恢复级：OSC 7577 Program Resume Protocol**（公开规范） | 程序自报恢复命令：`pid / time / argv(b64) / cwd` + `mac = SHA256(body + ":" + token)`；token 通过只给终端首个进程的 `OSC7577_TOKEN` 环境变量下发（每终端独立，禁止转发到 ssh / 容器 / 沙箱） | server 校验 mac / 时间（±60 s）/ pid 后落盘，再用信任规则二次裁决。Claude Code 通过 Rex 安装的 hook 上报 `claude --resume`；**Pi ≥ 1.6.1 原生自报（本机实证：`program_status → {"state":"working","app":"pi"}`，`program_resume_records → command:["<pi>","--session","<uuid>"]`）** |
| 传统信号 | OSC 9;4 进度、OSC 9 / 777 桌面通知、OSC 52 剪贴板、OSC 7 / 133（cwd / 提示符） | 都被 server 解析成 terminal block 的 15 个事件之一（`bell, child_exited, desktop_notification, progress_report, pwd_changed, title_changed …`） |

- Rex **明确放弃屏幕内容启发式**，文档原话：*“Tools that show many programs at once fall back to heuristics such as parsing window titles or matching screen contents … With this protocol the program that knows its state reports it.”*
- **图标**：`Rex.app/Contents/Resources/SuperBlockIcons_SuperBlockIcons.bundle`（`Assets.car` 857 条目、183 个名字）：`block-glyph-<program>`，含 claude、codex、opencode、gemini、copilot、cursor、crush、goose、grok、devin、kimi、kiro、junie、mistral、ollama、pi、droid、antigravity…，以及 shell / 编辑器 / 语言工具；映射表（进程名 → glyph）内嵌在二进制里；tab 上显示 0–5 个 pane 图标（设置 “Tab Icon Count”），支持自定义图标包。
- **通知与“注意力”UI**：Program Activity 设置按 working / blocked / error / done 四种状态分别配置——tab 指示（working 点、进度饼、needs-attention 点 + 消息）、**系统通知**（Rex 在后台时程序上报状态即发，点击跳到该 tab）、**Dock 角标**（需关注 tab 数，`RexDockTile.docktileplugin`）、**声音**（各状态独立音量）；侧栏 “Activity” 视图按 session 或优先级分组；`Mark as Unread` / `Mute`；OSC 9 / 777 → `RexUserNotificationRouter` + `UNUserNotificationCenter`。
- **给 agent 用的自动化面**：`rex` CLI（`new / ls / run / split / send / send-key / capture / wait / events / api call|list|describe / server install …`）、Lua 脚本与事件（`init.lua`、`rex.on(...)`）、Server API 102 个方法（自描述 JSON Schema、API revision、带 `seq` 的事件流、`session.view` + `revision` 的快照/增量模型、可撤销的关闭）；`rex skill setup` 向 Claude Code（skill + `~/.claude/settings.json` hook）、Codex（skill + `~/.codex/hooks.json`）、OpenCode / Pi（仅 skill）安装。终端 env：`TERM_PROGRAM=rex`、`REX_BLOCK`、`REX_SERVER`、`REX_BIN_DIR`（前置到 PATH）。

**对 treemux 的启示**

1. **架构与第 6 节推荐方案完全一致**：独立 server 持有 PTY、GUI 瘦客户端、Unix socket + 对端凭证、字节回放 attach。Rex 证明了这条路线在 macOS 上能做出顺滑的日常体验，也暴露了代价：server 版本协商、升级时“Restart Server…”、launchd 注册在注销后需要重建、TCC 归属变化。
2. **OSC 7501 / 7577 是公开协议，直接实现“消费端”即可接入现有生态**：7501 状态上报已被 Pi、Claude Code、Codex、Qwen Code、Goose、Kiro CLI 原生实现（零安装）；7577 恢复命令目前只有 Pi 原生上报，Claude Code / Codex 要靠 opt-in hook 补（见 6.17）。treemux 不必自己发明 `treemux:done` 这类私有协议（2026-04 被移除的那套就是私有协议），**采用公开协议还能顺带兼容其它终端**。注意：终端需要对 `OSC 7501;?` 做出应答，而 libghostty 对它不做任何事——这个应答只能由“看得见原始字节流”的一层来注入，也就是守护进程（或 libghostty fork）。
3. **“程序恢复”补上了“机器重启 / 远端重启”这块唯一守不住的拼图**：进程保不住时，用程序自己上报的 `claude --resume <id>` 之类的命令原地复活 agent 会话。Rex 的信任规则模型（白名单 + flag 过滤 + 目录限制 + token 校验 `SHA-256(body + ":" + token)` 防 `cat`/录屏注入）应原样借鉴。
4. **按进程名映射图标**（而不是靠标题或屏幕内容）是可维护的路线；183 个图标说明这张表可以长到很大，应做成可更新的资源文件而不是硬编码。
5. **状态生命周期规则**（working/blocked 在下一个提示符或进程退出时清除；done/error 保留到用户查看）与“按四种状态分别配置 tab / 通知 / 角标 / 声音”的设置结构可以直接借用。
6. **Rex 的 headless libghostty-vt 值得跟进**：treemux vendored 的 `libghostty.a` 里带了 `ghostty/vt/*.h` 头文件但**没有导出符号**（`nm` 查不到 `ghostty_terminal_new`），需要按上游 `zig build -Demit-lib-vt` 单独构建 `libghostty-vt`。有了它，守护进程就能在不写字符串解析器的情况下拿到屏幕文本（做后台 agent 状态识别、CLI `capture`）和带重排的屏幕快照。

### 3.3 其它终端 / 编排工具横向对比

> 证据：开源项目均 shallow clone 到 `/tmp/research/survey/<name>/`（cmux `310a2c8`、waveterm `9f1c967`、wezterm `b65608c`、zellij `29fbeb1`、claude-squad、vibe-kanban、Paradev、Emdash、Crystal、tmux-resurrect/continuum、warp、ghostty 上游 `1d15433`），闭源产品取官方文档；网页缓存在 `/tmp/research/survey/web/`。完整子报告（60 KB，含行号）见 `/tmp/research/survey/REPORT.md`。

#### 3.3.1 总览

| 产品 | 开源 / 体量 | 平台 | 本地持久化（谁持有 PTY） | 远程 | AI 感知 | 通知 |
|---|---|---|---|---|---|---|
| **T3 Code** | MIT，84k★ | Electron + Node server | server 持有；Cmd-Q 杀 server，`t3 service install` 才常驻 | 远端自包含 tarball + `ssh -L` | SDK/协议驱动；终端内仅进程树 | 系统通知 + toast + 声音 + 徽标 |
| **Rex** | 未发现公开源码 | Swift GUI + Go server | launchd 托管的 server 持有 | 远端同一 server + `ssh -L` unix socket | 进程树 + OSC 7501/7577 | 按状态配置的通知 / 角标 / 声音 / Activity 视图 |
| **cmux** | GPL-3.0（服务端组件 BUSL），29k★ | macOS Swift + libghostty（进程内）+ Go/Rust 守护进程 | **默认 GUI 持有，退出即死**；“Session restore”= 布局/cwd/scrollback 快照重放 + 用 hook 记录的 session id 重跑 agent 的 resume；活体持久化靠 **opt-in 的 `local-tmux` / `local-zellij`** | `cmuxd-remote`（Go，`serve --stdio --persistent`，Unix socket + token，PTY hub 留在远端，持久 PTY 仍在 IN PROGRESS）；mosh 仅承载交互面；反向 TCP relay + HMAC 供远端 CLI 回调 | hook → Unix socket，用 spawn 时注入的 `CMUX_SURFACE_ID` 绑定；回退 tty→surface、进程树；**明确删除了 title/mtime 启发式**；fork 暴露 OSC 7501 | 蓝环、未读、通知面板、桌面通知、`⌘⇧U` 跳转 |
| **Warp** | 客户端 2026-04 起开源（AGPL-3.0），66k★ | Rust | SQLite 快照（布局 + Blocks），**退出即结束全部进程** | “Warpify” SSH extension 是文件树/编辑伴生进程，**不持有 PTY**；旧 tmux 方案已移除 | 用 **block 的命令文本**匹配前缀（`claude`/`codex`/…，解析 alias、跳过 `FOO=1`）+ 用户正则；Claude Code 官方插件 hook → `OSC 777;notify;warp://cli-agent;<json>` | tab 状态图标 + 未读 badge、toast、通知邮箱 |
| **Wave Terminal** | Apache-2.0，23k★ | Electron + Go | 本地 GUI 持有，无持久化 | **Durable sessions（仅 SSH）**：远端 job manager `setsid` 守护化，Unix socket + JWT/token，CirBuf 离线缓冲，`wsh` 装到 `~/.waveterm/bin` 并做 semver 比较重传 | 自有 shell integration **OSC 16162**，从命令名识别 `claude`（tab 显示 Claude 图标）；`wsh badge` 给 hook 用 | BEL 徽标 + 按优先级 rollup 的语义 badge |
| **WezTerm** | MIT，30k★ | Rust | **mux server 持有 PTY 并在服务端维护 `Terminal`（含 scrollback）**，客户端按行同步 | unix domain（可配 `proxy_command` 进 WSL）、SSH domain（要求远端装同版本 wezterm）、TLS domain（SSH 引导取证书、断线自动重连） | 无内建；Lua API：`get_foreground_process_name()`（`tcgetpgrp`）、`get_user_vars()`（OSC 1337）、`get_semantic_zones()`、`get_progress()`、`has_unseen_output()` | 用户自写 |
| **Zellij** | MIT，36k★ | Rust | server 持有 PTY + VT 状态 | 新增 **web client**（`zellij web --start`，token 鉴权，`zellij attach https://…`） | 无 | 无 |
| **tmux + resurrect / continuum** | ISC / MIT | Unix | tmux server 持有 PTY 与 VT | 原生 ssh；iTerm2 `tmux -CC` | 无 | OSC 9/777、bell |
| **Paradev**（原 Superset） | MIT，17k★ | Electron + node-pty | **`pty-daemon`**：后台守护进程经 Unix socket 持有 PTY，**64 KB 环形缓冲 replay-on-attach**；**守护进程升级时通过 stdio 继承 PTY master fd 交接** | `paradev start --daemon` host service + relay | hook + 命令包装器写入 agent 配置（Paradev 环境变量之外为 no-op） | 桌面通知、Dock badge |
| **Emdash** | Apache-2.0，6k★ | Electron + node-pty | 本地 app 持有 | 远端 `emdash-workspace-server` Node daemon，经 SSH streamlocal forward 接入；自包含归档 + `install.sh` | hook 写入 agent 用户配置（仅 app 内启动的会话生效） | 应用内 |
| **Claude Squad** | AGPL-3.0，9k★ | Go TUI | 每个 agent 一个 tmux session | tmux / ssh | **屏幕抓取**：`tmux capture-pane -e` + 字符串匹配 | TUI 状态点 |
| **iTerm2** | GPL-2.0 | macOS | **Session Restoration**：作业跑在“long-lived servers”里而非 iTerm2 子进程；⌘Q 默认仍杀作业（可改）；重启不恢复 | tmux 控制模式 `tmux -CC`；Python API | OSC 1337 SetUserVar、**OSC 21337 Session Status**（tab 圆点/副标题）；Claude Code 集成 = hooks + Python API `cc-status` | 桌面通知、badge、Session Status 面板 |
| **VS Code** | MIT | 跨平台 | 进程重连（reload）/ 复活（restart，用原 env 重启） | Remote-SSH 的 server 端 pty host | OSC 633 A/B/C/D/E/P + OSC 133 | 命令装饰 |
| **Ghostty（上游）** | MIT，65k★ | macOS / Linux | GUI 持有；`window-save-state` 只存 pwd/uuid/title/split 树 | `+ssh` 仅解决 terminfo/env 引导 | VT 层已解析 OSC 7501，但 GUI 层列为 “Unimplemented”，未暴露给嵌入方 | OSC 9 / 777 / 99 / BEL |

#### 3.3.2 与 treemux 最相关的几个结论

1. **与 treemux 技术栈最接近的 cmux 并没有解决“本地活体持久化”**：它的默认模式与 treemux 现状相同（进程内 libghostty 持有 PTY，退出即死），活体持久化是 opt-in 的 tmux/zellij 配置档，真正的 daemon 只做远程（且仍在开发中）。它的 “Session restore” 做得很诚实——文档原话 *“cmux does not checkpoint arbitrary live process state”*——值得借鉴的是**把“布局/scrollback 快照重放”“agent 用 session id 重跑 resume”“活体进程”三件事在 UI 上分开表述**。
2. **“本地 daemon + 字节环形缓冲回放”已有先例**：Paradev 的 `pty-daemon`（64 KB 环形缓冲 replay-on-attach，文档承诺“关闭窗口 / 退出 App / 安装更新都不会停止终端”），iTerm2 的 Session Restoration（long-lived servers），WezTerm 的 mux server（服务端 VT）。Paradev 还演示了**守护进程升级时用 stdio 继承 PTY master fd 交接**——这是 treemux 以后做“升级守护进程不掉会话”的参考。
3. **远程持久化没有捷径**：所有认真做远程的产品都在远端放了东西（Rex server、T3 runtime、cmuxd、Wave job manager、WezTerm、Emdash workspace-server），tmux 是唯一现成的替代品。Warp 的 “Warpify” 名声在外，但它**并不持有 PTY**。
4. **AI 感知的信号分层在各产品里高度一致**：最可靠且零安装的是 **OSC 7501 自报**（Rex 提出，Claude Code / Codex / pi / Qwen / Goose / Kiro 已原生实现）；其次是各产品自己往 agent 配置里写的 hook（cmux / Warp / iTerm2 / Paradev / Emdash），其中经 OSC 777 转义序列回传的（Warp 的 `warp://cli-agent` JSON）能天然穿透 SSH；再次是进程树 / 命令名识别工具种类（WezTerm `tcgetpgrp`、cmux `proc_listchildpids` + `KERN_PROCARGS2`、Wave 命令名）；屏幕抓取只有 Claude Squad 这类 tmux 包装器在用。cmux 的教训被写进了设计文档：**不要拿 title / mtime 当真相**——但在 tmux 内、远端零安装这些自报协议够不着的场景里，标题与屏幕文本仍是仅有的信号（见 6.13）。
5. **通知 UX 的公共套路**：未读模型 + 聚焦即已读 + “跳到最新未读” + 按状态/agent 过滤 + `suppressWhenAppFocused` + Dock badge（cmux / Warp / iTerm2 / Paradev 高度一致）。
6. **上游 Ghostty 不会替我们解决持久化**：#424 里作者明确倾向避免内建多路复用、希望交给 Zellij 这类工具；#12870 “surface attach/detach C API” 与 #12962 “Linux session restore” 两个 PR 都被关闭未合并；cmux 为进程内嵌入所做的 fork 补丁（隐藏 surface 回收、PTY 读线程拆除等）说明这条路的上游成本很高。

## 4. Treemux 现状（代码级盘点）

> 以下结论均来自对 `main`（`7ab1dbe chore: release 0.0.31`）源码的阅读，括号内为文件位置。

### 4.1 终端与进程模型

| 事实 | 证据 | 影响 |
|---|---|---|
| 单进程 GUI：libghostty 以**静态库**形式直接链入 `Treemux.app`（vendored 于 2026-03-25，二进制内版本字符串指向 Ghostty 1.3.x；上游最新 tag 为 v1.4.0） | `Treemux/Vendor/GhosttyKit.xcframework/macos-arm64_x86_64/libghostty.a`、`project.yml:56` | PTY 的所有者就是 GUI 进程本身，App 退出 = 所有终端子进程收到 SIGHUP |
| 每个面板 = 一个 `ghostty_surface_t`，由 libghostty 负责 fork PTY 子进程（传入 `command`、`env`、`working_directory`） | `TreemuxGhosttyController.swift` `createSurface`/`withSurfaceConfig` | libghostty 没有“附着到外部已有 PTY”的入口，只能“替它启动一个命令” |
| surface 必须绑定 `NSView`、在主线程创建；隐藏的标签页只是把 view 从层级里摘掉，session 继续在进程内运行 | `TreemuxGhosttySurfaceView.createSurface`、`TerminalHostView.swift` `TerminalViewContainer.attach`、`updateSurfaceOcclusion` 注释 | 后台标签页今天已能“继续跑”，但仅限于 App 进程存活期间 |
| 关闭主窗口 → `handleMainWindowWillClose()` → `NSApp.terminate(nil)`；`applicationShouldTerminate` 只在编辑器有未保存文件时拦截 | `WindowManager.swift:391`、`AppDelegate.swift` | 没有“退出但保留会话”的路径 |
| 非活动标签页/工作树的 surface 上报为不可见以节流渲染（`terminal.suspendHiddenSurfaces`，默认关） | `TreemuxGhosttyRuntime.swift:23` | 说明 libghostty 在无窗口/不可见时仍会消费 PTY 字节并维护 VT 状态（只是不渲染） |

### 4.2 会话“恢复”的真实含义

- `PersistedWorkspaceState`（`~/.treemux/workspace-state.json`）保存：工作区 → 工作树 → 标签（`WorkspaceTabStateRecord`：布局树 + `PaneSnapshot[]` + 焦点/缩放）。`PaneSnapshot` 只有 `id / backend / workingDirectory / detectedTmuxSession` 四个字段（`WorkspaceModels.swift:196`）。
- 启动时 `startup.restoreLastSession = true` 会**按快照重新启动全新的 shell / ssh / tmux-attach**（`WorkspaceSessionController.init(... paneSnapshots:)`），进程内的任何状态（正在跑的命令、Claude 会话、vim 缓冲区）都不保留。
- 换句话说：现在只有“布局恢复”，没有“进程恢复”。真正能续命的只有用户自己开的 tmux。

### 4.3 已有的 tmux 相关能力

- 用户在面板里手动运行 tmux 时，靠**终端标题启发式**识别会话名：三种 pattern（`[session] …` 状态栏格式、preexec 标题里的 `tmux new -s x`、`set-titles` 的 `S:W - "T"` 格式），裸 `tmux` 再通过 `tmux list-clients -F '#{client_pid} #{session_name}'` + 读 tmux client 进程环境里的 `TREEMUX_PANE_ID` 反查（`ShellSession.detectTmux(fromTitle:)`、`ProcessTree.tmuxSessionForPane`）。
- SSH 启动命令会被注入 `tmux set-option -g set-titles on 2>/dev/null;` 以启用标题上报（`SessionBackendLaunch.swift` `.ssh` 分支）。
- 面板“重连”按钮：`ReconnectBackendResolver` 在检测到 tmux 会话时改用 `tmuxAttach` backend 重新 attach，失败时提供 Retry / Start Shell（`docs/superpowers/specs/2026-08-10-remaining-features-batch-design.md` Feature 4）。
- 结论：tmux 路径是“被动检测 + 重连”，不是“默认持久化”。且这套启发式本身就说明了**把 tmux 当默认引擎会带来的摩擦**（标题被 tmux 接管、`set-titles` 默认关闭、SIP 导致登录 shell 环境不可读等）。

### 4.4 Shell integration 与 OSC 通道（已有的“半成品”）

- zsh / fish 启动时注入 Ghostty 官方 shell integration（zsh 通过 `ZDOTDIR` 指向 app 内 `ghostty/shell-integration/zsh`，fish 通过 `XDG_DATA_DIRS`）；bash/elvish/nushell 脚本随包分发但未注入（`TreemuxGhosttyShellIntegration.swift`）。
- 该 zsh 集成脚本会输出：`OSC 133;A`（提示符开始）、`OSC 133;B`（输入开始）、`OSC 133;C`（命令开始）、`OSC 133;D;<exit>`（命令结束）、`OSC 7;kitty-shell-cwd://host/path`（cwd）、`OSC 2;<title>`（preexec 把正在运行的命令行写进标题）。也就是说**“命令生命周期 + 命令文本”这两类信号今天已经在面板里流动，只是没有被消费**。
- `TreemuxGhosttyController.handleGhosttyAction` 已处理的 action：`SET_TITLE`、`PWD`、`DESKTOP_NOTIFICATION`（OSC 9 / OSC 777 → `onDesktopNotification` 回调）、`RING_BELL`（`NSSound.beep()`）、`COMMAND_FINISHED`（**当前直接丢弃**，`handleCommandFinished` 返回后无任何动作）、`CHILD_EXITED`。未处理：`PROGRESS_REPORT`（OSC 9;4）。
- `onDesktopNotification`、`onUserInput` 两个回调在协议里存在，但 `ShellSession.configureSurfaceCallbacks()` 并未接线（`ShellSession.swift:126-160`）——这是旧 AI 子系统被移除后的残留。
- `TerminalSurfaceController` 没有暴露“读取屏幕文本”，但 libghostty 提供了 `ghostty_surface_read_text(surface, selection, out)`（`ghostty.h:1130`），可按 viewport / screen / surface 范围读取纯文本（不含属性）。这是做“屏幕文本启发式”的现成入口。

### 4.5 与 AI 工具相关的历史包袱

- 2026-04-28 曾实现过一整套 “Sidebar AI Attention”： OSC 777 `treemux:done` / `treemux:input` → `ShellSession.aiAttention` → 侧边栏/标签页脉冲点 + 可选的 hook 安装器（写入 `~/.claude/settings.json`、`~/.codex/config.toml`、opencode plugin）+ 横幅引导（`docs/plans/2026-04-28-sidebar-ai-attention-*.md`）。
- 2026-05-06 整体移除，理由是 “dead weight”（`docs/superpowers/specs/2026-05-06-remove-ai-subsystem-design.md`）：15 个生产文件 + 5 个测试被删除，侧边栏点改为只表示“有运行中的终端”。
- 仍然残留的东西：
  - `Treemux/Support/AIHooks/{notify.sh, notify-codex.sh, treemux-notify.js}` 仍作为 folder resource 随包分发（`project.yml:50`），但已无任何代码引用；
  - `SessionBackendConfiguration.agent(AgentSessionConfig)` 这个 backend case 仍在（`SessionBackend.swift`），仅测试引用；
  - `README.md` 仍写着 “Agent 会话（集成 Claude Code 等 AI 工具）”“AI 工具检测（Claude、Codex 等）”，与实现不符。

**从这段历史里应该吸取的教训**（本报告的设计据此调整）：

1. OSC 777 这条通路本身是通的、零依赖的（`printf '\033]777;notify;treemux:done;\007'` 即可点亮状态），被移除的主要是**侵入式 hook 安装 + 横幅引导**带来的复杂度与打扰。新方案应把“零安装就能用的信号”做扎实，把“写用户配置文件”降级为 Settings 里明确 opt-in 的增强项。
2. 旧方案只有 `done / input` 两个状态，依赖 hook 才能工作；远程主机上没装 hook 就完全失效。新方案必须有不依赖 hook、在 SSH 下也成立的信号层。
3. 不要再让同一个圆点承载多种语义（当时就是因为语义重叠才删掉），状态模型要先定义清楚再画 UI。

### 4.6 其它相关现状

- 进程树工具 `ProcessTree`：`sysctl(KERN_PROC_ALL)` 遍历 + `KERN_PROCARGS2` 读环境。注释里已记录 SIP 限制：`/bin/zsh`（经 `/usr/bin/login` 启动）的环境对非 root 不可读，所以无法从 shell 进程向上定位面板；目前只能靶向 Homebrew 的 tmux client。
- `SSHMultiplexing` 已为 SFTP/git 建立 ControlMaster 连接（`ControlPersist=60s`，socket 在 `~/.treemux/ssh-mux/`），但面板里的交互式 `ssh` **不**走这条复用通道。
- 通知：全工程没有 `UNUserNotificationCenter` / Dock badge 使用；唯一的“提醒”是 `NSSound.beep()`。
- UI 上现有的三个“状态位”：面板头（`TerminalPaneView`：拖拽把手 / 重连按钮 / 标题 / cwd / `tmux: xxx` 徽标 / 关闭）、标签页圆点（`WorkspaceTabBarView.dotKind`：有运行中的会话 → 静态点）、侧边栏圆点（`SidebarCoordinator.activityIndicator` → `.working` 静态琥珀点）。

## 5. 约束设计的关键事实（libghostty / 终端协议层 / 上游态度）

这一节列出“决定方案长什么样”的硬事实。5.1、5.2 来自 vendored 的 `ghostty.h` 与 Ghostty v1.3.1 / v1.4.0 上游源码（已逐条核对），5.3 来自上游仓库的 issue/PR 与各竞品的 fork 实践。

### 5.1 libghostty 能做什么、不能做什么

| 能力 | 状态 | 证据 / 说明 |
|---|---|---|
| 启动子进程并持有 PTY | ✅ `ghostty_surface_new(app, config)`，`config.command / env / working_directory` | 子进程环境 = libghostty 默认值（`TERM`、`COLORTERM`、`TERM_PROGRAM=ghostty`、`GHOSTTY_RESOURCES_DIR`、`GHOSTTY_SHELL_FEATURES`…）之上再叠加嵌入方传入的 `env_vars`，**嵌入方的值优先**（上游 `src/termio/Exec.zig:805-814`：“Add the environment variables that override any others”）。因此 treemux 面板里实际是 `TERM_PROGRAM=Treemux`、`TERM=xterm-ghostty`、`GHOSTTY_SHELL_FEATURES=title,sudo`。**含义**：Claude Code 靠 `TERM` 把 treemux 认成 Ghostty（原生走 OSC 777 桌面通知，SSH 下同样有效）；而 Codex / Copilot 等只看 `TERM_PROGRAM` 的工具把 treemux 当未知终端（Codex 退回 BEL）。是否提供一个“以 Ghostty 身份示人”的兼容开关留作决策（见第 8 节） |
| 附着到“别人已经打开的 PTY” | ❌ 没有 API | 只能通过“让 libghostty 启动一个客户端程序”的方式间接实现（这正是 tmux / WezTerm mux / Rex / 本报告推荐方案的工作方式） |
| 无头（headless）surface / 屏幕状态序列化 | ❌ 没有 | 头文件第一段即声明 “This isn't meant to be a general purpose embedding API (yet)”；surface 必须绑定 `NSView` 在主线程创建；没有“把 VT 屏幕快照导出再导入”的接口。cmux 为进程内嵌入自己维护了 fork（`ghostty_surface_read_screen_tail_vt`、隐藏 surface 回收、PTY 读线程拆除等补丁） |
| **libghostty-vt**（纯 VT 状态机 + Formatter + OSC/SGR 解析器） | ⚠️ 头文件在、符号不在 | vendored xcframework 带了 `Headers/ghostty/vt/*.h`（`ghostty_terminal_new / vt_write / resize`、`ghostty_formatter_*` 可输出 PLAIN / **VT（含颜色、样式、URL、模式、调色板、光标）** / HTML），但 `nm libghostty.a` 查不到任何 `ghostty_terminal_*` 符号——需要按上游 `zig build -Demit-lib-vt` 单独构建。Rex（经 `go.mitchellh.com/libghostty`）、T3 Code（WASM）都在用这个库做无头终端 |
| 读取屏幕文本 | ✅ `ghostty_surface_read_text(surface, selection, &text)` | 只返回纯文本（无颜色/属性），范围可选 viewport / screen / surface（`ghostty.h:1130`）。足够做状态启发式，不够做状态迁移 |
| 前台进程 / tty 名 | ✅ **1.4.0 新增** `ghostty_surface_foreground_pid`、`ghostty_surface_tty_name` | vendored 的 1.3.x 没有。上游实现就是在 PTY master 上 `tcgetpgrp`（`src/pty.zig:271-290`），macOS 可用 |
| 命令结束事件 | ✅ `GHOSTTY_ACTION_COMMAND_FINISHED{exit_code, duration}` | 由 shell integration 的 `OSC 133;C` / `OSC 133;D;<code>` 触发，**无条件**上报给嵌入方（`src/Surface.zig:1113-1133`）。Ghostty.app 自己的 “notify-on-command-finish” 功能就是在这层之上用 Swift 实现的（`Ghostty.App.swift:1411`），treemux 作为嵌入方要做同样的事只是几十行代码。注意 OSC 133 的 A / B / C 标记本身不上报 |
| 桌面通知转义 | ✅ `GHOSTTY_ACTION_DESKTOP_NOTIFICATION{title, body}` | 同时覆盖 `OSC 9;<body>` 与 `OSC 777;notify;<title>;<body>`，受 `desktop-notifications`（默认 true）控制。**这是任意程序（包括所有 AI CLI 及其 hook）向终端“发信号”的零安装通道** |
| 响铃 | ✅ `GHOSTTY_ACTION_RING_BELL` | 很多 CLI 在“任务完成 / 需要注意”时的默认行为就是响铃 |
| 进度条 | ✅ `GHOSTTY_ACTION_PROGRESS_REPORT`（OSC 9;4，ConEmu 协议） | treemux 目前未处理 |
| cwd 上报 | ✅ `GHOSTTY_ACTION_PWD`（OSC 7） | **只接受本机 hostname**（`src/termio/stream_handler.zig` `reportPwd` 校验 `host_valid`），所以 SSH 远端的 OSC 7 会被丢弃——远端 cwd 在 treemux 里永远拿不到，这是已知限制 |
| 标题上报 | ✅ `GHOSTTY_ACTION_SET_TITLE`（OSC 0/1/2） | 无 hostname 校验，**透明穿透 SSH / tmux（需 `set-titles on`）**。这是远端唯一零成本可用的身份信号 |
| 自定义键值通道（iTerm2 `OSC 1337;SetUserVar`、VS Code `OSC 633`） | ❌ 未实现 / 不对嵌入方暴露 | v1.3.1 `src/terminal/osc.zig` 的 `Command` 枚举里没有这两项。因此 treemux 的私有协议应复用 OSC 777/OSC 9（title/body 两个字符串字段足够放 JSON） |
| **OSC 7501 Program Status / OSC 7577 Program Resume**（Rex 发布的公开协议） | ⚠️ 上游 VT 层已解析，GUI 层丢弃 | 上游 HEAD（`1d15433`）`src/terminal/osc/parsers/program_status.zig` 已能解析 7501，但 `src/termio/stream_handler.zig:385-393` 把 `.program_status` 列在 “Unimplemented”，**不应答 `OSC 7501;?` 探测**，`ghostty.h` 也没有对应 action（cmux 靠 fork 暴露 `GHOSTTY_ACTION_PROGRAM_STATUS`）。libghostty-vt 则提供 `program_status` / `progress_report` / `desktop_notification` 三个 effect 回调 |

### 5.2 由事实推出的四条设计约束

1. **PTY 的所有权必须离开 GUI 进程。** 只要 PTY 还由 `Treemux.app` 持有，无论怎么做“恢复”都只是重新启动命令。要么交给一个常驻守护进程（Rex / T3 server / Paradev / WezTerm mux / iTerm2 Session Restoration 的做法），要么交给 tmux 这类现成的多路复用器（cmux `local-tmux`、Claude Squad 的做法）。
2. **GUI 与 PTY 之间的桥梁只能是“libghostty 启动一个客户端程序”**。因此客户端必须是极小的字节转发器（输入 → 守护进程，守护进程 → 输出），所有 VT 解析/渲染仍在 GUI 侧的 libghostty 完成。守护进程不需要理解屏幕，只需要理解**字节流里的控制序列边界**（用于回放时过滤副作用序列和查询序列、以及解析 OSC 7501/7577 这类 libghostty 不上报的协议）。
3. **远端持久化必须在远端有东西在跑。** 本地守护进程能保证“关掉 App / App 崩溃 / 升级重启”不中断 ssh 会话，但保证不了断网、换网、Mac 休眠；要在远端真正续命，只有三条路：远端 tmux/zellij、我们自己的远端 helper（Rex / T3 / cmux / Wave / Emdash 的模式）、或 mosh 这类有服务端屏幕模型的协议。
4. **完整的 agent 状态信号只有在“看得见原始字节流”的那一层才拿得到。** GUI 进程里 libghostty 只上报它愿意上报的 action（标题、cwd、通知、响铃、命令结束、进度）；OSC 133 的提示符开始、OSC 7501/7577、以及对 `OSC 7501;?` 的应答，都需要守护进程（或 libghostty fork）这样的字节流观察者。这决定了“AI 感知”在 Phase 0 只能做减配版，完整版要和守护进程一起落地。

### 5.3 上游 Ghostty 的态度：别指望它替我们做持久化

- [#424 “design: use cases 1. persistent sessions with multiplexers…”](https://github.com/ghostty-org/ghostty/issues/424)：作者明确表示**倾向避免内建多路复用**，希望这类能力由 Zellij 等外部工具提供。
- [#12870 “add surface attach/detach C API”](https://github.com/ghostty-org/ghostty/pull/12870)（让 renderer 可以脱离/重新附着而不销毁 PTY 与终端状态）与 [#12962 “session & scrollback restore on Linux”](https://github.com/ghostty-org/ghostty/pull/12962) 均被关闭未合并。
- macOS 的 `window-save-state` 只恢复 pwd / uuid / title / split 树，不恢复 scrollback 与进程。
- 结论：treemux 的持久化必须自己解决；libghostty 仍然是最合适的渲染/输入引擎，但“PTY 归属”这一层要由我们自己补上。

## 6. 推荐架构（目标态）

### 6.1 会话持久化：方案选型

把第 3 节竞品用到的机制抽象一下，可选路径只有五条：

| 方案 | 做法 | 代表产品 | 优点 | 缺点 | 结论 |
|---|---|---|---|---|---|
| **A. tmux/zellij 作引擎** | 每个面板默认包一层 tmux 会话，App 只是 tmux client | cmux `local-tmux` / `local-zellij`（opt-in 配置档）、Claude Squad、tmux-resurrect/continuum、iTerm2 `tmux -CC` | 零守护进程开发；远端免安装我们自己的东西；久经考验 | macOS 默认无 tmux；用户自己再用 tmux 就会嵌套；tmux 自己有屏幕模型（性能/渲染差异、kitty graphics 与 OSC 52 受限）；标题/cwd 要靠 `set-titles` 等 hack（treemux 现有三套标题正则就是这种摩擦的证据） | ❌ 不作本地默认引擎；✅ 作为**远端可选引擎**保留（见 6.8 L2） |
| **B. 自研守护进程 + 字节回放** | 守护进程持有 PTY，记录输出字节；GUI 附着时回放，之后转实时 | Paradev `pty-daemon`（64 KB 环形缓冲 replay-on-attach）、iTerm2 Session Restoration（long-lived servers）、Rex / T3 Code 的客户端重连（原始字节回放 + 剥离查询序列） | 开发量最小；颜色/属性/图片/超链接**字节级无损**；GUI 仍 100% 用 libghostty 渲染；守护进程极小 | 尺寸变化时依赖应用响应 SIGWINCH 重绘；需要实现“回放过滤器” | ✅ **推荐作为本地默认引擎** |
| **C. 自研守护进程 + 服务端屏幕模型** | 守护进程自己就是终端模拟器（维护屏幕/滚动back），附着时合成一帧全量重绘 | tmux、Zellij、mosh、WezTerm mux server（服务端 termwiz `Terminal`） | 最“正确”：尺寸任意变化、断线重连无损 | 要再写一个 VT 实现，或把 **libghostty-vt** 塞进守护进程（它的 Formatter 已能导出带颜色/样式/模式/调色板/光标的 VT 序列，但 API 仍标注不稳定、需要单独构建、图片不在其中）；工程量是 B 的 3–5 倍 | ⏸ 长期演进方向（Phase 3 先用 libghostty-vt 做轻量版） |
| **D. 给 libghostty 加屏幕快照 + 无头 surface** | fork/上游贡献：surface 状态可序列化，守护进程可无头运行 | 无先例 | 与 libghostty 天然一致 | 维护 Ghostty fork 的成本极高（Zig 代码库、发版节奏），上游明确说嵌入 API “尚非通用” | ❌ 不现实；可向上游提 issue 留作后路 |
| **E. GUI 保活（关窗不退出）** | 退出时只隐藏窗口，进程常驻 | 部分闭源终端的“关闭到托盘” | 一天就能做完 | 不能抗崩溃/强退/升级重启；内存与 GPU 占用高；“退不干净”的体验很差 | ❌ 仅可作为 Phase 1 之前的临时过渡，不建议上线 |

**结论：B 作为本地默认；远端走“本地守护进程 + ssh”（L1）→ “远端 tmux”（L2）→ “自研远端 helper”（L3）的阶梯；C 里的 libghostty-vt 作为 Phase 3 的增量增强，而不是前置条件。**

### 6.2 架构总览

```
┌──────────────────────── Treemux.app（GUI：随时可以退出 / 崩溃 / 被 Sparkle 升级替换）────────────────────────┐
│ WorkspaceSessionController ── ShellSession ── TreemuxGhosttyController ── ghostty_surface_t           │
│   PaneSnapshot.sessionID          （状态机/UI）      （渲染、输入、IME、搜索）        │ command =      │
│                                                                                            treemux-helper │
│   GUI 自带一条“控制连接”：SPAWN / LIST / KILL / PING                                       attach <id> │
└──────────────────────────────────────────────────────────────────────────────────┬──────────────┘
                       GUI 的控制连接                                     stdin/stdout（PTY #1，由 libghostty 持有）
                              │                                                        │
                              └──────────────►  $TMPDIR/treemux-<uid>-<hash>/s.sock（Unix socket，0600，校验对端 uid）
                                                                                       │
┌──────────────────────── treemux-server（守护进程：launchd 按需拉起，无会话时空闲退出）──────────────────┐
│ SessionRegistry（~/.treemux/server/sessions.json，原子写）                                   │
│   Session A ─ PTY #2 + 子进程树 + 环形字节日志（带检查点）+ 元数据 + 离线事件队列               │
│   Session B ─ …                                    Session C ─ …                                 │
│ 回放过滤器：剔除查询序列与有副作用的 OSC      前台进程探测：tcgetpgrp → argv → 工具识别     │
└──────────────┬──────────────────────────┬───────────────────────────┬──────────────────────────────┘
        zsh --login                  ssh -t host                 ssh -t host 'tmux -L treemux new -A -s treemux-<id> …'
        （本地 shell）               （L1：抗 App 退出/崩溃/升级）   （L2：抗断网、休眠、本机重启）
                                                                          │
                                                              （L3：远端 treemux-server helper，见 6.8）
```

要点：

- **PTY #2 的所有者是守护进程**，它的生命周期与 GUI 无关。GUI 里的 libghostty surface 只是“启动了一个客户端程序”，这个客户端把 socket 上的字节写进 stdout、把 stdin 的字节写回 socket。libghostty 对此毫无感知，渲染/输入/剪贴板/搜索/图片等全部能力原样保留。
- **守护进程不理解屏幕，只理解控制序列的边界**。它做四件事：缓存字节、回放时过滤、解析并应答 OSC 7501 / 7577（6.10）、以及（第二阶段）探测前台进程。没有 VT 状态机，也就没有“再实现一个终端”的复杂度。
- **绑定关系存在 `PaneSnapshot.sessionID`**。启动恢复时“会话还活着就附着，否则按现有 backend 重新启动”，旧版状态文件自然兼容（没有 `sessionID` 就走今天的路径）。
- **一个 helper 多用**：`treemux-helper server`（守护进程本体）、`treemux-helper attach <id>`（附着客户端）、后续的 `treemux-helper cli …`（给人和 agent 用的命令行，对标 `rex`）。一个二进制、一份协议代码。

### 6.3 守护进程 `treemux-server`

**职责**

1. 按请求创建会话：`forkpty` + `setsid` + 按 `SPAWN` 里携带的 `command / args / env / cwd` 启动；环境完全由 GUI 传入（与今天面板里的环境一致，包括 `TERM_PROGRAM=Treemux`、`TERM=xterm-ghostty`、`TERMINFO`、`ZDOTDIR`、`GHOSTTY_RESOURCES_DIR` 等注入项），守护进程自身不依赖 App bundle 的位置。两处要特别复刻今天 libghostty 的行为：(a) **macOS 登录 shell 语义**（libghostty 通过 `/usr/bin/login -flp` 启动，保证 `~/.zshrc` / 历史 / utmp / `SSH_AUTH_SOCK` 与现状一致）；(b) 剔除从父进程继承的 `TMUX` / `TMUX_PANE` / `STY` / `ZELLIJ*`，否则从 tmux 里启动 Treemux 时所有子进程里的工具都会误以为自己在复用器中（T3 Code 与 cmux 都这样做）。
2. 持有 PTY master，持续读取输出写入**环形字节日志**（默认上限 16 MiB/会话，可配置）。
3. 记录**检查点**：遇到“全量重绘点”时记下日志偏移——进入/退出备用屏幕（`CSI ? 1049 h/l`）、清屏（`CSI 2J`、`CSI H`+`CSI 0J`）、提示符开始（`OSC 133;A`）。日志被截断时，回放从最近的检查点开始；找不到检查点就在回放流最前面插入一帧清屏（`ESC[H` + `ESC[2J`）再回放残余部分。
4. **回放过滤**（详见 6.5）；**OSC 7501 / 7577 的消费端**：应答 `OSC 7501;?` 探测（应答必须抢在 DA1 应答之前写入 PTY）、按 `id` 维护状态记录树、校验并保存 7577 恢复命令（6.10–6.13）。
5. **离线事件**：客户端不在时看到的 OSC 9 / OSC 777 / BEL / `OSC 133;D` / 7501 状态变化不丢弃，写入事件队列，客户端附着后一次性下发（“你不在的时候：claude 完成 1 次、请求确认 1 次”）。
6. 元数据：标题（守护进程直接从字节流解析 OSC 0/2，客户端也用 `META` 回写 libghostty 看到的结果）、cwd（守护进程自己解析 OSC 7——不受 libghostty “只接受本机 hostname” 的限制，远端会话也能拿到 cwd）、尺寸、创建时间、最近活动时间、是否仍存活、退出码、绑定的 workspace/tab/pane、backend 描述。
7. 生命周期：**launchd 用户代理 + socket activation**（`SMAppService.agent`，plist 放在 `Contents/Library/LaunchAgents/`），首个连接到达时被 launchd 拉起；没有任何会话且没有连接超过 N 分钟（默认 10 分钟）即退出。Debug/未签名构建无法使用 `SMAppService` 时退化为 `posix_spawn` + `setsid` 直接拉起（守护进程不随 App 退出，父进程变为 launchd）。
8. 安全：socket 放在 `confstr(_CS_DARWIN_USER_TEMP_DIR)` 下的 0700 目录里，socket 本身 0600，`accept` 后用 `getpeereid` 校验对端 uid 与自己一致；拒绝即关闭。

**为什么用 Swift 写、怎么打包**：守护进程需要与 App 共享模型（backend 枚举、协议编解码、工具识别规则），用 Swift 最省事；作为 Xcode 的独立 executable target 产出，拷贝到 App 包内 `Contents/Helpers/`。链接静态 Swift 运行库（`-static-stdlib`），避免 Sparkle 替换 App 包后老守护进程再懒加载框架而崩溃。版本号随 App 走，协议里带版本，客户端在 `HELLO` 阶段校验；守护进程版本落后且仍有活会话时**不强制重启**（保会话优先），只在空闲后自然换代。

**守护进程崩溃 = 其上所有会话丢失**（与 tmux server 相同）。因此它必须保持极小：不做渲染、不引入第三方解析库、所有解析逻辑（过滤器）要有黄金用例测试。

**守护进程升级不掉会话**（Phase 2 之后的增强）：Paradev 的 `pty-daemon --handoff` 演示了做法——新版本进程由旧版本拉起，**PTY master fd 通过 stdio 继承**交接，控制通道走 IPC fd，再由旧进程退出。treemux 的 helper 可以在 `HELLO` 握手里加一个 `handoff` 帧做同样的事，这样 Sparkle 升级后即使守护进程需要换代，会话也能平滑迁移。

### 6.4 附着客户端 `treemux-helper attach <id>`

- 启动后：把 stdin/stdout 设为 raw、非阻塞；读取自身 tty 尺寸（`TIOCGWINSZ`，这就是 libghostty 分配给它的 PTY #1 的尺寸）；连接 socket；发送 `ATTACH{sessionID, rows, cols}`。
- 收到 `ATTACHING`：知道回放长度、守护进程侧 PTY 尺寸、会话是否存活/退出码。
- 进入循环：socket → stdout，stdin → socket；捕获自身 tty 的 `SIGWINCH` → 发送 `RESIZE`；捕获 `SIGHUP/SIGTERM` 或 stdin EOF → 发送 `DETACH{kill:false}` 后退出（**绝不**向会话发信号）。
- socket 被服务端关闭（会话结束或服务停止）→ 以会话退出码退出，libghostty 随即得到“子进程退出”，面板进入现有的“已退出”展示。

libghostty 释放 surface 时可能直接向客户端发信号，客户端来不及发 `DETACH`——所以**服务端把“连接 EOF”一律视为 detach，永不视为 kill**。“关闭面板并终止”必须是 GUI 先通过自己的控制连接发送 `KILL`，再销毁 surface。

### 6.5 回放（replay）：边界情况与处理

| 情况 | 处理 |
|---|---|
| 分离期间尺寸未变 | 原样回放，屏幕与分离前逐字节一致（包括颜色、属性、图片、超链接、滚动back） |
| 分离期间尺寸变了，前台是全屏 TUI（Claude Code / Codex / opencode / vim / htop…） | 先按旧尺寸回放，回放结束后发送 `RESIZE` → 守护进程对 PTY 做 `TIOCSWINSZ` → 子进程收到 `SIGWINCH` → TUI 框架（Ink、ratatui/crossterm、Bubbletea、ncurses…）全量重绘。这与 tmux 以不同尺寸 attach 时的行为一致 |
| 分离期间尺寸变了，会话正停在提示符（最后检查点是 `OSC 133;A` 且没有未结束的命令） | 不回放旧内容，客户端先写一行“已重新连接（离开期间的输出已省略）”，再 `RESIZE` 让 ZLE 重画提示符；滚动back 旧内容按行宽错位的问题被规避 |
| 日志被环形缓冲截断 | 从最近检查点开始回放；没有检查点就先清屏再回放残段 |
| 回放内容里包含终端查询 | **必须过滤**：DA1/2/3（`CSI c`、`CSI > c`、`CSI = c`）、CPR/DSR（`CSI 6 n`、`CSI ? 6 n`、`CSI 5 n`）、XTVERSION（`CSI > q`）、窗口/单元格尺寸查询（`CSI 14/16/18/19/21 t`）、DECRQM（`CSI ? … $ p`）、kitty 键盘查询（`CSI ? u`）、XTGETTCAP（`DCS + q`）、OSC 10/11/12/110–119/21/4 的 `?` 查询、kitty graphics 的 `a=q`/`a=I`/`t=i`/`t=T`。否则 libghostty 会在回放时生成应答写进 PTY，应用在错误的时刻收到 `CSI ? … u` 这类“按键” |
| 回放内容里包含 `OSC 52 ; c ; ?`（读剪贴板） | 过滤。否则附着瞬间会弹出 treemux 的剪贴板授权对话框 |
| 回放内容里包含 `OSC 52` 写入、`OSC 50`（改字体） | 过滤（副作用序列，重放没有意义） |
| 回放内容里包含 OSC 9 / OSC 777 / BEL | 不直接重放，转为“离线事件”批量交给 GUI 决定如何提示 |
| 回放内容里包含 OSC 7501 报告 | 守护进程在回放阶段照常解析，但不逐条下发：`REPLAY_END` 里带一份当前状态记录的快照，之后只走实时事件 |
| 回放内容里包含 OSC 7577 报告 | 回放阶段跳过（`time` 校验也会拒绝旧报告），恢复命令只在实时阶段接受 |
| 回放内容里包含 kitty graphics / iTerm2 inline image | 保留（幂等；被截断时 libghostty 只是丢弃该图） |
| 应用不响应 SIGWINCH 重绘（少数程序） | 面板头提供“重绘”动作（发送 `RESIZE` 抖动：±1 行再恢复）；tmux 也有同样的限制 |

回放本身很快：libghostty 的 VT 解析吞吐在数百 MB/s 量级，16 MiB 的回放在几十毫秒内完成，期间 GUI 不会掉帧（回放发生在 IO 线程，渲染照常）。

### 6.6 IPC 协议草案

同一 Unix socket 上的二进制帧：`[u32 length][u8 type][payload]`，控制帧 payload 为 JSON（UTF-8），数据帧 payload 为原始字节，单帧上限 1 MiB。

| 帧 | 方向 | 载荷 | 说明 |
|---|---|---|---|
| `HELLO` | C→S | `{protocol, version, pid, uid, client:"gui"|"attach"|"cli"}` | 握手；版本不兼容时回 `ERROR` 并说明 |
| `SPAWN` | GUI/CLI→S | `{sessionID?, backend{command,args,env,cwd,rows,cols}, binding}` | 创建会话 |
| `SPAWNED` | S→C | `{sessionID, pid}` | |
| `ATTACH` | attach→S | `{sessionID, rows, cols, binding}` | 附着 |
| `ATTACHING` | S→C | `{sessionID, replayBytes, rows, cols, alive, exitCode?, meta}` | 回放前的元信息 |
| `OUTPUT` | S→C | bytes | 回放段与实时段共用；回放结束插入 `REPLAY_END` |
| `REPLAY_END` | S→C | `{pendingEvents:[…]}` | 之后转为实时 |
| `INPUT` | C→S | bytes | 键盘/鼠标/粘贴原始字节 |
| `RESIZE` | C→S | `{rows, cols}` | |
| `META` | C→S | `{title?, pwd?}` | GUI 把 OSC 0/2、OSC 7 的结果回写，供 `LIST`/侧边栏使用 |
| `EVENT` | S→C | `{type: bell\|notify\|command_finished\|prompt_started\|program_status\|program_resume\|fg_changed\|exited, …}` | 守护进程侧事件 |
| `DETACH` | attach→S | `{}` | 客户端主动离开 |
| `LIST` | GUI/CLI→S | `{}` | 枚举会话 |
| `SESSIONS` | S→C | `[{sessionID, alive, exitCode?, title, cwd, backend, attachedClients, createdAt, lastActivityAt, pendingEvents}]` | |
| `KILL` | GUI/CLI→S | `{sessionID}` | 终止会话（先发 KILL 再销毁 surface） |
| `PING`/`PONG` | 双向 | `{}` | 探活 |
| `ERROR` | S→C | `{code, message}` | |

### 6.7 App 侧改造清单

| 模块 | 改动 |
|---|---|
| `PaneSnapshot` | 新增 `sessionID: UUID?`（旧文件缺省为 nil，自动兼容） |
| `SessionBackendConfiguration` / `TerminalLaunchConfiguration` | backend 语义改为“如何**创建**会话”的描述；新增“附着启动配置”的构造：`command = <helper> attach <sessionID>`，cwd/env 同原 backend |
| `ShellSession.start()` / 恢复路径 | 有 `sessionID` 且守护进程报告存活 → 附着；否则走现有启动路径并清空 `sessionID`。附着后收到 `SESSION_GONE` → 自动降级为重新启动 |
| `WorkspaceSessionController.init(…paneSnapshots:)` | 先向守护进程批量 `LIST`，再逐个决定附着/新建（一次往返，避免 N 个面板 N 次查询） |
| `WorkspaceModel.closeTab` / `closePane` / `terminateAllSessions` | 区分 **detach**（默认）与 **kill**；关闭面板时若有前台程序在跑则弹确认（终止 / 保留在后台 / 取消），沿用 `ghostty_surface_needs_confirm_quit` 的判断 |
| `AppDelegate.applicationShouldTerminate` | 存在非空闲会话时首次弹一次性说明“退出后 N 个会话将继续在后台运行”（可设置里关闭提示）；提供“退出并终止全部”选项 |
| `TreemuxGhosttyController` | surface 释放前先发 `KILL`（若用户选择终止）；处理客户端退出码映射；`COMMAND_FINISHED` / `DESKTOP_NOTIFICATION` / `RING_BELL` / `PROGRESS_REPORT` 接入第 6.11–6.13 节的状态模型 |
| 侧边栏 | 新增“后台会话”分组（`SidebarNodeItem` 新 kind）：列出未被任何面板附着的存活会话（图标按 backend、标题、时长、是否运行 agent）；点击 → 回到原绑定位置或在内置终端工作区新开标签附着；右键 → 终止 / 复制 ID |
| 启动流程 | `restoreLastSession` 关闭时，所有存活会话进入“后台会话”分组而不是自动附着；首次启动且有存活会话时在窗口顶部给一条可关闭的提示条 |
| 设置 | “会话”分组：退出时保留后台会话（开）、关闭面板默认行为（询问/保留/终止）、守护进程空闲退出时间、字节日志上限；“通知”分组见 6.16 |
| 工程与发布 | 新增 executable target `treemux-helper`（`server` / `attach` 子命令），随包签名、公证；`project.yml` 增加 helper 与 `LaunchAgents` plist；Sparkle 升级路径要验证“GUI 被替换、守护进程仍在”的组合 |
| 测试 | 过滤器黄金用例（真机抓取 Claude Code / Codex / opencode / vim / htop 的输出流）；协议编解码；`sessions.json` 往返；集成测试用真实 PTY 在守护进程上创建会话并附着/分离/再附着；旧版 `workspace-state.json` 迁移 |

### 6.8 远程会话的三级方案

| 级别 | 机制 | 能抵抗什么 | 不能抵抗什么 | 成本 |
|---|---|---|---|---|
| **L1：本地守护进程跑 ssh** | 守护进程直接启动 `ssh -t …`（可顺带接入现有 `SSHMultiplexing` 的 ControlMaster，让 SFTP/git 与终端共享连接） | App 退出、崩溃、升级重启 | 断网、换网、Mac 休眠导致 TCP 断开；本机重启 | 随守护进程自动获得，几乎为零 |
| **L2：远端 tmux** | 守护进程启动 `ssh -t host 'tmux -L treemux -f /dev/null new -A -s treemux-<id> \; set status off \; set allow-passthrough on \; set set-titles on'`。独立 socket 名 `-L treemux` 与用户自己的 tmux server 隔离；`-f /dev/null` 不读用户配置；绑定信息记在 `PaneSnapshot` | 上述全部 + 断网、换网、休眠、本机重启（远端会话一直在） | 远端没有 tmux；远端重启 | 需要一次性探测主机是否有 tmux（结果按主机缓存）；无 tmux 时给出“安装命令”提示而不是自动安装 |
| **L3：远端 helper** | 把 `treemux-server` 做成 Linux 静态二进制（Zig/Rust，约 3–5 MB），通过 `scp` 放到 `~/.treemux/bin/`，以 `nohup`/systemd --user 常驻；本地守护进程用 `ssh -tt host treemux-helper attach --relay` 接入，**断线后由本地守护进程在后台自动重连并回放** | 全部 | 远端重启 | 多平台构建、安装引导、版本管理、认证——对标 warpify / wavify，是一个独立的子项目 |

建议顺序：**L1 随 Phase 1 落地 → L2 在 Phase 2 落地 → L3 放到 Phase 4 之后评估**（届时守护进程协议已稳定，L3 只是把同一协议搬到远端）。

### 6.9 与现有 tmux 检测/重连功能的关系

- 用户**手动**在面板里运行 tmux 的场景保持不变：现有的标题启发式 + `list-clients` 反查 + “重连”按钮继续工作，它们解决的是“重连到用户自己的 tmux”，与本方案的“守护进程会话”是两个层面。
- 新增的第二层语义会让“重连”按钮拥有更清晰的行为：对守护进程会话，“重连”= 先 `KILL` 再以同一 backend 重新 `SPAWN`（真正的 restart）；“重新附着”= detach 后再 attach（GUI 状态异常时使用，会话不受影响）。
- L2 启用后，远端面板的标题/cwd 识别会简化：tmux 的 `set-titles on` 与 `allow-passthrough on` 是我们自己设的，不需要再猜。

### 6.10 最重要的发现：OSC 7501 已经是事实标准

Rex 在 2026 年发布的 **OSC 7501 Program Status Protocol**（公开、通用、无厂商私有内容）已经被主流 AI CLI 原生实现（附录 A 有逐项证据）：

| CLI | 是否原生上报 OSC 7501 | 条件 |
|---|---|---|
| Claude Code | ✅ ≥ v2.1.295 | **终端必须应答 `OSC 7501;?` 探测**（应答要先于 DA1 应答到达）；在 tmux 里不上报；`--bg` 后台会话不上报；`CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1` 会同时关闭 |
| Codex | ✅ ≥ v0.163.0 | stdout 是 TTY 即上报，**无需应答探测** |
| pi | ✅ ≥ v1.1.0 | 需要应答探测；`PI_PROGRAM_STATUS=0` 可关 |
| Qwen Code / Goose / Kiro CLI | ✅ | 各有开关 |
| opencode / Gemini CLI / Amp / Cursor / Copilot / Aider | ❌ | 只有通知序列 / 标题 / 屏幕特征（见附录 A） |

这意味着 treemux **不需要往任何 AI 工具的配置里写 hook**，就能拿到 Claude Code / Codex / pi 的精确状态（`idle | working | blocked | done | error`，含 `kind`、`progress`、单行 `msg`）。前提只有一个：**要有人替终端应答探测并解析这些序列**。而 libghostty 做不到（见 5.1：上游完整版在 `stream_handler.zig` 里把 `program_status` 列为 Unimplemented，也不应答探测；只有 libghostty-vt 实现了），所以这件事天然落在“看得见原始字节流”的守护进程身上——与第 6.2 节的持久化架构是同一个进程。**两个需求在架构上合流了**。

另一个零安装的红利：Claude Code 靠 `TERM=xterm-ghostty` 把 treemux 认成 Ghostty，默认（`preferredNotifChannel = "auto"`）就会在“任务完成 / 需要权限且用户看起来不在”时发 **OSC 777 桌面通知**，SSH 下同样有效（tmux 里需要 `allow-passthrough`）。这条序列今天已经到达 treemux 的 `TreemuxGhosttyController`，只是 `ShellSession` 没有接线。

### 6.11 状态模型：直接采用 OSC 7501 的语义

treemux 内部的“每个面板一条状态记录”直接照搬协议的数据模型，而不是自创一套：

```swift
enum AgentState      { case idle, working, blocked, done, error }
enum BlockedKind     { case permission, question, auth }
struct StatusRecord {
    var state: AgentState
    var kind: BlockedKind?          // 仅 blocked
    var progress: Double?           // 0...100，nil = 不确定
    var app: String?                // 稳定标识：claude-code / codex / opencode / pi …
    var title: String?              // 单行标签
    var message: String?            // 单行说明：在做什么 / 等什么 / 结果
    var since: Date
    var source: SignalSource        // 自报 / 通知 / 启发式，用于置信度与调试
}
```

生命周期规则也照协议走：`working` / `blocked` 在**进程退出**或**新提示符开始**时清除；`done` / `error` **保留到用户查看**（聚焦该面板并按键，或点击通知）；`blocked` 在用户聚焦面板时即可清除；`clear` 删除记录及其子记录。无论信号来自哪里（Pi 的原生 7501、Claude Code 的 OSC 777、屏幕文本启发式），都归一到同一个模型，UI 只认模型。

### 6.12 信号层：按可靠性排序

| # | 信号 | 能得到什么 | 在哪里拿 | 远程 ssh | tmux 内 | 可靠性 | 何时可用 |
|---|---|---|---|---|---|---|---|
| **S6** | **OSC 7501**（程序自报状态）/ **OSC 7577**（程序自报恢复命令） | 最精确的状态 + 消息；恢复命令 | **守护进程**（应答探测、校验 token） | ✅ L1 下由本地守护进程替远端程序应答探测 | ❌ Claude Code 在 tmux 里不探测/不上报 | 最高 | Phase 1 |
| **S3** | 通知 / 响铃 / 进度（OSC 9、OSC 777 → `DESKTOP_NOTIFICATION`；BEL → `RING_BELL`；OSC 9;4 → `PROGRESS_REPORT`） | 一次性事件，带文本 | GUI（libghostty action）或守护进程 | ✅ | ⚠️ 需 `allow-passthrough` | 高（事件而非状态） | Phase 0 |
| **S4** | 前台进程（libghostty 1.4.0 `foreground_pid` + argv；守护进程侧 `tcgetpgrp`） | 精确的“正在跑什么程序”→ 工具身份 | GUI（Phase 0）/ 守护进程（Phase 2） | ❌ | ⚠️ 看到的是 tmux client | 高 | Phase 0 / 2 |
| **S2** | 命令生命周期（OSC 133 → `COMMAND_FINISHED{exit, duration}`；preexec 把命令行写进标题） | 长命令结束通知；`working` 的清除点 | GUI | ⚠️ 需远端 shell 也输出 OSC 133 | ❌ tmux 默认不透传 | 高 | Phase 0 |
| **S1** | 终端标题（OSC 0/2 → `SET_TITLE`） | 工具身份 + 部分工具的状态（Codex / Gemini / Qwen / Copilot / Cursor 动态；Claude Code 用 `✳`/`◐`/`◑` 前缀；pi / opencode / Goose 静态） | GUI | ✅ | ✅（tmux `set-titles` 格式 `S:W:程序 - "标题"`，需解析） | 中 | Phase 0 |
| **S5** | 屏幕文本（`ghostty_surface_read_text`；守护进程侧可用 libghostty-vt） | working / blocked / idle 的启发式判断 | GUI（仅附着时）/ 守护进程（后台也行） | ✅ | ✅ | 中（规则表需随版本维护） | Phase 0 / 3 |
| **S7** | treemux 安装的 hook | 补 7577 恢复命令（Claude Code / Codex 原生不上报）；给没有 7501 的工具补状态 | hook → 本地控制 socket（Claude/Codex 的 hook 无 tty、不能写转义序列；Claude Code 另有 `terminalSequence` 白名单通道，仅 OSC 0/1/2/9/99/777/BEL） | ❌ hook 是 per-machine 的 | — | 高 | Phase 2（opt-in） |

各信号的具体字符串、hook 事件名、配置文件位置、进程形态见**附录 A**。

### 6.13 融合规则

**身份（这是什么工具）**：`S6.app` > `S7` > `S4`（进程名 / argv / 脚本路径规则表）> `S1`（标题规则表，含 tmux `set-titles` 格式解析）> `S5`。身份一旦由高优先级信号确定，低优先级信号只补充状态、不改身份，直到进程退出或提示符开始。

**状态**：显式信号（S6 / S7 / S3）立即生效；启发式信号（S5 / S1）需要**连续两次一致的观测**（间隔 ≥ 600 ms）才切换到 `working` / `blocked`，但从 `blocked` / `working` 回到 `idle` 可以立即发生。进程退出（`CHILD_EXITED` / `COMMAND_FINISHED`）→ 清除 `working` / `blocked`；`done` / `error` 留给用户查看。

**长命令（非 agent）**：`COMMAND_FINISHED.duration ≥ 阈值` 且面板当时不可见 → `done`（退出码非 0 → `error`），`message` = “退出码 N，耗时 X”，身份取 S4 / S1 给出的命令名。这是 Ghostty 自己的 `notify-on-command-finish` 语义的加强版。

**tmux 内的会话**（从 `~/.treemux/workspace-state.json` 保存的标签标题可以看出，“SSH → tmux → claude / codex”是当前的主要工作方式之一）：S6 不可用、S2 / S4 失真，只有 S1 / S3 / S5 可靠——所以屏幕文本与标题启发式**不是临时方案，而是 tmux 场景的长期必需**。启用 L2（treemux 自己管理远端 tmux）后，还可以用 `tmux display -p '#{pane_current_command} #{pane_title}'` 一次性拿到所有窗格的前台程序名，补上 S4。

### 6.14 UI

| 位置 | 现状 | 改成 |
|---|---|---|
| **面板头**（`TerminalPaneView.paneHeader`） | 拖拽把手 / 重连 / 标题 / cwd / `tmux: xxx` / 关闭 | 在重连按钮后加 **状态徽标**：工具图标（按 `app` 查图标目录，单色）+ 状态环：`working` = accent 色细环（有 `progress` 时画扇形，否则 60% 不透明度的静态环）；`blocked` = `warning` 色 `!`；`done` = `success` 色 `✓`（查看后消失）；`error` = `danger` 色 `✕`。tooltip / accessibility label 用 `message`。不做呼吸动画（沿用 2026-05 去掉脉冲的决定，需要动画时由用户在设置里开） |
| **标签页**（`WorkspaceTabBarView.TabButton`、`TreemuxTabSizing.width`） | 标题原样取自 OSC 0/2；有运行中的会话 → 一个静态点 | **标题归一化**：去掉 Claude Code 的 `✳ / ◐ / ◑` 前缀（工作中每 960 ms 交替，今天会让标签页标题不停闪烁并被写进 `workspace-state.json`）、解析 tmux 的 `S:W:程序 - "标题"` 格式只留标题；前置 **工具图标**（一个标签里最多 2 个）+ **状态点**（`working` → accent；`blocked` / 未读 `done` / `error` → `warning` / `success` / `danger`）。宽度计算每个图标 +14 pt |
| **侧边栏**（`SidebarIconActivityIndicator`） | `.none` / `.working` | 增加 `.attention`（静态，颜色取子节点里优先级最高的状态：`blocked` > `error` > `done`），`.working` 语义不变；两者都有时 attention 覆盖 |
| **“活动”视图**（新，Phase 2） | — | 侧边栏顶部分组或弹出面板：分三段列出 **需要你处理**（blocked）/ **已完成**（done / error）/ **进行中**（working），每行 = 工具图标 + 状态 + `message` + `工作区 › 工作树 › 标签` + 时长；点击跳转；右键“标为已读”；“全部已读” |
| **图标目录**（新） | `SidebarIconCatalog` 已有调色板/符号系统 | 独立资源（JSON + Asset Catalog）：键 = `app` 或进程名，值 = 图形；先内置 ~20 个 AI 工具（claude-code / codex / opencode / gemini / pi / amp / aider / cursor-agent / copilot / goose / qwen-code …）与常见 shell / 编辑器。用**统一风格的单色字形**而不是各家品牌 logo（商标风险，Rex 的 183 个图标也是自绘字形） |

颜色一律使用主题 token：`accent`（working）、`warning`（blocked）、`success`（done）、`danger`（error）；所有新增字符串补 `zh-Hans`。

### 6.15 通知

- **系统通知**（`UNUserNotificationCenter`，treemux 目前完全没用到）：
  - `blocked` → 立即发（除非该面板正被聚焦且可见），标题 “Claude Code 需要确认”，正文 = `message`；
  - `done` / `error` → 仅当该面板当时**不可见**（隐藏标签页 / 其它窗口 / App 未激活）；
  - 长命令结束 → 见 6.13；
  - OSC 9 / 777 通知 → 带原文的通知（这是 Claude Code 在 SSH / tmux 场景下唯一能穿透的“带文本”信号）；单纯的 BEL → 只做应用内徽标，不发系统通知；
  - 每个面板限速（协议建议 SHOULD rate-limit，例如 1 条 / 分钟），`threadIdentifier` = 工作区名；
  - `userInfo` 带 `{workspaceID, worktreePath, tabID, paneID}`，点击 → 激活 App → `WindowManager` 把对应的窗口置前、选中工作树与标签、聚焦面板。
- **Dock 角标**：未查看的 `done` / `error` / `blocked` 数量；全部查看后清零。
- **声音**：可选，按状态分别开关（默认关）。
- **GUI 未运行时**（Phase 2 可选）：守护进程把 7501 / 通知 / 响铃事件入队，GUI 下次启动时提示“你不在的时候：…”；若把 helper 打包成 LSUIElement 的 `.app`，还能由 helper 直接发系统通知并在点击时唤起 Treemux 附着到对应会话（需 spike）。

### 6.16 设置项

```
通知
  ☑ Agent 任务完成时通知      ☑ 需要我确认时通知      ☑ 失败时通知
  ☑ 长命令结束时通知   阈值 [10] 秒
  ☑ 仅当面板不可见或应用未聚焦时通知
  ☐ 声音                      ☑ Dock 图标显示未读数
会话（Phase 1）
  ☑ 退出后保留后台会话        关闭面板时：(询问 | 保留在后台 | 终止)
  后台服务空闲 [10] 分钟后退出  字节日志上限 [16] MiB
AI 工具（Phase 2）
  恢复命令上报  Claude Code [未安装 / 已安装 vN] [查看将写入的内容…]   Codex [同左]
  ☑ 使用屏幕内容启发式推断状态（tmux / 远程零安装场景下是仅有的状态信号，默认开启）
```

### 6.17 opt-in hook 的设计红线（吸取 2026-04 的教训）

有了 7501，hook 的用途被压缩到两件事：① 给 **Claude Code / Codex 补 7577 恢复命令**（它们原生不上报；pi 原生上报）；② 给**没有 7501 的工具**（opencode / Gemini / Amp …）补状态。如果做，遵守：

1. **只在 Settings 里由用户显式打开**，没有横幅、没有“检测到就问”；安装前展示将要写入的完整内容（diff 预览 + 备份），随时可卸载，卸载只删自己写入的带标记条目。
2. **尊重各 CLI 对 hook 的沙箱**：Claude Code 与 Codex 的 hook 以 `setsid` 启动、没有控制终端，**不能写 `/dev/tty`**，stdout/stderr 会被捕获进上下文；Claude Code 唯一的官方通道是 hook 的 JSON 输出字段 `terminalSequence`（白名单 OSC 0/1/2/9/99/777/BEL，不含 7501/7577）。所以恢复命令上报要走 **本地控制 socket**：`SessionStart` hook 调用 `treemux-helper resume-report -- <<JSON`，用 spawn 时注入的 `TREEMUX_PANE_ID` 环境变量绑定面板（hook 进程继承该变量）。
3. **不替用户把 hook 推到远端**；远程主机需要单独安装这件事在 UI 上写明白。
4. 所有规则表（标题正则、屏幕特征、进程名 → 工具）都是**可更新的资源文件**，并保留“关闭启发式、只信自报”的开关——但在 tmux 与远端零安装场景下，启发式是唯一可用的信号，默认应为开启。

## 7. 分阶段实施路线图

> 工作量为单人（配合 AI 编码）粗估，含测试与手工验证；每个 Phase 都按 AGENTS.md 的规则在独立分支 + worktree 里做。Phase 之间没有强耦合，可以在 Phase 0 或 Phase 1 之后暂停观望。

### Phase 0 — 零守护进程的“AI 感知 + 通知”（3–4 人日）

**目标**：不改架构，先把现有信号接起来，让面板/标签/侧边栏/系统通知“活”起来；同时把状态模型、规则表、UI 组件做成 Phase 1–2 可以直接复用的形态。

| # | 任务 | 产出 |
|---|---|---|
| 0.1 | 升级 vendored libghostty 到 1.4.0（`ghostty_surface_foreground_pid`、`ghostty_surface_tty_name`、`ghostty_surface_paste_text`、`GHOSTTY_ACTION_SELECTION_CHANGED` 等）。先做 spike：取上游 CI 的 `GhosttyKit.xcframework` 或 `zig build -Demit-framework`，在独立分支验证现有 `ghostty_*` 调用无破坏性变化 | 新的 xcframework + 升级记录 |
| 0.2 | `SessionActivityEngine`（纯逻辑模块）：输入抽象事件（标题变化 / 提示符开始 / 命令结束 / 通知 / 响铃 / 进度 / 前台进程变化 / 屏幕文本 / 自报状态），输出“每个面板一条状态记录”（6.11 的模型与生命周期）。守护进程上线后同一模块原样复用 | 可单测的引擎 + 规则表（JSON 资源） |
| 0.3 | 接线 libghostty action：`DESKTOP_NOTIFICATION`（OSC 9/777）、`RING_BELL`、`COMMAND_FINISHED`、`PROGRESS_REPORT`、`onUserInput`、焦点变化 | `ShellSession.activity` 可观察属性 |
| 0.4 | 标题归一化与标题规则表：去掉 Claude Code 的 `✳ / ◐ / ◑` 前缀并把它当作 `working` 信号；解析 tmux `set-titles` 的 `S:W:程序 - "标题"`；按附录 A 的实测字符串识别 Codex / Gemini / Qwen / Copilot / Cursor / pi / opencode | 资源文件 |
| 0.5 | 前台进程识别：`foreground_pid` → `proc_pidpath` + `KERN_PROCARGS2` argv → `ProgramCatalog`（进程名 / 脚本路径规则，含 `node …/gemini`、`CURSOR_AGENT=1` 这类包装器）。触发时机：标题变化、命令开始/结束、可见 surface 上 1 Hz 轮询。升级受阻时用 T3 式 sysctl 启发式兜底 | “当前程序”标签 + 工具图标 |
| 0.6 | 屏幕文本启发式：`ghostty_surface_read_text` 读 viewport 末 N 行，节流到 ≤2 Hz，仅对已识别或疑似 agent 的面板启用（规则表见附录 A：`esc to interrupt`、`Do you want to proceed?`、`Working (…)`、`△ Permission required` 等） | 状态推断（working / blocked / idle） |
| 0.7 | UI 与通知：面板头徽标（工具图标 + 状态）、标签页图标/状态点、侧边栏 attention 指示、设置项（按状态开关通知/声音、长命令阈值、仅未聚焦时通知）、macOS 通知 + Dock badge + 点击路由到具体面板；颜色全部走主题 token（`accent` / `success` / `warning` / `danger`）；新增字符串补 zh-Hans | 完整可见的功能 |
| 0.8 | 清理遗留：删除无引用的 `Treemux/Support/AIHooks` 资源与 `project.yml` 中的 folder 引用、修正 README 中与实现不符的 “AI 工具检测” 描述、决定 `.agent` backend 的去留 | 技术债清零 |

**验收**：在 treemux 里运行 Claude Code / Codex / opencode / pi，面板头显示对应图标与状态；Claude Code 任务完成或请求权限时（App 失焦或面板不可见）收到带原文的系统通知，点击回到对应面板；`sleep 10` 结束时按设置可选通知；通过 SSH 在远端运行 claude / codex 也能识别（标题通道），标签页不再出现 `◐ Claude Code` 这类闪烁标题。

### Phase 1 — 本地会话守护进程 MVP + OSC 7501（8–11 人日）

**目标**：关闭 Treemux 后本地终端继续运行，重开后原样附着；Claude Code / Codex / pi 的状态改为协议自报。

| # | 任务 | 说明 |
|---|---|---|
| 1.1 | **Spike（2–3 天，先于一切）** | (a) 用一个最小 helper 作为 surface command 跑通 attach，在 Claude Code / Codex / pi / vim / htop 上验证回放 + 过滤 + 尺寸变化重绘；(b) **7501 探测应答的时序**：helper 在把 DA1（`CSI c`）转发给 libghostty 之前先把 `OSC 7501;?` 的应答写进 PTY，验证 Claude Code / pi 进入“支持”分支并开始上报；(c) `SMAppService` 注册 launchd agent，未签名 Debug 构建降级为 `posix_spawn`；(d) **登录 shell 语义**：守护进程自己启动 shell 后，环境、`~/.zshrc`/历史、utmp、`SSH_AUTH_SOCK`、TCC（`~/Documents`、`~/Desktop`）是否与今天 libghostty 的 `login -flp` 方案一致；(e) Sparkle 升级安装并重启时守护进程存活，新旧协议版本能协商 | — |
| 1.2 | `treemux-helper` target：`server`（PTY、环形日志、检查点、回放过滤器、OSC/CSI 分词器、会话注册表、空闲退出）与 `attach`（见 6.3–6.6） | 独立 executable，静态链接 Swift 运行库，随包签名公证 |
| 1.3 | **OSC 7501 消费端**（守护进程）：应答 `OSC 7501;?`（`?:states=idle,working,done,blocked,error:kinds=permission,question,auth`）、解析报告、按 `id` 建记录树、限额、生命周期（进程退出 / `OSC 133;A` 时清 working/blocked）；`EVENT program_status` 下发给 GUI，GUI 的状态徽标 / 通知 / 角标改由状态记录驱动（Phase 0 的启发式降为兜底） | Claude Code / Codex / pi 零安装精确状态 |
| 1.4 | App 侧改造（见 6.7）：`PaneSnapshot.sessionID`、附着/新建决策、`closePane` / `closeTab` 的“终止 / 保留在后台”语义、退出时的一次性说明、GUI 的控制连接 | `SessionBackend` 语义调整 |
| 1.5 | 侧边栏“后台会话”分组 + 启动时“N 个会话在后台运行”提示条 + 设置项 | 孤儿会话可重新附着 / 终止 |
| 1.6 | 测试：过滤器黄金用例（真机抓取各 TUI 的输出流）、7501 解析与生命周期用例、协议编解码、`sessions.json` 往返与旧状态文件迁移、真实 PTY 的集成测试 | — |

**验收**：开 3 个标签分别跑 claude / codex / `sleep 300`，Cmd-Q 退出 Treemux，`ps` 可见进程仍在；重开后布局一致、屏幕内容一致（同尺寸）；改窗口大小后再附着，TUI 正确重绘；面板头的状态与 Claude Code 自己的 spinner 一致（working / 等待确认 / 完成），无需安装任何 hook；关闭单个面板可选“保留在后台”，并能从侧边栏重新附着或终止；Sparkle 升级安装并重启后会话仍在；`restoreLastSession` 关闭时存活会话进入“后台会话”而不自动附着。

### Phase 2 — 程序恢复、远程与活动视图（6–8 人日）

| # | 任务 | 说明 |
|---|---|---|
| 2.1 | **OSC 7577** 消费端 + 信任规则 + “程序恢复”：守护进程给每个终端的首个进程注入 `OSC7577_TOKEN`，校验并落盘恢复命令；守护进程重启 / 机器重启后按记录的 `pi --session`、`claude --resume`、`codex resume`、`opencode --session` 原地恢复 agent；内置规则照 Rex 的白名单 + flag 过滤 + 目录限制 | pi 原生上报；Claude Code / Codex 需 2.3 的 opt-in hook |
| 2.2 | 守护进程侧前台进程识别（`tcgetpgrp`，对本地会话精确且省电）取代 GUI 轮询；图标目录资源化（JSON + Asset Catalog）；“活动”视图（跨工作区列出 agent 状态，点击跳转） | — |
| 2.3 | opt-in hook：`treemux-helper resume-report`（走本地控制 socket）+ Settings 里的显式开关与预览，为 Claude Code / Codex 补 7577 | 红线见 6.17 |
| 2.4 | 远程 **L1**（ssh 由守护进程启动，接入现有 ControlMaster 复用；7501 探测由本地守护进程代答）+ **L2**（远端 tmux 探测、自动启用、安装提示；`tmux display -p` 批量取窗格前台程序） | 详见 6.8 |
| 2.5 | （可选，spike）把 helper 打包成 LSUIElement 的 `.app`，GUI 未运行时由 helper 自己发系统通知，点击唤起 Treemux 并附着到该会话；守护进程升级时用 stdio 继承 PTY master fd 交接（Paradev 的做法） | 领先 Rex 的点 |

### Phase 3 — 自动化面与增强（4–6 人日）

| # | 任务 | 说明 |
|---|---|---|
| 3.1 | `treemux` CLI（`ls / new / run / send / capture / wait / events / kill`，JSON 输出），让 agent 和脚本可以驾驭 treemux（对标 `rex`、`t3`），并附带一份 skill 文档 | 守护进程的控制连接天然就是 CLI 的后端 |
| 3.2 | 为没有 7501 的工具（opencode 插件、Gemini hooks）提供可选的状态 hook；opencode 默认 TUI 不监听端口，`--port` 模式下可经 SSE 拿到更精确的状态 | 按需 |
| 3.3 | 构建上游 `libghostty-vt`（已含 7501 effect 回调与 snapshot API）放进守护进程做 headless VT：后台（GUI 未运行时）的屏幕文本启发式、CLI `capture`、带重排的屏幕快照（尺寸变化时替代“回放 + SIGWINCH”） | vt API 仍标注不稳定，需薄封装 |

### Phase 4+ — 远端 helper 与 fork 评估（独立立项，不在本轮承诺）

- **L3 远端 helper**：Linux 静态二进制 + `ssh -L` 转发 + 本地守护进程断线自动重连并回放（mosh 级体验）；参考 cmux 的“manifest 内嵌 SHA-256 + 多平台产物 + 版本目录 + token”投递与 Wave 的 `wsh` semver 重传。
- **libghostty fork（custom I/O / PROGRAM_STATUS action）**：参考 T3 Code 的 `use_custom_io` / `ghostty_surface_feed_data` 与 cmux 的 `GHOSTTY_ACTION_PROGRAM_STATUS`，GUI 直接连守护进程喂字节，省掉 attach 进程；代价是维护一个 Ghostty fork 的 xcframework。
- **Agent 原生 API 的深度集成**：`claude agents --json`、Codex app-server、pi RPC、opencode `--port`，为“活动”视图提供比终端信号更完整的信息（见附录 A.2–A.4 的“原生 API”条目）。

### 里程碑总览

```
Phase 0 (3–4d)   AI 感知 + 通知（标题 / OSC 777·9·133 / 响铃 / 进程 / 屏幕文本）
Phase 1 (8–11d)  本地会话守护进程 MVP + OSC 7501      ← “关掉 App 会话不中断” + 零安装精确状态
Phase 2 (6–8d)   7577 程序恢复、L1/L2 远程、活动视图、图标目录
Phase 3 (4–6d)   CLI、headless VT、非 7501 工具的 hook
Phase 4+         L3 远端 helper、libghostty fork、Agent 原生 API
```

## 8. 风险、顺带发现与需要你拍板的问题

### 8.1 风险与缓解

| # | 风险 | 影响 | 缓解 |
|---|---|---|---|
| R1 | **回放保真**：尺寸变化后依赖 TUI 响应 SIGWINCH 重绘；个别程序不重绘；环形日志被截断 | 重新附着后屏幕残缺 | 回放结束后“抖动重绘”（±1 行再恢复）；停在提示符的会话改为“清屏 + 提示 + 重画提示符”；面板头提供“重绘”；Phase 3 用 libghostty-vt 的带重排快照兜底。T3 / Rex 用同样的回放模型，说明这条路可行 |
| R2 | **签名 / 公证 / launchd / TCC**：`SMAppService` 需要签名；Sparkle 替换 App 包后旧守护进程仍在跑；守护进程启动的 shell 的 TCC 归属与今天不同 | 发布受阻，或后台 shell 访问 `~/Documents`、SSH key 时行为变化 | 放在 Phase 1 的 spike (c)(d)(e) 里最先验证；未签名 Debug 构建降级为 `posix_spawn`；守护进程静态链接 Swift 运行库；协议带版本 |
| R3 | **守护进程崩溃 = 其上全部会话丢失** | 与 tmux server 崩溃同级 | 守护进程保持极小、不引入第三方解析库；过滤器有黄金用例；崩溃后用“继承历史 + 程序恢复”把体验拉回到今天之上 |
| R4 | **用户自己的 tmux / 嵌套** | L2 自动包一层 tmux 时与用户习惯冲突；Claude Code 在 tmux 里不上报 7501 | L2 用独立 socket（`-L treemux`）+ `-f /dev/null`，不读用户配置；现有“被动检测用户 tmux”的逻辑保留；tmux 场景下靠标题 / 屏幕 / OSC 777(passthrough) |
| R5 | **启发式误报**（标题正则、屏幕特征随 CLI 版本变化） | 状态显示错误 | 规则表资源化、可热更新；默认保守；设置里可关；自报（7501）永远优先 |
| R6 | **libghostty 升级**（1.3.x → 1.4.0+）带来行为变化 | 现有终端功能回归 | 在独立分支升级并跑全量测试；`libghostty-vt` API 仍标注不稳定，用薄封装隔离 |
| R7 | **重蹈 2026-04 的覆辙**：横幅引导、自动改用户配置、私有协议 | 再次被整体移除 | hook 只做 opt-in（6.17）；采用公开协议 7501/7577；Phase 0 不碰任何用户配置 |
| R8 | **资源与功耗**：守护进程常驻、隐藏面板的轮询、大日志回放 | 内存 / CPU / 电量 | 守护进程空闲退出；轮询只针对可见 surface；回放上限 16 MiB；现有 `suspendHiddenSurfaces` 机制保留 |
| R9 | **安全**：任何能连上 socket 的进程都能注入按键；7577 恢复命令可被 `cat` 一个伪造文件注入 | 本地同用户攻击面 | socket 0600 + `getpeereid`；7577 的 token + 时间窗 + pid 校验 + 信任规则（白名单 / flag 过滤 / 目录限制）一个都不能省 |

### 8.2 调研过程中顺带发现的 treemux 小问题

1. `Treemux/Support/AIHooks/{notify.sh, notify-codex.sh, treemux-notify.js}` 仍作为 folder resource 随包分发（`project.yml:50`），但已无任何代码引用。
2. `README.md` 仍写着 “Agent 会话（集成 Claude Code 等 AI 工具）”“AI 工具检测（Claude、Codex 等）”，与实现不符；`SessionBackendConfiguration.agent` 仅剩测试引用。
3. `TreemuxGhosttyController` 已把 OSC 9/777 转成 `onDesktopNotification`、把 OSC 133;D 转成 `COMMAND_FINISHED`，但 `ShellSession` 一个都没接；`RING_BELL` 对所有响铃一律 `NSSound.beep()`（Codex 在未知终端里就是用 BEL 表示“回合完成 / 需要审批”）。
4. 标签页标题直接取自 OSC 0/2：Claude Code 工作时每 960 ms 在 `◐` / `◑` 之间切换，标签页会跟着闪烁并被原样写进 `workspace-state.json`；tmux 的 `set-titles` 格式 `会话:窗口:程序 - "标题"`（形如 `7:0:claude - "…"`）也原样显示。`ShellSession.detectTmux` 已经能识别这个格式，但标题没有做归一化。
5. OSC 7（cwd）只接受本机 hostname，SSH 远端的 cwd 上报被 libghostty 丢弃，这是远端面板 cwd 一直不准的根因。
6. `ShellSession.defaultEnvironment()` 里 `TERM_PROGRAM=Treemux` 确实生效（libghostty 的 `env_override` 在最后应用），其副作用是 Codex / Copilot 等只看 `TERM_PROGRAM` 的工具把 treemux 当未知终端。

### 8.3 需要卡皮巴拉拍板的问题

| # | 问题 | 建议 |
|---|---|---|
| Q1 | 退出 Treemux 时默认**保留**后台会话吗？是否首次提示一次？ | 默认保留 + 首次一次性说明；有前台程序在跑时才提示 |
| Q2 | 关闭单个面板的默认行为 | 有前台程序时“询问（终止 / 保留在后台）”，否则直接终止；可在设置里改成固定行为 |
| Q3 | 远端会话是否默认自动启用 tmux（检测到就用）？ | 自动探测，首次连接某主机时提示一次“启用远程会话保持”，记住选择；没有 tmux 时只显示安装命令，不自动安装 |
| Q4 | 是否接受“把 `TERM_PROGRAM` 改成 `ghostty`”的兼容开关（让 Codex / Copilot 等发结构化通知） | 做成设置项，默认不改（Claude Code 靠 `TERM` 已经生效；7501 之后 Codex 不再依赖它） |
| Q5 | 是否要做 `treemux` CLI / “活动”视图 / 菜单栏指示器 | “活动”视图放 Phase 2；CLI 放 Phase 3；菜单栏指示器先不做（用系统通知 + 侧边栏代替） |
| Q6 | opt-in hook（仅为 Claude Code / Codex 补“重启后恢复会话”）是否接受 | 接受，但严格按 6.17 的红线；pi 不需要 hook |
| Q7 | AI 工具图标：统一风格的单色字形 vs 各家品牌 logo | 单色字形（商标风险小、可随主题着色；Rex 也是这么做的） |
| Q8 | 是否同意升级 vendored libghostty 到 1.4.0 | 同意（`foreground_pid` 是 Phase 0 本地识别的关键）；在独立分支先验证 |
| Q9 | L3 远端 helper（Linux 静态二进制）是否立项 | 本轮不做；Phase 2 的 L1/L2 落地后按实际需要再评估 |

## 附录 A：各 AI CLI 的终端集成面速查

> 来源：本机安装的二进制 / 源码 / 官方文档的只读调研（未启动任何交互会话、未发送 prompt）。**[已验证]** = 在二进制 / 源码 / 官方文档中直接读到；**[推断]** = 由证据推出。关键条目（Claude Code 的 `terminalSequence` / `xterm-ghostty` / `preferredNotifChannel` / “probe: OSC 7501 reply” 日志字面量，Codex 的 `7501;` 字面量，Ghostty 上游 PR #14560 等）已由主报告作者二次抽查。完整证据见 `raw/ai-cli-integration.md`。

### A.1 汇总

| CLI（本机版本） | hooks | 自带通知 / 状态上报 | 标题 | 进程形态 | 默认屏幕 |
|---|---|---|---|---|---|
| **Claude Code** 2.1.319 | 35 个事件；`~/.claude/settings.json`、`.claude/settings.json`、`.local.json`、插件、`--settings`；hook 进程 `setsid`、无控制终端，**不能写转义序列**，唯一通道是 JSON 输出 `terminalSequence`（白名单 OSC 0/1/2/9/99/777/BEL） | **OSC 7501**（需应答探测；tmux 内不上报；`CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1` 关闭）；通知 `preferredNotifChannel=auto`：`TERM=xterm-ghostty` → **OSC 777**，SSH 下有效；OSC 9;4 仅 `TERM_PROGRAM=ghostty` | `✳`(空闲) / `◐`↔`◑`(工作中，960 ms) + 会话标题；支持 7501 时无前缀 | Bun 原生，`comm=claude`；子进程 env `CLAUDECODE=1`、`CLAUDE_CODE_SESSION_ID`、`CLAUDE_PID` | 默认 fullscreen（备用屏幕），`tui: default\|fullscreen` |
| **Codex** 0.172.0 | 14 个事件；`~/.codex/hooks.json`、`.codex/hooks.json`、`config.toml`；hook `setsid` | **OSC 7501**（stdout 是 TTY 即上报，无需探测）；通知 `tui.notifications=true`、`notification_method=auto`（已知终端 → OSC 9 / OSC 777，否则 BEL）、`notification_condition=unfocused`（依赖终端发 focus 事件）；`notify = [...]` 外部程序 | 盲文 spinner / `[ ! ] Action Required` / `线程名 \| 项目名`（可配置） | Rust 原生，`comm=codex`；env `CODEX_SANDBOX`、`CODEX_THREAD_ID` | 备用屏幕（`--no-alt-screen`）；启动即发 DA1/DA2/`CSI ?u`/DECRQM/OSC 10;?/11;? |
| **pi** 1.7.0 | extensions：`~/.pi/agent/extensions`、`.pi/extensions`（`agent_settled` 才是空闲信号） | **OSC 7501**（需应答探测；`PI_PROGRAM_STATUS=0` 关）；**OSC 7577**（有 `OSC7577_TOKEN` 才上报）；无通知序列 | `π - <会话名> - <目录>`（静态） | node 脚本，`comm=pi`；env `AI_AGENT=pi`、`PI_CODING_AGENT=true`、`PI_SESSION_ID` | 默认 fullscreen |
| **opencode** 1.3.17 | 插件：`~/.config/opencode/plugins`、`.opencode/plugins`；事件 `session.status{busy\|idle\|retry}`、`permission.asked`、`question.asked` | **无**任何通知序列，无 7501 | `OpenCode` / `OC \| <标题>`（静态） | Bun，`comm=opencode` | 备用屏幕；默认 TUI 不监听端口 |
| **Gemini CLI** 0.23.0（线上 0.73） | 11 个事件；`~/.gemini/settings.json` | `general.enableNotifications`（默认关）→ OSC 9 / **OSC 777**；无 7501 | 动态：`✦  Working…` / `✋  Action Required` / `◇  Ready`（+ 上下文） | `node …/gemini` | inline |
| Amp | 仅插件事件 | `afplay` / BEL / OSC 777 | 不写标题 | Bun 原生 `amp` | 备用屏幕 |
| Cursor CLI | 21 个事件；`~/.cursor/hooks.json` | 默认开：ghostty/warp → OSC 777 | `Cursor Agent (<branch>)` | `node index.js` + `CURSOR_AGENT=1` | inline |
| Copilot CLI | 14 个事件；`~/.copilot/hooks/*.json` | OSC 777（默认关）；**OSC 9;4 默认开** | `<intent> - <title> - GitHub Copilot` | Node SEA `copilot` | 备用屏幕 |
| Qwen Code 0.29.1 | Claude 风格 hooks | **OSC 7501**（`app=qwen-code`） | `Qwen - <dir>` + `◐`/`✳` | node | 备用屏幕 |
| Goose 1.61 | 插件 hooks | **OSC 7501**（`app=goose`） | `🪿 <dir>`（静态） | Rust `goose` | — |
| Kiro CLI 3.7 | `.kiro/hooks/*.json` | **OSC 7501**；`auto\|bell\|osc9` | 默认关 | 原生 | inline |
| Aider 0.86 | 无 | 无（`--notifications` → osascript） | 无 | Python | inline |

### A.2 Claude Code 细节

- hook 事件：`PreToolUse, PostToolUse, PostToolUseFailure, PostToolBatch, Notification, UserPromptSubmit, UserPromptExpansion, SessionStart, SessionEnd, Stop, StopFailure, SubagentStart, SubagentStop, PreCompact, PostCompact, PreModelSwitch, PostModelSwitch, PermissionRequest, PermissionDenied, …` [已验证]。stdin 公共字段 `session_id, prompt_id, transcript_path, cwd, permission_mode, hook_event_name`；`Stop` 带 `last_assistant_message`；`Notification.notification_type` 含 `permission_prompt`（提示出现约 6 s 后才发）、`idle_prompt`（约 60 s）、`agent_needs_input`、`agent_completed` 等；`PermissionRequest` 在权限框弹出的瞬间触发，比 `Notification` 及时。
- 官方文档（terminal-config.md “See session status in your terminal”）：*“If your terminal implements the OSC 7501 Program Status Protocol, it can show whether each interactive Claude Code session is working, waiting on you, or done… There is nothing to turn on in Claude Code.”* 需要 ≥ v2.1.295；tmux 内不生效；`--bg` 后台会话不上报。
- 7501 映射：busy → `working`（`msg` = 工作细节）；waiting → `blocked`（`kind`：permission prompt / sandbox request / worker request / goal proposal → `permission`，input needed → `question`）；上轮完成 → `done`；stopped → `idle`；认证类错误 → `blocked kind=auth`；后台 teammate 以 `id` + `title` 单独上报；退出 `state=clear`。[已验证]
- 通知时机（官方文档）：“When Claude finishes a task or pauses for a permission prompt, and you appear to be away from the terminal, it fires a notification event.” SSH 下保持 `auto` 即可在 Ghostty 系终端收到桌面通知。
- 屏幕特征：`esc to interrupt`、`Do you want to proceed?`、`tell Claude what to do next`、`No, and ask again next time`；spinner 帧 `· ✢ ✳ ✶ ✻ ✻`。[已验证]
- 另发 OSC 133（`A;redraw=0` 开始，`C` + `D` 结束）与同步输出 2026 —— 对回放过滤器意味着这些序列都应原样保留。
- Agent 原生 API：`claude agents --json`（所有会话的 `state: working|blocked|done|failed|stopped`、`pid`、`status: busy|waiting|idle`、`waitingFor`）；`claude -p --output-format stream-json`（`CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1` 时输出 `session_state_changed: running|idle|requires_action`）；`claude --bg` + `claude attach <id>`。会话文件 `~/.claude/projects/<cwd 转义>/<session-id>.jsonl`。

### A.3 Codex 细节

- hook 事件：`PreToolUse, PermissionRequest, PostToolUse, PreCompact, PostCompact, SessionStart, SessionEnd, UserPromptSubmit, SubagentStart, SubagentStop, Stop, Interrupt, PreModelRequest, PostModelRequest`；非 managed hook 需在 `/hooks` 里信任。
- 7501：`ESC ] 7501 ; state=<idle|working|blocked|done|error> : app=codex [:kind=…] [:id=<dialog-id>] ST`；`done` / `error` 保持到用户按键/粘贴/点击；退出 `state=clear`。[已验证]
- `notify` 配置：最后一个 argv 是 JSON `{"type":"agent-turn-complete"|"input-required"|…,"thread-id","turn-id","cwd","last-assistant-message",…}`。
- 屏幕特征：`Working (` … `esc to interrupt`、`Thinking`、`Reconnecting to server…`、`% context left`、`Waiting for verification…`、`Trust this folder?`。[已验证]
- 原生 API：TUI 是 `codex app-server` 的客户端（stdio / `--listen ws://|unix://`），协议 v2 含 `thread/start|resume`、`turn/start|steer|interrupt`、审批请求 `item/commandExecution/requestApproval` 等、通知 `thread/status/changed`（`waitingOnApproval|waitingOnUserInput`）、`turn/completed`；`codex exec --json`；`codex queue --thread <id> --message <text>`。

### A.4 pi 细节

- 7501：探测 `\x1b[>7u\x1b[?u\x1b]7501;?\x1b\\x1b[c`（应答须先于 DA1）；报告 `ESC ] 7501 ; state=…:app=pi[:kind=…][:msg=<b64>] ST`；`blocked` 的 kind：`confirm` → permission、`select/input` → question、登录 → auth。[已验证]
- 7577：仅在终端设置 `OSC7577_TOKEN` 时上报（`pi --session <uuid>`）。[已验证，Rex 本机实测]
- 屏幕特征：`Working (esc to interrupt)`、`Retrying (n/m) in Ns... (esc to cancel)`、`Compacting context... (esc to cancel)`。RPC：`pi --mode rpc`（`get_state{isStreaming,isCompacting,sessionId,sessionFile}`）。

### A.5 其它要点

- opencode：权限弹窗 `△ Permission required`，选项 `Allow once / Allow always / Reject`，页脚 `△ N Permission(s)`；默认 TUI **不监听任何端口**，`opencode --port N` 后才有 `GET /event`(SSE)、`/session/status`、`/tui/*`。
- Claude Squad 的屏幕匹配串可借鉴：Claude `No, and tell Claude what to do differently`、aider `(Y)es/(N)o/(D)on't ask again`、Gemini `Yes, allow once`。
- 所有 CLI 的 hook 进程都拿不到 tty（Claude / Codex 明确 `setsid`），Gemini / opencode / pi 的“写 `/dev/tty`”可行性**未实测**。[推断]

### A.6 给 treemux 规则表的草稿

**进程 → 工具**（`comm` / argv / 脚本路径 / 子进程 env）：

| 工具 | 匹配 |
|---|---|
| claude-code | `comm=claude`；或 argv 含 `@anthropic-ai/claude-code`；或子进程 env `CLAUDECODE=1` |
| codex | `comm=codex`；argv 含 `@openai/codex` |
| opencode | `comm=opencode`；argv 含 `opencode-ai` |
| pi | `comm=pi`；env `PI_CODING_AGENT=true` |
| gemini | argv 含 `/gemini`（`node …/gemini`） |
| cursor-agent | argv0 `index.js` + env `CURSOR_AGENT=1` |
| copilot | `comm=copilot` |
| amp / goose / qwen / kiro-cli / aider | 同名 `comm`（aider 为 python + `aider` 脚本路径） |

**标题 → 状态**：

| 工具 | working | blocked | idle |
|---|---|---|---|
| Claude Code | 前缀 `◐` 或 `◑`（交替） | —（靠 OSC 777 / 7501） | 前缀 `✳` |
| Codex | 盲文 spinner 段（`⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏`） | `[ ! ] Action Required` / `[ . ]` | — |
| Gemini | `✦  Working…` / `⏲  Working…` | `✋  Action Required` | `◇  Ready` |
| Qwen Code | 前缀 `◐ ` | — | 前缀 `✳ ` |
| tmux `set-titles` | 先解析 `S:W:程序 - "标题"`，再对内层标题套用上表 | | |

**屏幕文本 → 状态**（viewport 末 30 行，连续两次一致才生效）：

| 状态 | 特征串 |
|---|---|
| working | `esc to interrupt`、`Working (`、`Thinking`、`esc cancel`、`esc again to interrupt`、`(esc to cancel` |
| blocked | `Do you want to proceed?`、`Action Required`、`Permission required`、`(Y)es/(N)o`、`Allow once`、`Trust this folder?`、`tell Claude what to do` |

## 附录 B：OSC 7501 / OSC 7577 速查

> 两个协议均由 Superlogical（Rex）以“通用终端协议”的名义公开发布，规范原文：`https://www.superlogical.com/rex/docs/build/program-status`、`…/build/program-resume`（子调研抓取的全文快照在 `/tmp/research/rex/llms-full.txt`，未随仓库提交）。以下为与实现直接相关的要点摘录。

### B.1 OSC 7501 Program Status

```
报告：  OSC 7501 ; pairs ST          pairs := pair (":" pair)*，pair := key "=" value
探测：  OSC 7501 ; ? ST
应答：  OSC 7501 ; ? : states=idle,working,done,blocked,error : kinds=permission,question,auth ST
```

| 键 | 取值 | 说明 |
|---|---|---|
| `state` | `idle` / `working` / `done` / `blocked` / `error` / `clear` | 必填；无法识别的值 → 整条报告忽略（便于以后加新状态） |
| `id` | `segment(/segment)*`，每段 `[A-Za-z0-9_.+-]{1,32}` | 缺省为根记录；`/` 表示父子关系；每次报告**整体替换**该记录 |
| `kind` | `permission` / `question` / `auth` | 仅 `blocked` 有效 |
| `progress` | 0–100 | 缺省 = 不确定 |
| `app` | `[A-Za-z0-9_.+-]{1,32}` | 程序的稳定标识（`claude-code`、`codex`、`pi`…），用于图标/过滤；子记录继承最近的祖先 |
| `title` / `msg` | base64 UTF-8 单行 | 不得含控制字符；终端不得把它当标记语言，显示到网格外时应中和双向覆盖字符 |

- **生命周期**：进程退出或新提示符开始（OSC 133 `A`）时，终端**必须**丢弃 `working` / `blocked`，可丢弃 `idle`；`done` / `error` 两种情况下都保留，直到终端决定不再显示（例如用户回到终端按键时）。没有心跳，不得要求重发。
- **探测**：可选。支持的终端必须以 `?` 应答；程序在发探测后紧接着发 DA1（`CSI c`），若 DA1 的应答先到就视为不支持——所以**应答必须抢在 DA1 之前**。
- **限额**：整条序列 ≤ 4096 B；`msg` 解码后 ≤ 2048 B；`title` ≤ 192 B；`app` ≤ 32 B；`id` ≤ 128 B / 每段 32 / 8 层；每终端 ≤ 256 条记录。
- **安全**：报告是不可信输入；终端回写的只有探测应答；对记录触发的终端外动作（通知、声音）应当限速。
- **与其它序列**：OSC 9;4 可映射为根记录（但收到过 7501 后应停止映射）；OSC 9/99/777 是一次性事件；OSC 133 只能说明命令在跑/结束。

### B.2 OSC 7577 Program Resume

```
报告：  OSC 7577 ; pid=<n>:time=<epoch>:argv=<b64>,<b64>…[:cwd=<b64>][:need=<keys>]:mac=<sha256> ST
清除：  OSC 7577 ; pid=<n>:time=<epoch>:clear=1:mac=<sha256> ST
```

- `mac` = `SHA-256("<body 不含 :mac=>" + ":" + token)`，token 来自终端注入给**该终端首个进程**的环境变量 `OSC7577_TOKEN`（22–64 个随机字符，每终端独立，**不得转发到 ssh / 容器 / 沙箱**）。有该变量即视为终端支持；没有探测。
- 终端先校验 `mac`、`time`（与本机时钟相差 ≤ 60 s，且不早于同一 `pid` 的上一条）、再做 `pid` 校验（活着、同用户、控制终端匹配等），然后才决定是否接受；规范把信任模型完全交给终端。恢复时在**用户 shell 的环境**里执行命令（无法携带环境变量）。
- `pid` 用于生命周期：拥有者进程退出后记录应被清除（但“终端结束前刚退出”的情况应视为仍在运行，以便重启后恢复）。
- Rex 的信任规则示例：`claude --resume <uuid>`（保留 44 个 flag / 丢弃 12 个）、`codex resume <uuid>`、`opencode --session <id>`、`pi --session <uuid>`；可按目录限制（`resume.trust.claude.dir`）、按 flag 丢弃/拒绝（`--dangerously-skip-permissions` 默认不允许）；目前实际会原生上报的只有 pi（≥ 1.6.1）和通过 Rex hook 的 Claude Code。

### B.3 现有实现一览

| 实现 | 位置 |
|---|---|
| 规范与终端侧参考实现 | Rex（Go server 内 headless libghostty + 客户端 fork 的 `PROGRAM_STATUS` action） |
| Ghostty 上游 | `src/terminal/osc/parsers/program_status.zig`（VT 层解析）；libghostty-vt 的 `GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS` 回调（PR #14560，2026-10-06 合并，仅在设置了 effect 时应答探测）；完整版 libghostty 的 `src/termio/stream_handler.zig` 仍把 `.program_status` 列为 Unimplemented |
| cmux | Ghostty fork 暴露 `GHOSTTY_ACTION_PROGRAM_STATUS`（`docs/ghostty-fork.md:125-144`） |
| 程序侧 | Claude Code ≥ 2.1.295、Codex ≥ 0.163.0、pi ≥ 1.1.0、Qwen Code、Goose、Kiro CLI |

## 附录 C：参考资料

**直接点名的两个产品**

- T3 Code：`https://github.com/pingdotgg/t3code`（`docs/internals/01_architecture.md`、`docs/user/remote-access.md`、`docs/user/background-service.md`、`apps/server/src/terminal/Manager.ts`、`packages/ssh/src/tunnel.ts`、`apps/desktop/src/app/DesktopApp.ts`）
- Rex：`https://www.superlogical.com/rex/docs/installation`；全文档 `https://www.superlogical.com/rex/docs/llms-full.txt`；`features/session-restore`、`build/program-status`、`build/program-resume`、`customize/resume-rules`、`automate/cli`、`automate/server-api`

**同类产品**

- cmux：`https://github.com/manaflow-ai/cmux`（`docs/agent-hooks.md`、`docs/agent-session-tracking-spec.md`、`docs/local-tmux.md`、`docs/remote-daemon-spec.md`、`docs/ghostty-fork.md`、`docs/notifications.md`）
- Warp：`https://github.com/warpdotdev/warp`（AGPL 客户端，2026-04-28 开源）；`https://docs.warp.dev/terminal/sessions/session-restoration`；`https://docs.warp.dev/terminal/warpify/ssh`；Claude Code 插件 `warpdotdev/claude-code-warp`（`scripts/warp-notify.sh`）
- Wave Terminal：`https://github.com/wavetermdev/waveterm`（`docs/docs/durable-sessions.mdx`、`pkg/jobmanager/jobmanager.go`）
- WezTerm：`https://wezfurlong.org/wezterm/multiplexing.html`（`mux/src/localpane.rs`）
- Zellij：`https://github.com/zellij-org/zellij`（`docs/ARCHITECTURE.md`）
- Paradev（原 Superset）：`https://github.com/ParadevAI/Paradev`（`packages/pty-daemon`）；`https://docs.paradev.com/keep-agents-running`
- Emdash：`https://github.com/generalaction/emdash`（`apps/workspace-server/docs/daemon.md`）
- Claude Squad：`https://github.com/smtg-ai/claude-squad`（`session/tmux/tmux.go`）
- tmux-resurrect / tmux-continuum：`https://github.com/tmux-plugins/tmux-resurrect`、`…/tmux-continuum`
- iTerm2：`https://iterm2.com/documentation-restoration.html`、`documentation-tmux-integration.html`、`claude-code-integration.html`、`documentation-escape-codes.html`
- VS Code 终端：`https://code.visualstudio.com/docs/terminal/advanced`、`/docs/terminal/shell-integration`
- Crystal：`https://github.com/stravu/crystal`（已弃用）；Conductor：`https://conductor.build`（闭源，已被 Meta 收购）

**Ghostty / libghostty**

- `https://github.com/ghostty-org/ghostty`：`include/ghostty.h`、`include/ghostty/vt/*.h`、`src/termio/Exec.zig`、`src/Surface.zig`、`src/termio/stream_handler.zig`、`src/pty.zig`、`src/config/Config.zig`、`macos/Sources/Ghostty/Ghostty.App.swift`
- #424 persistent sessions 设计讨论、#2010 daemon mode、#10219、PR #12870 surface attach/detach（未合并）、PR #12962 Linux session restore（未合并）、PR #14560 libghostty-vt program status（已合并）
- Go 绑定（Rex 使用）：`https://github.com/mitchellh/go-libghostty`

**AI CLI**

- Claude Code：`https://code.claude.com/docs/en/hooks.md`、`/terminal-config`、`/settings-reference#preferrednotifchannel`、`/env-vars`
- Codex：`~/.codex/config.toml`（`tui.notifications`、`tui.notification_method`、`notify`、`hooks`）及 `codex-rs/tui/src/terminal_program_status.rs`
- pi：`~/.pi/agent/docs/extensions.md`、`pi-tui/dist/program-status.js`
- opencode：`packages/plugin/src/index.ts`；Gemini CLI：`packages/cli/src/utils/{terminalNotifications,windowTitle}.ts`

## 附录 D：子调研原始报告

四份子调研的完整输出（含文件路径 + 行号、命令输出）随本报告一并提交在 `raw/` 目录，**未逐条复核**，以本正文的结论为准；与正文冲突处均以正文（已二次核实）为准。已对远端主机名 / 内网地址做脱敏。

| 文件 | 内容 |
|---|---|
| `raw/t3code.md` | T3 Code 源码级调研（架构、持久化、远程、感知、通知，含行号） |
| `raw/rex.md` | Rex 文档 + 本机安装实测（launchd、socket、SQLite 快照、CLI/API、OSC 7501/7577） |
| `raw/survey.md` | 其它终端 / 编排工具横向调研（cmux、Warp、Wave、WezTerm、Zellij、Paradev、Emdash、iTerm2、VS Code、Ghostty 上游…） |
| `raw/ai-cli-integration.md` | 各 AI CLI 的 hooks / 通知 / 标题 / 屏幕特征 / 进程形态 / 原生 API |

> 注：子调研在 `/tmp/research/` 下还留有克隆的仓库与抓取的网页（t3code、cmux、wezterm、waveterm、zellij、ghostty 上游、Rex `llms-full.txt` 等），机器重启后会丢失；需要时可按附录 C 的链接重新获取。
