# D5 — 退出流程学 Rex：退出即 detach，守护进程空闲即退

- 日期：2026-12-01
- 分支 / worktree：`feat/quit-like-rex` → `.worktrees/feat+quit-like-rex`
- 背景：`applicationShouldTerminate` 首次带活动会话退出时弹一次性说明（"N 个会话将在后台继续运行"），用户问为什么有这个提示、Rex / T3 Code 有没有类似提示。
- 决策记录：handoff 文档 §5 的 D5；取代 Phase 1 记录里的 Q1。

## 1. 调研：Rex（0.1.0-preview.25）的退出 / 关闭模型

来源：`rex --help`、`rex api list/describe`、`rex server stop --help`、`rex server status`、Rex.app 二进制里的字符串、`~/Library/Application Support/rex/servers/*.log`。

| # | Rex 的做法 | 证据 |
|---|---|---|
| 1 | 退出 = 客户端 detach，**不弹窗**；会话属于 Rex Server，自然存活 | `session.detach`："The connection stays open and the session keeps running."；Rex.app 中唯一一条 "Your sessions will keep running." 属于 `SoftwareUpdateCard.swift`（更新重启场景），不是退出确认 |
| 2 | 退出时客户端调 `server.stop {if_idle: true}`：没有会话且没有其它客户端 → server **立即退出**；否则拒绝（`conflict`）并继续运行 | `rex server stop --help`；`server status` 显示 `exit-empty: false`，但日志里 server 随每次 App 启动多次重启，说明退出时确实主动收掉；App 二进制里有 `idleServerStopAccepted`、"Rex Server is in use and declined to stop" |
| 3 | "全部终止" 是独立的显式动作（`rex server stop` 不带 if-idle："ends every program running in its sessions"），不混进退出流程 | `rex server stop --help` |
| 4 | 关 block **立即执行、约 1 分钟内可 Undo**，而不是事前确认：`block.close {undoable: true}` 把进程留在窗口外继续跑，`client.undo_close` 原位恢复（同 ID、同位置）；`session.destroy {undoable}` 同理 | `rex api describe block.close / client.undo_close / session.destroy`；App 里 `TabCloseConfirmation.swift`、`WorkspaceModel+UndoClose.swift`、"Reopens the pane you closed most recently." |
| 5 | Cmd+Q 不绑定杀进程动作 | Ghostty 按键说明里的 "quits Ghostty; never bind cmd+q in Rex" |

对照：T3 Code（Electron，`pingdotgg/t3code` @ d0e786c6）退出 = 全部停止（`DesktopLifecycle.handleBeforeQuit` 等 backend 停止），没有"会话继续运行"这回事；它的防误触是 Cmd+Q 长按 / 双击 overlay（`QuitHold.ts`）和关终端确认（`confirmTerminalClose`）。

## 2. Treemux 的改动

| # | 改动 | 对应 Rex-ism |
|---|---|---|
| A | 删除一次性退出弹窗（`backgroundSessionsQuitDecision`）。判定抽成纯函数 `QuitSessionsPolicy.decide(settings:daemonEnabled:restoreLastSession:terminateAllRequested:)` → `.daemonDisabled` / `.leaveRunning` / `.killAttached`；`SessionSettings.showQuitHint` 删除（旧 settings 里的键被忽略，不回写） | 1 |
| B | 协议新增 `STOP`（`0x43`）帧 + `StopMessage { ifIdle }`，HELLO_ACK feature `stop-if-idle`（旧守护进程没有该 feature 时 GUI 不发，退回空闲计时器）。守护进程：`isIdle(excluding:)` = 无存活会话 且 除调用方外无控制客户端（attach 客户端不算）；`awaitIdle` 给"刚被 KILL、正在退出"的会话最多 `killGraceSeconds + 1` s 的宽限，之后仍忙则回 `in_use`。回复 PONG 后等 writer 刷完（≤ 1 s）再 `shutdownAndExit`。CLI 新增 `treemux-helper stop [--if-idle]`（被拒 exit 1） | 2 |
| C | App 菜单 "Quit Treemux" 的 Option 备选项 **"Quit and Terminate All"**（⌥⌘Q，`NSMenuItem.isAlternate`），复用现有文案；一次性标志 `terminateAllOnQuit`，退出被取消时复位 | 3 |
| D | 设置页 "Keep sessions running when quitting" 的 footer 改为说明"退出后继续运行、下次回到面板；关闭则退出时终止全部；一次性全部结束用 ⌥⌘Q"。xcstrings 删 3 条废弃文案 + 不再引用的 "Quit"，新增 footer 的 zh-Hans | 1 / 3 |
| E | `UnsavedQuitPrompt` 弹窗修复双蓝色默认按钮（第一个按钮 `keyEquivalent = ""`，见 AGENTS.md） | — |

退出路径（`AppDelegate.applicationShouldTerminate`）：未保存文件确认（如有）→ `QuitSessionsPolicy.decide` → `.killAttached` 时 `killAllAttachedSync()` → 非 `.daemonDisabled` 时 `stopIfIdleSync()` → `.terminateNow`。主窗口关闭的级联路径（`handleMainWindowWillClose` → `NSApp.terminate`）同样走到这里；此时面板可能已 detach，所以"是否空闲"由守护进程判断而不是 GUI。

## 3. 测试

- `SessionCloseSimplificationTests`：`showQuitHint` 旧键被忽略且不回写；`QuitSessionsPolicy` 四种分支。
- `DaemonFrameCodecTests`：`stop == 0x43`；`DaemonMessageCodingTests`：`StopMessage` 往返、wire 上显式带 `ifIdle`。
- `scripts/tests/treemux_helper_integration.py` 第 16 步：有存活会话时 `stop --if-idle` 被拒（exit 1、会话仍活、server 不退）；KILL 后立刻再发 → 宽限期内会话退出 → exit 0、server 立即退出。
- `python3 scripts/check-i18n.py`。

## 4. 未做（需要单独拍板）

- **Rex 的 Undo Close**（第 1 节 #4）：与 D2 "关闭即终止、无后台会话 UI" 有张力——它不是事前确认，而是"立刻关 + 1 分钟内可撤销"，需要守护进程侧"挂在布局外继续跑"的状态、split tree 原位重插、toast/快捷键、持久化排除、泄漏清理配合。体量另开一个分支。
- Rex 的 `TabCloseConfirmation`（内联卡片）同理，待定。
- 远端守护进程（SSH 主机上的 treemux-helper）仍靠自己的空闲计时器；GUI 退出时没有向远端发 `STOP {ifIdle}`。
