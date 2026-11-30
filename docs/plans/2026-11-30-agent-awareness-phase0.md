# Phase 0 — 零守护进程的 AI 感知 + 通知（设计与实现记录）

- 日期：2026-11-30
- 分支 / worktree：`feat/agent-awareness-phase0` → `.worktrees/feat+agent-awareness-phase0`
- 依据：`docs/research/2026-11-30-session-persistence-and-agent-awareness/README.md` 第 6.11–6.16 节与 Phase 0 路线表
- 前置：main 已升级 vendored GhosttyKit 到 1.4.0（`ghostty_surface_foreground_pid` / `ghostty_surface_read_text` 可用）

## 目标

不改进程架构，把今天已经在面板里流动、但没有被消费的信号（OSC 0/2 标题、OSC 9/777 通知、BEL、OSC 133;D 命令结束、OSC 9;4 进度、前台进程、屏幕文本）接进一个**纯逻辑的状态引擎**，再用它驱动面板头徽标、标签页图标/状态点、侧边栏注意力指示、系统通知与 Dock 角标。守护进程（Phase 1）上线后，OSC 7501 的自报状态走同一个引擎，启发式降为兜底。

## 架构

```
libghostty action ──┐
前台进程 (1 Hz, 仅可见面板) ──┤
viewport 文本 (0.5 Hz, 仅疑似 agent 面板) ──┼──▶ SessionActivityEngine (纯 struct) ──▶ ShellSession.activity
OSC 7501 (Phase 1, 经守护进程) ──┘             身份：进程 > 标题                      │
                                                 状态：显式信号立即 / 启发式两次一致       ▼
                                                                             AgentActivityCoordinator
                                                                               ├─ 设置过滤 + 可见性抑制 + 限速 → UNUserNotificationCenter
                                                                               ├─ Dock 角标（未查看的 blocked/done/error/bell）
                                                                               └─ 点击通知 → revealPane（工作区 › 工作树 › 标签 › 面板）
```

### 模块

| 文件 | 职责 |
|---|---|
| `Services/Activity/AgentStatus.swift` | `AgentState` / `AgentBlockedKind` / `AgentStatusRecord` / `ProgramStatusReport` 等纯值类型（与守护进程共享同一模型） |
| `Services/Activity/ProgramCatalog.swift` | 工具注册表：`app` id、显示名、单色 SF Symbol 字形、进程名 / argv / 环境变量规则（附录 A.6） |
| `Services/Activity/TitleNormalizer.swift` | 标题归一化（Claude `✳/◐/◑`、tmux `S:W:程序 - "标题"`、Codex spinner、Gemini 状态前缀）与标题 → 状态规则 |
| `Services/Activity/ScreenTextHeuristics.swift` | viewport 末 30 行的 working / blocked 特征串 |
| `Services/Activity/SessionActivityEngine.swift` | `SessionActivityEvent` → `SessionActivityState`，输出 `AgentAttentionRequest` |
| `Services/Process/ForegroundProcessInspector.swift` | `tcgetpgrp` 给出的 pid → `proc_pidpath` + `KERN_PROCARGS2` argv / 身份环境变量（只复制白名单键，不携带密钥） |
| `Services/Notifications/UserNotificationService.swift` | `UNUserNotificationCenter` 封装 + Dock badge |
| `Services/Notifications/AgentActivityCoordinator.swift` | 全局协调器：设置、可见性、限速、角标、点击路由 |
| `UI/Workspace/AgentStatusBadge.swift` | 面板头徽标 / 工具图标 / 状态字形（主题 token 着色） |

### 融合规则（与报告 6.13 一致）

- **身份**：`foregroundProcess`（进程名 / argv / 环境变量）> 标题规则；进程退出清空。
- **显式信号**（7501、通知、进度、命令结束）立即生效；**启发式**（标题、屏幕）需连续两次一致且间隔 ≥ 600 ms 才进入 working/blocked，回到 idle 立即。
- `done` / `error` 保留到用户查看（聚焦面板并按键，或点击通知）；`blocked` 在面板聚焦时清除；进程退出清除 working/blocked。
- **长命令**：仅对未识别为 agent 的面板，`duration ≥ 阈值` 且面板不可见 → `done`/`error` + 通知（避免 Claude Code 自己发出的 OSC 133 C/D 被当成普通命令）。
- 收到过 7501 之后，OSC 9;4 不再映射为状态（协议要求）。
- BEL 只做应用内徽标，不发系统通知；OSC 9/777 带原文通知（Claude Code 只在用户看起来不在时才发）。

### UI

- 面板头：工具图标 + 状态环（working = accent 环，有进度画扇形；blocked = warning `!`；done = success `✓`；error = danger `✕`），tooltip = `message`。
- 标签页：前置最多 2 个工具图标；状态点 precedence：未查看 attention（warning / success / danger）> working（accent）> 会话存在（muted）。
- 侧边栏：`.attention(kind)` 覆盖 `.working`。
- 颜色全部来自 `ThemeManager` token；顺带修正了 `TerminalPaneView.statusColor` 与标签页橙点的硬编码色值。

### 设置（Settings › Notifications）

按状态开关通知（完成 / 需要确认 / 出错 / 长命令 + 阈值）、"仅当面板不可见"、声音、Dock 角标。首次打开任一开关时请求系统通知授权。

### 清理

删除无引用的 `Treemux/Support/AIHooks` 资源与 `project.yml` 中的 folder 引用；删除仅测试引用的 `SessionBackendConfiguration.agent`；修正 README 中与实现不符的描述。

## 验证

- 单元测试：`SessionActivityEngineTests`、`TitleNormalizerTests`、`ProgramCatalogTests`、`ScreenTextHeuristicsTests`。
- 手工：在 treemux 中运行 Claude Code / Codex / opencode / pi，观察面板头与标签页状态；`sleep 12` 结束时（面板不可见）收到通知；点击通知跳回面板；SSH 下 claude 的标题通道仍能识别；标签页不再出现 `◐ Claude Code` 闪烁标题。
