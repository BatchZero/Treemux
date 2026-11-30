# Phase 2 / 3 — 程序恢复、守护进程侧前台进程、活动视图、远程 tmux、CLI（设计与实现记录）

- 日期：2026-11-30
- 分支 / worktree：`feat/program-resume-remote-phase2` → `.worktrees/feat+program-resume-remote-phase2`
- 依据：研究报告 §6.8（L1/L2）、§6.14（活动视图）、§6.16（设置）、附录 B.2（OSC 7577）、Phase 2/3 路线表

## 内容

| 项 | 实现 |
|---|---|
| 2.1 程序恢复（OSC 7577） | 守护进程给每个终端注入 `OSC7577_TOKEN`，校验 MAC / 时间窗 / pid 后用信任规则（白名单 + 子命令 + flag 丢弃/拒绝 + 目录限制）得到 `DaemonResumeRecord{argv, cwd, app}`，随 `sessions.json` 持久化并在 `LIST` 中返回。GUI 恢复时若快照里的会话已不在但记录了恢复命令，就用它代替原始 backend 重新 spawn（`pi --session <uuid>` 原生可用；Claude Code / Codex 需 opt-in hook，本轮未做）。 |
| 2.2 守护进程侧前台进程 | `DaemonSession` 在每次 ingest 后 `tcgetpgrp`，变化即广播 `foregroundChanged{pid,name}`；GUI 用 `ForegroundProcessInspector` 补全 argv / 环境标记后喂给引擎，守护进程会话不再轮询前台进程。图标目录沿用 `ProgramCatalog` 的单色 SF Symbol 字形。 |
| 活动视图 | 工具栏铃铛按钮（未读数高亮）→ `AgentActivityPopover`：跨工作区列出 blocked / error / done / working 的面板，点击跳转。 |
| 2.4 远程 L2（远端 tmux） | 设置 › 会话 › "使用 tmux 保持远程会话"：每台服务器询问一次 / 总是 / 从不。探测 `ssh -o BatchMode=yes <host> command -v tmux`（结果缓存在 `remote-tmux.json`）；启用后 SSH 面板运行 `tmux -L treemux -f /dev/null new -A -s treemux-<pane> [-c dir] \; set -g status off \; set -g allow-passthrough on \; set -g set-titles on`，独立 socket、不读用户配置；`detectTmux` 忽略 `treemux-` 前缀以免通用 tmux 重连路径劫持。L1 由守护进程持有 ssh 进程自动获得。 |
| 3.1 CLI | `treemux-helper send <id> <text> [--newline]`（解码 `\n` `\e` `\xNN`）、`events [--session] [--count] [--timeout]`（JSON 行）、`wait <id> --state <idle\|working\|blocked\|done\|error>`、以及既有的 `list/kill/ping/spawn`。守护进程现在把 OSC 133 标记 / OSC 9 / 777 / BEL 也实时广播给控制连接（GUI 只对"离线补发"的做处理，避免与 libghostty 重复）。 |

## 未做（按报告建议另行立项 / 留待后续）

- 2.3 opt-in hook（为 Claude Code / Codex 补 7577 恢复命令）：按 §6.17 红线需要 Settings 内的预览 + 备份 + 卸载流程，独立分支实现更稳妥。
- 3.2 非 7501 工具的状态 hook、3.3 headless libghostty-vt（需要单独构建上游 `libghostty-vt`）。
- L3 远端 helper、libghostty fork、Agent 原生 API 深度集成（Phase 4+）。

## 验证
- `RemoteTmuxPolicyTests`；全量 1159 个单元测试通过。
- 真机 CLI：`spawn` → `events` 看到 `foregroundChanged`；程序发出 `OSC 7501;state=blocked:kind=question:app=demo:msg=aGVsbG8=` 后 `events` / `wait --state blocked` 均收到解析后的记录（message 已 base64 解码）。
