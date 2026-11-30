# 会话持久化与 AI 感知：交接文档（供后续 Agent 继续）

- 日期：2026-11-30
- 状态：Phase 0 / 1 / 2 / 3 已合并进 `main`（`891892d`）；本文档是**唯一权威的交接入口**，后续 Agent 请先完整阅读本文件，再读它引用的资料。
- 依据的研究报告：`docs/research/2026-11-30-session-persistence-and-agent-awareness/README.md`（下称"报告"），子调研在 `raw/`。
- 实现记录：`docs/plans/2026-11-30-agent-awareness-phase0.md`、`docs/plans/2026-11-30-session-daemon-phase1.md`、`docs/plans/2026-11-30-program-resume-remote-phase2.md`。
- 真机集成脚本：`scripts/tests/treemux_helper_integration.py`。

## 0. 给下一个 Agent 的规则（来自 `AGENTS.md`，必须遵守）

- 与卡皮巴拉（用户）沟通用中文，称呼"卡皮巴拉"；**代码注释用英文**。
- 任何代码修改都必须 **新建分支 + 新建 worktree**（`.worktrees/<branch，/ 换成 +>/`），主目录始终停在 `main`；完成后合并回 main 并 `git worktree remove`。每个 Phase / 工作流一个分支。
- 新增用户可见字符串必须用 `LocalizedStringKey`，并在 `Treemux/Localizable.xcstrings` 补 `zh-Hans`（可用下面的脚本思路：读 JSON、追加 `zh-Hans` 条目、`ensure_ascii=False, indent=2` 写回，顺序保持与 Xcode 一致）。
- 颜色一律走 `ThemeManager` token（`accentColor` / `successColor` / `warningColor` / `dangerColor` / `textMuted` …），不得写死。
- 新增源文件后要 `xcodegen generate`（`Treemux.xcodeproj/project.pbxproj` 是提交进仓库的）。
- 编译完成后告知用户运行：`rm -rf ~/.treemux-debug/ && open ~/Library/Developer/Xcode/DerivedData/Treemux-fbvzemhsknohjwfflqakdhefxzwi/Build/Products/Debug/Treemux.app`（编号 `fbvzemhsknohjwfflqakdhefxzwi` 对应主仓库路径；在 worktree 里编译时 DerivedData 不同，最终合并后要在主目录编译一次）。
- **不要**在排查问题时 `pkill -f "treemux-helper server"`：这会杀掉用户正在运行的守护进程和它持有的全部会话（2026-11-30 已发生过一次误杀）。需要隔离时用独立的 `--state-dir`；要跑隔离的 GUI 用 `TREEMUX_STATE_DIR=/tmp/x/state`（`HOME=` 覆盖对 `FileManager.homeDirectoryForCurrentUser` 无效）。

## 1. 目标与用户已拍板的决策

目标（报告 §1）：(1) 关闭 Treemux 后本地/远程终端不中断；(2) 零安装识别终端里的 AI 工具（Claude Code / Codex / pi / opencode …），显示图标与状态，完成 / 需要确认时通知。

与 Rex / T3 Code 对齐的核心结论（报告 §6.1–6.3）：**PTY 的所有权必须离开 GUI 进程**；GUI 里的 libghostty 只是"显示器"，通过运行一个极小的 attach 客户端接入；守护进程不理解屏幕，只理解控制序列边界（回放过滤、OSC 7501/7577）；AI 状态走公开协议 OSC 7501，不往任何 AI 工具的配置里写 hook。

用户拍板（2026-11-30，以此为准，覆盖报告中相冲突的建议）：

| # | 决定 |
|---|---|
| D1 | **不做任何 hook**（报告 6.17 的 opt-in hook、Claude Code / Codex 的 7577 恢复命令、非 7501 工具的状态 hook 全部不做）。因此机器重启 / 守护进程重启后，只有 pi 会自动恢复 agent 会话；Claude Code / Codex 需要用户自己 `claude --resume`。 |
| D2 | **去掉"后台会话"侧边栏分组与启动横幅**（"有 N 个终端会话正在后台运行…"），用户明确不需要，Rex / T3 也没有。会话持久化只在"退出 Treemux 后进程继续跑、下次启动按布局原样重新附着"这一个意义上存在。 |
| D3 | **关闭面板 / 标签 = 终止进程**，去掉"终止 / 保留在后台 / 取消"的询问与对应设置项。 |
| D4 | 退出时默认保留会话（`keepRunningOnQuit`）并保留首次一次性说明；"空白窗口"（`restoreLastSession = false`）模式下退出时直接终止全部会话（没有布局可恢复就不保留进程）。 |
| D5 | **远端要有我们自己的常驻服务**（对标 Rex Server / T3 runtime），不只依赖 tmux。SSH 连上时自动识别：有我们的常驻服务就自动使用；没有就询问是否使用 tmux，并告知可以安装 Treemux Server。详见 §5 W1。 |
| D6 | 守护进程拉起方式：GUI 连接 socket 失败再 `posix_spawn + setsid` 拉起（launchd 无 socket activation，不用 `SMAppService`）；不用 `-static-stdlib`（Apple 平台不支持，也不必要：Swift 运行时由系统提供，helper 不链接 App 包内任何库）。 |

