# D8 — Undo Close 学 Rex：关闭后一分钟内可原位恢复

- 日期：2026-12-01
- 分支 / worktree：`feat/reopen-closed-pane` → `.worktrees/feat+reopen-closed-pane`
- 前置：D7（退出即 detach，`docs/plans/2026-12-01-quit-like-rex.md`）
- 决策记录：handoff 文档 §1 D8；修订 D3（"关闭 = 终止"）。

## 1. Rex 的做法（证据见 D7 文档第 1 节 #4 与本节补充）

| # | Rex | 证据 |
|---|---|---|
| 入口 | 快捷键 **⇧⌘T**（`session.undo_close`，"Reopens the pane you closed most recently. Repeat to reopen the one before."）；Command Palette（⇧⌘P）可搜；App 内 "Change Shortcut…" 或 `rex.bind` 改键；`rex do session.undo_close -C <client>` / `client.undo_close` | 官方文档 Mac Actions 页；`rex -C <id> actions` |
| 无按钮 / 无 toast | `WorkspaceModel+UndoClose.swift` 里唯一的用户可见字符串是 "End of undo history" | 二进制 strings |
| 机制 | 人手动关闭 → `block.close {undoable: true}` → server 把 block 留在所有窗口之外继续跑约 1 分钟，`block_closed` 推迟到真正释放才发；`client.undo_close` 原位恢复（同 block / split / window ID），焦点移过去；每客户端一条历史，可连按往前翻；无 redo；离开 session 立即释放 | `rex api describe block.close / client.undo_close` |

Rex 的 `TabCloseConfirmation` 是另一回事：内联卡片，触发条件是"有没看过的输出 / agent 还在干活 / 在等回复"（"Did you mean to close these tabs?"），不是"有进程在跑"。本功能不做它。

## 2. Treemux 的实现

**快捷键 ⌥⌘T**（`ShortcutAction.reopenClosedPane`，默认值，设置里可改）。⇧⌘T 在 Treemux 已是"新建文件浏览器标签"，⌘Z 留给文本编辑的 Undo；选 ⌥⌘T 是为了和 ⌘T / ⇧⌘T 同属 "T" 家族。

| 层 | 改动 |
|---|---|
| `ShellSession` | `release()`：与 `terminate()` 同样拆面板，但不向守护进程发 KILL，返回保留的会话 ID（`terminate()` 改为调用共用的 `finish(killProcess:)`） |
| `WorkspaceSessionController` | `holdClosingPane` 钩子：关闭前询问是否保留（只有守护进程持有的会话才会被问）；`closePane` 据此 `release()` 或 `terminate()`；`terminateAll(keepingAlive:)` 给关标签用；`reopenPane(_:restoring:)` 用快照里的 `sessionID` 走既有的重连路径（replay 回放，屏幕内容回来） |
| `WorkspaceModel` | `holdForReopen`：关闭前用 `currentTabRecord` 记下标签完整快照（layout + 各面板快照 + 标题 + 索引）交给 `ClosedPaneHistory`；`reopen(_:)`：标签还在且 `ctrl.layout == 记录.layout.removePane(关闭的面板)` → **精确还原**整棵 split tree（同 split ID、同比例）；否则在焦点面板右侧 split；标签已不在 → 按原索引重插，由视图按既有恢复路径重建 |
| `ClosedPaneHistory`（新） | 内存撤销栈：≤ 10 条，每条 60 s 过期后 KILL；`reopenLast` 跳过会话已全部退出的条目并终止其残留；`reopen` 被拒（worktree 已删）同样终止；`terminateHeld()` 供退出路径同步 KILL（对应 Rex "离开 session 即释放"） |
| `SessionDaemonController` | `killSync(_:)`（`killAllAttachedSync` 改为调用它） |
| 入口 | `WindowContext.perform(.reopenClosedPane)` → `ClosedPaneHistory.shared.reopenLast { store.reopenClosedTab($0) }`（跨 worktree / 窗口，经 store 选中所属工作区）；Pane 菜单 "Reopen Closed Pane"（`validateMenuItem` 无内容时置灰）；Command Palette 条目 |
| 退出 | `settleDaemonSessionsOnQuit` 先 `terminateHeld()`，与 `keepRunningOnQuit` 无关：被关闭的面板的进程不随"保留会话"退出而存活 |

**边界**

- 守护进程关闭（`keepSessionsAlive` off）：面板进程随 surface 结束，关闭仍是终态，不入栈。
- 保留期间进程自行退出：`reopenLast` 跳过该条（多面板标签中部分退出则整标签恢复，退出的面板按既有恢复逻辑重新 spawn）。
- 关闭面板 A → 再关整个标签 → ⌥⌘T 两次：先恢复标签（A 不在），再恢复 A（布局等于记录去掉 A → 精确还原）。
- 持久化：入栈的面板已从 `tabs` 记录中移除，不写盘、不随下次启动恢复；下次启动的泄漏清理会结束任何漏网的保留会话。
- 远端 SSH 面板（relay / tmux）与本地一视同仁：不发 KILL 即保留。

## 3. 测试

- `ClosedPaneHistoryTests`（9）：LIFO、跳过已退出、过期 KILL、恢复后过期不 KILL、上限、被拒 KILL、退出同步 KILL、空保留不入栈、`heldPanes`。
- `WorkspaceModelsTests`（+5）：标签原位重插、worktree 已删拒绝、布局未变精确还原、布局已变回退 split、面板已回来只聚焦。
- `PaneLayoutTests`（+1）：`removePane` 的结果即"关闭后的布局"，再 split 会产生新 split ID（只有记录的布局能精确还原）。

## 4. 未做

- Rex 的 `TabCloseConfirmation`（未读输出 / agent 在干活时内联确认）。
- 关闭时的 toast 提示（Rex 没有；菜单项 + 设置里的快捷键说明已足够）。
