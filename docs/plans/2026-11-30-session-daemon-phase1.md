# Phase 1 — 本地会话守护进程 MVP + OSC 7501（设计与实现记录）

> **2026-12-01 更新（D7，学 Rex）**：Q1 的"首次退出弹一次性说明"已移除——退出即 detach，不弹窗；退出时向守护进程发 `STOP {ifIdle}`，没有存活会话就立即退出。"退出并终止全部"改为 App 菜单里 Quit 的 Option 备选项（⌥⌘Q）。见 `docs/plans/2026-12-01-quit-like-rex.md`。

> **2026-11-30 更新（W2，决策 D2 / D3）**：本文中"后台会话"侧边栏分组、启动横幅、关闭面板的"保留在后台 / 询问"策略与 `closePaneBehavior` 设置、`SessionBackendConfiguration.daemonCommand` 均已移除；关闭面板 / 标签一律终止进程。attach 客户端意外掉线改为自动重连（W3）。以 `docs/plans/2026-11-30-session-persistence-handoff.md` 为准。

- 日期：2026-11-30
- 分支 / worktree：`feat/session-daemon-phase1` → `.worktrees/feat+session-daemon-phase1`
- 依据：`docs/research/2026-11-30-session-persistence-and-agent-awareness/README.md` 第 6.2–6.8、6.10–6.13 节与 Phase 1 路线表
- 前置：Phase 0（`SessionActivityEngine`、面板/标签/侧边栏状态 UI、通知）

## 决策（第 8.3 节的拍板项，取报告建议）

| 问题 | 决定 |
|---|---|
| Q1 退出时是否保留后台会话 | 默认保留；首次带活动会话退出时弹一次性说明（"退出" / "退出并终止全部" / "取消"），之后按设置 `keepRunningOnQuit` 执行 |
| Q2 关闭面板的默认行为 | 有前台程序时"询问（终止 / 保留在后台 / 取消）"，否则直接终止；设置里可固定为"保留"或"终止" |
| 守护进程的拉起方式 | launchd 用户代理不支持 socket activation，所以"按需拉起"由 GUI 完成：先连接 socket，连不上再 `posix_spawn`（`setsid`）守护进程，失败再回退到 libghostty 直接 spawn。不使用 `SMAppService`（它只提供 KeepAlive，反而会让崩溃后的守护进程在无会话时空转） |
| 静态链接 Swift 运行行库 | `-static-stdlib` 在 Apple 平台不受支持；macOS 15 的 Swift 运行时由系统提供（`/usr/lib/swift`），守护进程不依赖 App 包内的任何库，Sparkle 替换 App 包不影响运行中的守护进程 |

## 架构

```
Treemux.app ── ShellSession ── libghostty surface ── PTY #1 ── treemux-helper attach <id> ──┐
   │                                                                                   │ Unix socket (0600, getpeereid)
   └── SessionDaemonController ── DaemonControlClient (HELLO/SPAWN/KILL/LIST/META + EVENT) ─┤
                                                                                         ▼
                                              treemux-helper server（守护进程，空闲 10 分钟退出）
                                                SessionRegistry（sessions.json）── DaemonSession × N
                                                  PTY #2 + 子进程 + 环形字节日志 + 检查点 + 离线事件
                                                  回放过滤器 / OSC 7501 探测应答与解析 / OSC 133 生命周期
```

### 共享代码（同时编入 App 与 `treemux-helper`）：`Treemux/Services/SessionDaemon/{Protocol,Replay,ProgramStatus}`
- `DaemonProtocol` / `DaemonFrameCodec`：`[u32 len][u8 type][payload]`，控制帧 JSON，上限 1 MiB。
- `DaemonMessages`：HELLO / HELLO_ACK / SPAWN / SPAWNED / ATTACH / ATTACHING / OUTPUT / REPLAY_END / INPUT / RESIZE / META / EVENT / DETACH / LIST / SESSIONS / KILL / PING / PONG / ERROR。
- `ControlSequenceTokenizer` + `ReplayFilter`：流式分词；回放时剔除 DA / DSR / XTVERSION / `CSI … t` / DECRQM / `CSI ? u` / XTGETTCAP / OSC 10·11·12·4 `?` / kitty graphics 查询，剔除 OSC 52 / OSC 50 副作用序列，把 OSC 9 / 777 / BEL 转为离线事件，记录 `?1049 h/l`、`CSI 2J`、`CSI H`、`OSC 133;A` 检查点。
- `ProgramStatus`（OSC 7501 解析 + 记录树 + 生命周期）、`ProgramResume`（OSC 7577 解析 + MAC + 信任规则，Phase 2 使用）。
- `DaemonPaths`：`~/.treemux(-debug)/server/{treemux.sock,treemux.lock,sessions.json,server.log}`。