## 2. 当前实现总览（main @ 891892d）

### 2.1 架构

```
Treemux.app（GUI）
 ├─ ShellSession ── TreemuxGhosttyController ── libghostty surface ── PTY #1 ── treemux-helper attach <id> --state-dir <dir>
 │                                                                        │  Unix socket（0600，getpeereid 校验）
 └─ SessionDaemonController ── DaemonControlClient（HELLO / SPAWN / KILL / LIST / META / PING + EVENT / SESSIONS 广播）
                                                                                           ▼
                                              treemux-helper server（守护进程；~/.treemux-debug/server/ 或 ~/.treemux/server/）
                                                SessionRegistry（sessions.json）── DaemonSession × N（PTY #2 + 子进程 + 环形字节日志 + 检查点 + 离线事件）
                                                回放过滤器 / OSC 7501 探测应答与记录树 / OSC 7577 校验 / tcgetpgrp 前台进程事件
```

### 2.2 代码地图

| 位置 | 内容 |
|---|---|
| `Sources/treemux-helper/`（target `treemux-helper`，type tool，随包放进 `Treemux.app/Contents/Helpers/`，`project.yml` 的 `postBuildScripts: Embed treemux-helper`） | `main.swift`（`server` / `attach` / `list` / `kill` / `ping` / `spawn` / `send` / `events` / `wait` / `--version`）、`AttachClient.swift`（libghostty PTY #1 里的字节泵：raw tty、stdout 非阻塞 + 8 MiB 积压上限、SIGWINCH→RESIZE、stdin EOF / SIGHUP→DETACH 绝不杀会话、收到 `exited` 后以会话退出码退出）、`CLIClient.swift`、`Server/DaemonServer*.swift`（单实例 flock、accept 循环、对端 uid 校验、空闲退出、广播）、`Server/DaemonSession.swift`（forkpty + libghostty 同款 termios（cooked + IUTF8）、环形日志、分词、live/observer/checkpoint 三个 `ReplayFilter`、7501 探测先于 DA1 写回 PTY、7577 校验 + 信任规则、子进程 reap 与退出码、每客户端写缓冲上限、`tcgetpgrp`→`foregroundChanged`）、`Server/SessionRegistry.swift`（`sessions.json` 原子写、dead 保留 1 h）、`Server/ClientConnection.swift`、`Server/ProcessSpawner.swift`、`Server/DaemonLog.swift` |
| `Treemux/Services/SessionDaemon/{Protocol,Replay,ProgramStatus}`（**同时编入 App 与 helper 的共享代码**，只依赖 Foundation / CryptoKit） | `DaemonProtocol.swift`（帧 `[u32 BE len][u8 type][payload]`，上限 1 MiB）、`DaemonMessages.swift`（HELLO / HELLO_ACK / ERROR / SPAWN / SPAWNED / ATTACH / ATTACHING / OUTPUT / REPLAY_END / INPUT / RESIZE / META / EVENT / DETACH / LIST / SESSIONS / KILL / PING / PONG；`DaemonEventMessage` 带 `sessionID`、`pending`、`programStatus`；`SessionSummary` 带 `resume: DaemonResumeRecord?`）、`DaemonPaths.swift`、`ControlSequenceTokenizer.swift`、`ReplayFilter.swift`（`ReplayDecision`: replay / drop / probe / offlineEvent / programStatus / programResume；检查点 alternateScreen / clearScreen / promptStart）、`RingByteBuffer.swift`、`ProgramStatus.swift`（`AgentState` / `AgentBlockedKind` / `ProgramStatusReport` 定义在这里，App 侧 `AgentStatus.swift` 不再重复定义）、`ProgramResume.swift`、`ProgramStatusBridge.swift`、`AttachDiagnostics.swift`（W3：`AttachExitReason` / `AttachLog`，attach.log 格式与解析） |
| `Treemux/Services/SessionDaemon/`（仅 App） | `DaemonControlClient.swift`（单连接、请求按序匹配、`expecting` 过滤广播帧、10 s 超时）、`DaemonLauncher.swift`（定位 helper、`posix_spawn` 拉起 server、`isRunningUnderTests`）、`SessionDaemonController.swift`（`ensureConnected`（含 2 s 内 LIST 新鲜度）、`spawn` / `spawnResume` / `kill` / `killAllAttachedSync` / `attachPane` / `detachPane` / `backgroundSessions` / `attachLaunchConfiguration`（**必须传 `--state-dir`**）/ `applySettings` / 事件路由） |
| `Treemux/Services/Activity/`（Phase 0） | `AgentStatus.swift`、`ProgramCatalog.swift`（进程名 / argv / 环境变量 → 工具；单色 SF Symbol 字形表）、`TitleNormalizer.swift`、`ScreenTextHeuristics.swift`、`SessionActivityEngine.swift`（事件含 `promptStarted`；显式信号立即、启发式两次一致 ≥600 ms；7501 之后不再映射 OSC 9;4；长命令只对未识别 agent 的面板） |
| `Treemux/Services/Process/ForegroundProcessInspector.swift` | `tcgetpgrp` pid → `proc_pidpath` + `KERN_PROCARGS2` argv / 白名单环境变量 |
| `Treemux/Services/Notifications/` | `UserNotificationService.swift`、`AgentActivityCoordinator.swift`（设置过滤、可见性抑制、限速、Dock 角标、点击路由、`entries()` 活动列表） |
| `Treemux/Services/SSH/RemoteTmuxPolicy.swift` | 现有 L2：`RemotePersistenceMode`（ask / always / never）、`RemoteTmuxHostRecord`（`remote-tmux.json`）、`RemoteTmuxProbe`（BatchMode ssh `command -v tmux`）、`RemoteTmuxPrompt`、`remoteCommand`（`tmux -L treemux -f /dev/null new -A -s treemux-<pane8> [-c dir] \; set -g status off \; set -g allow-passthrough on \; set -g set-titles on`）。**W1 会把它泛化成"服务端优先、tmux 兜底"的策略。** |
| UI | `Treemux/UI/Workspace/AgentStatusBadge.swift`（面板头徽标）、`WorkspaceTabBarView`（工具图标 + 状态点）、`SidebarItemIconView`（`.attention`）、`Treemux/UI/Components/AgentActivityPopover.swift`（工具栏铃铛 → 活动视图）、`TerminalPaneView.reattachBar`（W3："正在重新连接会话…"）。D2 已删除横幅与侧边栏"后台会话"分组 |
| 设置 | `AppSettings.notifications: NotificationSettings`（按状态通知、长命令阈值、仅不可见、声音、角标、限速）；`AppSettings.sessions: SessionSettings`（`keepSessionsAlive`、`keepRunningOnQuit`、`showQuitHint`、`daemonIdleMinutes`、`replayLogMiB`、`remotePersistence`）；`AppSettings.startup.restoreLastSession`（"空白窗口"，W2 起真正接线）；Settings UI：`SettingsSheet.swift` 的 `SessionSettingsView` / `NotificationSettingsView` |
| 持久化 | `PaneSnapshot.sessionID`（旧文件缺省 nil）；`TerminalLaunchConfiguration.daemonSessionID`；`WorkspaceModel.persistRequest`（pane 的守护进程 id 变化 → 去抖写盘） |
| 退出流程 | `AppDelegate.applicationShouldTerminate` → `backgroundSessionsQuitDecision`：首次弹说明（"退出" / "退出并终止全部" / "取消"），`showQuitHint` 置 false；`killAllAttachedSync()` 同步写 KILL 帧 |

### 2.3 与 Rex / T3 已对齐的能力

| 能力 | Rex / T3 的做法 | treemux 现状 |
|---|---|---|
| PTY 归属离开 GUI | Rex server / T3 server 持有 PTY | ✅ `treemux-helper server` 持有 PTY；GUI 退出 / 崩溃 / 升级不影响（真机验证：SIGKILL GUI 后 shell 仍在，重启后重新附着同一会话） |
| 附着 = 字节回放 + 剥离查询序列 | T3 `sanitizeTerminalHistoryChunk`、Rex 原始字节回放 | ✅ `ReplayFilter`：DA/DSR/XTVERSION/尺寸查询/DECRQM/`CSI ? u`/XTGETTCAP/OSC 10·11·12·4 `?`/kitty 查询剔除；OSC 52/50 副作用剔除；从最近检查点回放，无检查点先清屏 |
| 健壮的附着语义 | 连接 EOF = detach，永不 kill | ✅ attach 客户端 stdin EOF / SIGHUP → DETACH；只有 KILL 帧终止 |
| OSC 7501 Program Status（Claude Code / Codex / pi / Qwen / Goose / Kiro 原生） | Rex 提出的公开协议，终端需应答 `OSC 7501;?` | ✅ 守护进程在转发前把应答写回 PTY（真机验证程序收到 `?:states=idle,working,done,blocked,error:kinds=permission,question,auth`）；记录树与生命周期；GUI 状态徽标 / 通知 / 角标由状态记录驱动 |
| OSC 7577 Program Resume | Rex；pi ≥ 1.6.1 原生上报 | ✅ 解析 + MAC + 时间窗 + 信任规则 → `DaemonResumeRecord` 持久化；会话丢失时按 `pi --session <uuid>` 重启（D1：Claude Code / Codex 不做 hook，故不自动恢复） |
| 零安装信号层 | 标题 / OSC 777·9·133 / BEL / 进度 / 进程树 / 屏幕文本 | ✅ Phase 0 引擎（显式信号立即、启发式去抖）；`tcgetpgrp` 由守护进程广播（`foregroundChanged`） |
| 通知 / 角标 / 活动视图 | 按状态配置、点击跳转 | ✅ |
| 环境清理 | T3 剔除 `TMUX*`/`STY`/`ZELLIJ*` | ✅ `ProcessSpawner` |
| 远程 L1（本地守护进程跑 ssh） | — | ✅ 自动获得（ssh 进程由守护进程持有） |
| 远程 L2（远端 tmux） | cmux `local-tmux` 模式 | ✅ 可选（ask / always / never），独立 socket `-L treemux`、`-f /dev/null` |
| **远程 L3（自有常驻服务）** | **Rex Server（`rex server install ssh://host`，`ssh -L` unix socket 转发，Linux 需 `loginctl enable-linger`）/ T3 runtime（自包含 tarball 到 `~/.t3/runtime/versions/<ver>/`，`nohup t3 serve` 只绑 loopback，`ssh -L`，`managed` 标记区分自己拉起的）** | ❌ **未做，见 §5 W1（用户 D5 要求）** |
| CLI 给 agent 用 | `rex ls/new/run/send/capture/wait/events/api` | ✅ 部分：`list / spawn / send / events / wait / kill / ping`（无 `capture`，需 headless VT） |