### 守护进程：`Sources/treemux-helper`
- `server`：单实例（`flock`）、accept 循环 + 对端 uid 校验、空闲退出、SIGPIPE 忽略；`attach <id>`：raw tty → socket 的字节泵，stdin EOF / SIGTERM → `DETACH`（绝不杀会话），收到 `exited` 事件后以会话退出码退出；`list` / `kill` / `ping` / `spawn` 给人与脚本用的最小 CLI。
- `DaemonSession`：`forkpty` + raw termios + 初始 winsize；读线程 → 环形日志 → 分词 → live 过滤器转发；`OSC 7501;?` 探测在转发前**先写回 PTY**（必须抢在 libghostty 的 DA1 应答之前）；观察用过滤器提取离线事件（OSC 9/777/BEL/133;A/133;D）；attach 时从最近检查点回放（无检查点则先 `ESC[H ESC[2J`），回放结束后再 `TIOCSWINSZ` 让 TUI 重绘；子进程退出 → `waitpid` → `exited` 事件 → 关闭 attach 客户端。
- `SessionRegistry`：会话表 + `sessions.json` 原子写（去抖 1 s）；启动时把旧记录标为 dead 供 GUI 判断"会话已不在"。

### App 侧
- `PaneSnapshot.sessionID`：保存时写入守护进程会话 id；恢复时 `SessionDaemonController.ensureConnected()`（含 LIST）后决定"附着 or 重新启动"。旧状态文件缺省为 nil，自然兼容。
- `SessionBackendConfiguration.daemonCommand(DaemonSpawnBackend)`：把后台会话附着进新标签时使用，可在守护进程不可用时直接重放原始命令。
- `ShellSession.start()`：守护进程启用时先尝试附着快照里的会话，否则 `SPAWN`，再以 `treemux-helper attach` 作为 surface 命令；失败回退直接 spawn。`restart` / `reconnect` = `KILL` + 重新 `SPAWN`（§6.9）。
- 关闭语义：`PaneClosePolicy`（询问 / 保留 / 终止）+ `PaneClosePrompt`；"保留在后台"只销毁 surface（`detachKeepingDaemonSession`），进程继续运行。
- 退出语义：`AppDelegate.applicationShouldTerminate` → 首次说明 → 保留 / 全部终止（同步写 KILL 帧）。
- 侧边栏新增"后台会话"分组（`.backgroundSessions` / `.backgroundSession`）：存活且未被任何面板附着的会话，点击 / "在新标签页中附着" → 回到绑定的工作区新开标签附着；右键 → 终止 / 拷贝 ID。
- 启动横幅：存在后台会话时在主窗口顶部提示，可关闭，可一键附着。
- 事件路由：守护进程的 `EVENT` 帧广播到 GUI 控制连接，`ShellSession.applyDaemonEvent` 把 `programStatus`（7501）与 `pending`（"你不在的时候"）的 notify / bell / commandFinished 喂给 Phase 0 的引擎；在线的 OSC 9/777/BEL 仍由 libghostty 处理，避免重复。
- 设置 › 会话：总开关、退出是否保留、关闭面板行为、空闲分钟、回放日志上限；守护进程错误时显示状态。

## 验证
- 单元测试：`DaemonFrameCodecTests`、`DaemonMessageCodingTests`、`ControlSequenceTokenizerTests`、`ReplayFilterTests`、`RingByteBufferTests`、`ProgramStatusParserTests`、`ProgramResumeTests`、`PaneClosePolicyTests`、`SessionPersistenceCodingTests`。
- 集成（真机）：`treemux-helper spawn` + `attach` 跑 zsh / vim / htop；分离再附着回放；7501 探测应答（Claude Code / pi 进入自报分支）；Cmd-Q 后 `ps` 可见进程仍在；重开后布局与屏幕一致；改窗口尺寸后 TUI 重绘；关闭面板选"保留在后台"后可从侧边栏重新附着 / 终止。