### 2.4 构建与验证

```bash
xcodegen generate   # 新增/删除文件后
xcodebuild -project Treemux.xcodeproj -scheme Treemux -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -skipPackagePluginValidation build
xcodebuild -project Treemux.xcodeproj -scheme Treemux -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -skipPackagePluginValidation test
# SwiftLint 插件的 "(2 failures)" 是历史遗留、非致命；看 "BUILD SUCCEEDED" / "TEST SUCCEEDED"
```

- 全量单元测试 1175 个全部通过（W2 新增 `SessionCloseSimplificationTests`、删除 `PaneClosePolicyTests`；W3 新增 `AttachDiagnosticsTests`、`ShellSessionReattachTests`；此前新增：`SessionActivityEngineTests`、`TitleNormalizerTests`、`ProgramCatalogTests`、`ScreenTextHeuristicsTests`、`DaemonFrameCodecTests`、`DaemonMessageCodingTests`、`ControlSequenceTokenizerTests`、`ReplayFilterTests`、`RingByteBufferTests`、`ProgramStatusParserTests`、`ProgramResumeTests`、`SessionPersistenceCodingTests`、`RemoteTmuxPolicyTests`）。
- **测试隔离**：单元测试的宿主是真实 App（helper 已嵌入），`DaemonLauncher.isRunningUnderTests` 让测试永远不会连接或拉起用户的守护进程，`ShellSession` 走直接 spawn 路径。
- 真机集成：`python3 scripts/tests/treemux_helper_integration.py <DerivedData>/Build/Products/Debug/treemux-helper`（私有 state dir；覆盖 spawn / attach / 7501 应答 / resize / detach 存活 / 回放 / 退出码 / kill / 空闲退出）。
- 守护进程日志：`~/.treemux-debug/server/server.log`（attach/detach 细节只有 `--debug` 级别，GUI 拉起时不带 `--debug`）。`treemux-helper list --debug | ping --debug | events --session <id>` 可直接查看。
- 守护进程空闲退出：无存活会话且无客户端 10 分钟（设置可调）。

## 3. 已知问题（P0）

### 3.1 attach 客户端悄悄退出 → 孤儿会话（根因未定位；已加诊断 + 自愈）

现象（2026-11-30 用户机器）：同一轮 GUI 运行中，用户创建后切走的标签页对应的 5 个会话，进程存活但 `attachedClients = 0`，没有 `treemux-helper attach` 进程；守护进程日志里没有 "terminating"，即未被 KILL。`ShellSession.applyProcessExit` 应已收到退出码（面板会显示"已退出"），但当时没记录。

已排除：libghostty 在 surface 无窗口创建、从窗口摘除、释放容器、重新挂载、窗口关闭、大输出（每行 200 B 全速）等场景下都不会关闭 PTY #1，attach 客户端也不掉（探针已验证，探针代码未提交）。空闲标签页不可能触发 8 MiB 积压上限，所以剩余可能只有：PTY #1 master 被关闭（`destroySurface` 或 Ghostty 核心 `close()`）、信号、或 socket 关闭。

静态分析补充（2026-11-30，W3）：
- GUI 侧 `onProcessExit` 只由 `close_surface_cb(process_alive: false)` 触发，而且 **exitCode 永远是 nil**（`wait-after-command = false` 时 libghostty 不发 `SHOW_CHILD_EXITED`）。W3 已处理 `GHOSTTY_ACTION_SHOW_CHILD_EXITED`（有则记录），但退出码的主要来源改为 `attach.log`。
- `SessionDaemonController.kill()` 此前在控制连接断开时**静默跳过**，`closePane → terminate()` 会在没有 "terminating" 日志的情况下留下孤儿 —— 与现象完全一致的一种可能路径。W3 已改为先 `ensureConnected()` 再发 KILL，失败写 os_log。
- `pkill -f "treemux-helper server"` 之后若 GUI 还在，`rm -rf ~/.treemux-debug` + 重启会拉起第二个 daemon 代际（lock 文件被删），旧代际的会话再也连不上 —— 排查时注意。
- 复现：**`HOME=/tmp/x` 无效**（`FileManager.homeDirectoryForCurrentUser` 不读 `$HOME`，2026-11-30 实测直接碰到了用户真实状态目录并自动恢复了快照里的 ssh 会话）。请改用 `TREEMUX_STATE_DIR=/tmp/x/state <app>/Contents/MacOS/Treemux`（W3 新增，仅开发用）。osascript / System Events 驱动 GUI 需要辅助功能权限，本机未授权，未能脚本化复现。

**下次复发时这样查**（W3 新增）：
1. `~/.treemux-debug/server/attach.log`：每个 attach 客户端三行 `start / attached / exit`，`exit` 行带 `code=` 与 `reason=`（`stdin-eof` = PTY #1 被 libghostty 关闭；`signal:N`；`socket-closed`；`backlog-overflow`；`write-error:errno`；`failed:…`），以及 `sinceAttach=` / `replay=`。
2. `server.log` 现在 INFO 级记录 `client attach fd N pid P session S attached (…)` / `detached (…, alive=…)` / `disconnected`，括号里是 daemon 侧看到的断开原因（`eof` / `detach-frame` / `write-buffer-overflow` / `recv-error errno` / `handshake-timeout`）。
3. GUI 侧 `log stream --predicate 'subsystem == "com.batchzero.treemux" AND category == "sessions"'`：`pane X: attach client of session S went away (code, reason); attempt N`。
4. 对照 GUI 侧 `reason` 与 daemon 侧括号：`stdin-eof` + `detach-frame` = attach 客户端自己发现 PTY 关闭后主动 DETACH（问题在 GUI 侧 surface 生命周期）；`socket-closed` + `eof` = socket 先断（问题在守护进程侧或连接）；`signal:15` = 有人发了 SIGTERM。

自愈（W3 已实现，见 §5）：无论根因如何，attach 客户端掉线后都会按 1 s / 2 s / 5 s / 30 s / 30 s 退避重新附着，面板显示"正在重新连接会话…"，不再产生孤儿。

### 3.2 横幅误报路径

`SessionDaemonController.handleControlDisconnect()` 此前会清空 `attachedSessionIDs`，控制连接一断所有会话都被算作"后台"，横幅随之误报。**W3 已修**：控制连接断开不再动 `attachedSessionIDs`，改由 `attachPane` / `detachPane` 与 LIST 的 `attachedClients` 对账（D2 删横幅后此集合仍被自愈依赖）。

## 4. 当前用户可见行为（W2 / W3 之后）

- 面板里的进程由守护进程持有；关闭 Treemux 后继续运行；下次启动按布局重新附着（快照里的 `sessionID`）。
- 关闭面板 / 标签 = 终止其中的进程（D3）；不再有"保留在后台"。
- 不再有侧边栏"后台会话"分组和主窗口横幅（D2）。
- attach 客户端意外掉线而守护进程会话仍存活：面板顶部"正在重新连接会话…"，按 1/2/5/30/30 s 退避自动重连（W3）。
- Cmd-Q：`keepRunningOnQuit` 开且"恢复上次会话"开时，首次弹"N 个会话将继续运行"（用户已看到并选择过"退出"，其 `settings.json` 里 `showQuitHint = false`）；"空白窗口"模式或 `keepRunningOnQuit` 关 → 直接终止全部（D4）。
- 启动时：守护进程里存活、带 GUI 绑定、创建于本次启动之前、且没有被任何快照引用也没被任何面板附着的会话 → 直接 KILL（W2 泄漏清理；CLI 创建的无 binding 会话不动）。
- SSH 面板：按 `remotePersistence` 探测远端 tmux 并询问一次（W1 会改为"服务端优先，tmux 兜底"）。
- 工具栏铃铛 → 活动视图；面板头工具图标 + 状态环；标签页工具图标 + 状态点；系统通知 + Dock 角标。

## 5. 未完成任务（按优先级）

### W1（最高）远端常驻服务 "Treemux Server"（对标 Rex Server / T3 runtime）

用户原话（D5）："我希望服务端是有我们的服务，类似 Rex 的 Server（https://www.superlogical.com/rex/docs/linux/installation）或者 T3 Code 的服务端一样，可以常驻的能力，而不是只依赖 tmux。我们使用 ssh 连上的时候要识别，如果有我们的常驻服务的话就自动使用。没有的话询问是否使用 tmux，并告知我们有服务端的应用。"

**设计草案（供细化；加 ★ 的是已定要点）**

1. ★ **同一份守护进程代码跑在远端 Linux**。`treemux-helper server` 已是完整服务端（PTY、回放、7501/7577、LIST/KILL/CLI）。首选 Swift Static Linux SDK（`swift sdk install` → `swift build --swift-sdk aarch64-swift-linux` / `x86_64-swift-linux`）编译现有源码；若产物过大或移植成本过高，再评估 Zig/Rust 重写服务端（报告建议 3–5 MB）。可移植性工作点：
   - `proc_name` / `proc_pidpath`（macOS 专有）→ `/proc/<pid>/comm`、`/proc/<pid>/exe`（守护进程只用 `proc_name` 取前台进程名）。
   - `getpeereid` → `SO_PEERCRED`（Linux）；`flock`、`forkpty`、`tcgetpgrp`、`TIOCSWINSZ`、`poll` 均可用。
   - `DaemonPaths`：socket 放 `${XDG_RUNTIME_DIR:-~/.treemux/run}/treemux.sock`（0700）；程序安装到 `~/.treemux/server/<version>/treemux-helper`（Rex 的按版本目录做法），`current` 符号链接指向最新。
   - `Foundation` 的 `Date`/`JSONEncoder` 行为一致即可，协议已经是版本化的（`HELLO.protocolVersion`）。
2. ★ **常驻方式**：优先 `systemd --user` unit（`Restart=always`、`KillMode=mixed`，参考报告 3.1 T3 的配置）+ `loginctl enable-linger`（否则随登出消失）；无 systemd 时 `nohup setsid`；macOS 远端可用 `launchd` LaunchAgent（可选）。
3. ★ **SSH 连接时识别**：在 SSH 面板启动前（以及 SSH 工作区首次连接时）做一次 BatchMode 探测（`-o BatchMode=yes -o ConnectTimeout=6`）：远端 socket 是否存在 / `~/.treemux/server/current/treemux-helper --version`；与 tmux 探测（`command -v tmux`）一起缓存到 `~/.treemux/remote-hosts.json`（**取代现有 `remote-tmux.json`**，字段建议：`server: {present, version, checkedAt}`、`tmux: {present}`、`prompted`、`choice: server|tmux|none`）。
4. ★ **决策矩阵**（新 `RemotePersistencePolicy.verdict`，替换 `RemoteTmuxPolicy.verdict`）：

   | 远端有 Server | 远端有 tmux | 用户此前选择 | 行为 |
   |---|---|---|---|
   | 是 | — | 任意 | **自动走 Treemux Server**（不询问） |
   | 否 | 是 | 未询问 | **询问**：「此服务器没有 Treemux Server。是否使用 tmux 保持远程会话？安装 Treemux Server 可获得断网重连、原地回放与 AI 状态等完整能力。」按钮：使用 tmux / 安装 Treemux Server… / 不保持 |
   | 否 | 是 | 已选 tmux | tmux（现有 L2 实现） |
   | 否 | 否 | — | 提示：可安装 Treemux Server；否则普通 ssh（不保持） |
   | 否 | — | 已选"不保持" | 普通 ssh |

   设置 › 会话 的 `remotePersistence`（ask / always / never）语义改为对 Server 自动使用、对 tmux 询问。
5. ★ **Relay 协议（本地守护进程 ↔ 远端 Server）**：本地 `SPAWN` 新增 `backend.transport = "ssh-relay"` 与 `relayCommand`（如 `ssh -tt <host> ~/.treemux/server/current/treemux-helper attach --relay --session <id>`）。`DaemonSession` 在 relay 模式下用 **pipes（不是 pty）** 拉起 ssh 子进程，其 stdio 跑同一套帧协议（`HELLO{client:"relay"}` → 远端 `ATTACH` → 远端回放 `OUTPUT` → 本地转发给 GUI 的 attach 客户端；`INPUT` / `RESIZE` 透传）。远端会话由本地先通过 `ssh <host> treemux-helper spawn --json …`（或 relay 内的 `SPAWN`）创建。断线（ssh 退出）：本地会话进入 `relayDisconnected`（`EVENT`），指数退避自动重连并重新 `ATTACH`（远端回放补齐），面板显示"重连中"。相比 `ssh -L` unix socket 转发（Rex 做法），stdio relay 不需要端口/转发配置、可直接复用现有 `SSHMultiplexing` 的 ControlMaster；两种都可行，由实现者权衡并在设计记录中说明。
6. ★ **安装 / 升级 / 卸载**：`treemux-helper server install|upgrade|uninstall <ssh target>`（App 内 CLI）：下载对应架构的二进制（GitHub Release，或 `scp` 本机缓存）→ 放到 `~/.treemux/server/<ver>/` → 写 systemd unit / nohup → 启动 → 探测验证 → 输出版本。Settings › 会话 增加"远程服务器"列表（主机、在线状态、版本、安装 / 升级 / 卸载）；首次连接无 Server 的主机时，除询问框外，在面板顶部给可关闭的一次性提示（**不是常驻横幅**）。
7. **里程碑 / 验收**
   - M1 Linux 构建通过，`scripts/tests/treemux_helper_integration.py` 在 Linux 上通过（可用 Docker/CI）。
   - M2 本地守护进程 relay 模式；`attach`/`detach`/回放/`events`/`wait` 全部经 relay 可用。
   - M3 探测 + 决策矩阵 + 询问框 + `remote-hosts.json`。
   - M4 安装 / 升级 / 卸载 CLI + Settings UI + zh-Hans。
   - M5 断线自动重连 + 状态 UI + 版本协商（远端协议落后时提示升级）。
   - 验收：远端有 Server 时零配置自动使用；断网 / 换网 / 本机重启后远端进程仍在，重开 Treemux 自动重连并回放；远端只有 tmux 时按矩阵询问；`install` 一键完成且无需手改远端文件。

### W2 简化"后台会话"（D2 / D3 / D4）— ✅ 已完成

- ✅ 删除 `BackgroundSessionsBanner`、侧边栏 `.backgroundSessions` / `.backgroundSession`（含 `SidebarCoordinator` 的 fingerprint / filterNode / 行高 / 选择 / 右键菜单 / 拖放 `fixedLeadingRootCount`、`SidebarNodeRow` 两个 Row）、`SessionDaemonController.backgroundSessions` / `attachBackgroundSession` / banner 状态、`WorkspaceModel.attachBackgroundSession`、`SessionBackendConfiguration.daemonCommand`（持久化枚举里也移除；用户磁盘上无该类型数据）。
- ✅ 删除 `PaneClosePolicy` / `PaneClosePrompt` / `PaneCloseBehavior` / `SessionSettings.closePaneBehavior`（旧 settings.json 里的该 key 解码时忽略）/ `WorkspaceSessionController.closePane(detaching:)` / `terminateAll(detaching:)` / `closePaneBehaviorProvider` / `ShellSession.detachKeepingDaemonSession()` / `needsCloseConfirmation`；`WorkspaceModel.closeTab(detaching:)` 改为 `closeTab(_:)`；面板 / 标签一律 `terminate()`。`ghostty_surface_needs_confirm_quit` 相关既有行为（`needsQuitConfirmation` / `isRunning`）不变。`WorkspaceStore.applyCloseBehaviorToWorkspaces()` 改名 `wireWorkspacePersistence()`。
- ✅ 退出：`restoreLastSession == false`（"空白窗口"）或 `keepRunningOnQuit == false` 时 `applicationShouldTerminate` 直接 `killAllAttachedSync()` 不弹说明；否则保留首次说明（文案不再提侧边栏分组）。`restoreLastSession` 此前从未接线，W2 起 `WorkspaceStore.loadWorkspaceState` 以 `WorkspaceModel(from:restoreTabs:)` 实现：保留工作区，每个 worktree 用新的默认标签。
- ✅ 启动清理：`WorkspaceStore.init` 到 `terminateLeakedDaemonSessions()` 到 `SessionDaemonController.terminateLeakedSessions(referenced:)`：`ensureConnected(launchIfNeeded: false)`（不拉起守护进程）到 LIST 到 `leakedSessions(in:referenced:attached:launchedAt:)` = alive 且 binding != nil 且 createdAt 早于 GUI 启动 且未被 `WorkspaceStore.referencedDaemonSessionIDs`（所有工作区所有 worktree 的快照 `sessionID`）引用 且未被本 GUI 面板附着，命中则 KILL。无 binding 的 CLI 会话不动。
- ✅ 删除 `PaneClosePolicyTests`、`SessionPersistenceCodingTests` 中 daemonCommand 用例、17 个 zh-Hans 条目；README / Phase 1 记录加了更新说明。新增 `SessionCloseSimplificationTests`（4）。
- 注意：`SessionDaemonController.attachedSessionIDs` 仍被 W3 自愈与 `attachedAliveCount`（退出提示计数）使用，保留。

### W3 attach 客户端自愈 + 退出日志 + 根因（P0）— ✅ 已完成（根因待现场日志）

- ✅ `AttachClient` 退出原因日志 `<state>/server/attach.log`（`start / attached / exit` 三类行；共享类型 `AttachExitReason` / `AttachLog` 在 `Protocol/AttachDiagnostics.swift`，GUI 用 `AttachLog.lastExit(of:in:)` 读最后一条）。stdin EOF 现在按契约退出 0（此前是 1）。
- ✅ `DaemonSession` attach/detach INFO 日志（带 fd、对端 pid、回放字节数、当前 attached 数、alive）；`ClientConnection` 记录断开原因（`eof` / `detach-frame` / `write-buffer-overflow` / `recv-error` / `handshake-timeout` / `close`），attach 客户端断开时 INFO。
- ✅ GUI 自愈：`ShellSession.applyProcessExit` → `daemonSessionID != nil` 时进入 `beginReattach`：先 `SessionDaemonController.sessionLiveness()`（alive / exited / unknown），alive（或 unknown 但快照仍 alive）→ 按 `SessionDaemonController.reattachDelays`（默认 1/2/5/30/30 s）退避 `restartManagedSession()` 重新附着，面板顶部 `reattachBar`"正在重新连接会话…"；exited → 走原来的 `finishProcessExit`；全部失败 → 失败条（"与此会话的连接已丢失。"，Retry = 重新附着，Start Shell = 重开）。attach 客户端存活 ≥ 10 s（`reattachStableInterval`）后重置退避。`terminate()` / `restart()` / `performReconnect()` 会取消挂起的重连。
- ✅ 第二条自愈入口（防止 libghostty 根本不报 `close_surface`）：`SessionDaemonController.applySessions` 对账 —— 面板登记 attached 超过 `attachReconcileGrace`（10 s）而 LIST 显示 `alive && attachedClients == 0` → `pane.daemonAttachLost()` → 同一条重连路径。
- ✅ `handleControlDisconnect()` 不再清空 `attachedSessionIDs`。
- ✅ `kill()` 先 `ensureConnected()` 再发 KILL，失败写 os_log（`com.batchzero.treemux` / `sessions`）。
- ✅ 处理 `GHOSTTY_ACTION_SHOW_CHILD_EXITED`（有则把退出码交给 `onProcessExit`）。
- ✅ 开发用 `TREEMUX_STATE_DIR` 环境变量覆盖状态目录（隔离复现；`HOME=` 覆盖无效，见 §3.1）。
- ✅ 测试：`AttachDiagnosticsTests`（8）、`ShellSessionReattachTests`（10：存活→重建 surface、死亡→已退出、放弃→Retry 重连、关闭取消重连、故意 detach 不重连、重复退出忽略、LIST 对账三种、控制连接断开保持 attached）。测试缝：`SessionDaemonController.sessionLivenessProvider` / `helperPathProvider`、`ShellSession.adoptDaemonSession`。
- ⏳ 根因：未能脚本化复现（无辅助功能权限）。下次复发按 §3.1 的四步查日志。

### W4 其它（可选 / 低优先级）

- 图标目录资源化（JSON + Asset Catalog，报告 2.2）：当前为代码内 SF Symbol 字形表。
- L2 场景用 `tmux display -p '#{pane_current_command} #{pane_title}'` 批量取窗格前台程序（W1 落地后价值降低）。
- 可选 spike：把 helper 打成 LSUIElement `.app`，GUI 未运行时由 helper 直接发系统通知并在点击时唤起 Treemux 附着（报告 2.5）；守护进程升级时用 stdio 继承 PTY master fd 交接（Paradev 做法）。
- headless libghostty-vt（报告 3.3；需单独构建上游 `libghostty-vt`）：后台屏幕文本启发式、CLI `capture`、带重排快照。另立项。
- `AgentStatusRecord` / `DaemonResumeRecord` 之外的会话元数据持久化到 `sessions.json`，让活动视图跨重启。

### 明确不做（用户 D1）

- opt-in hook（Claude Code / Codex 的 7577 恢复命令上报）、非 7501 工具（opencode / Gemini / Amp …）的状态 hook、任何写入用户 AI 工具配置的行为。
- libghostty fork（custom I/O / `GHOSTTY_ACTION_PROGRAM_STATUS`）、Agent 原生 API 深度集成：报告 Phase 4+，另行立项。

## 6. 提交记录（main）

```
(本分支) merge: W2 — simplify session close (D2/D3/D4)
4e761fc merge: W3 — attach-client exit diagnostics and self-healing
3c074c6 merge: session persistence handoff document
891892d merge: Phase 2/3 — program resume, remote tmux, activity view, helper CLI
938d4b4 feat(sessions): program resume (OSC 7577), daemon-side foreground events, activity view, remote tmux persistence, helper CLI
98a2262 merge: Phase 1 — local session daemon + OSC 7501
2ba4552 feat(sessions): local session daemon (treemux-helper) + OSC 7501 consumer (Phase 1)
6d65e45 merge: Phase 0 — AI agent awareness, notifications and Dock badge
3c26964 feat(activity): zero-install AI agent awareness, notifications and Dock badge (Phase 0)
93146bb merge: session persistence & agent awareness research report
```

建议的工作流顺序：W3（已完成，4e761fc）→ W2（已完成）→ W1（远端 Server，按里程碑拆成多个分支）→ W4。每个工作流独立分支 + worktree，合并前跑全量测试与真机集成脚本。
