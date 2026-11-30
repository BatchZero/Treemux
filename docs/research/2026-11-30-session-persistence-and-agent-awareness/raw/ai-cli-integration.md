卡皮巴拉，调研完成。全程只读：未启动任何交互会话、未向模型发送 prompt、未改动任何 hooks/settings；本机 CLI 仅运行过 `--help`/`--version`。所有产物在 `/tmp/research/aicli/`（索引见 `INDEX.md`）。

# AI CLI 终端集成面调研（treemux pane 感知）

标注：**[已验证]** = 我在本机二进制/源码/官方文档中直接看到；**[推断]** = 由证据推出但未直接证实。证据指针格式：`文件:行` / 二进制偏移 `@offset` / URL+章节。

## 0. 最重要的结论

1. **OSC 7501 "Program Status Protocol" 已是现成的标准答案**。会主动上报 `idle|working|blocked|done|error` 的 CLI：Claude Code（≥2.1.295）、Codex（≥0.163.0）、pi（≥1.1.0）、Qwen Code、Goose、Kiro CLI。规范：https://www.superlogical.com/rex/docs/build/program-status （rev 0.4，即 Rex 的协议）。
2. **libghostty 上游已合并解析器**：ghostty-org/ghostty PR #14560（2026-10-06 merged）新增 `GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS` + 回调 `GhosttyTerminalProgramStatusFn(GhosttyTerminal, void*, const GhosttyTerminalProgramStatus*)`，结构体含 `state/kind/progress/id/app/title/message`。"The terminal doesn't store reports, so your application keeps them… The terminal only answers the support query (`OSC 7501 ; ?`) while the effect is set"。**treemux 现 bundled 的 `Treemux/Vendor/GhosttyKit.xcframework`（2026-03-25）头文件里没有这些 opt**，只有旧式 runtime 回调 [已验证]。
3. **任何 CLI 的 hook 都无法直接向 pane 写转义序列**：hook 的 stdout/stderr 全部被捕获；Claude Code 与 Codex 还用 setsid（无控制终端）。唯一例外是 Claude Code hook 的 JSON 字段 `terminalSequence`（白名单 OSC 0/1/2/9/99/777/BEL，不含 7501）。
4. **treemux 当前环境**：`TERM=xterm-ghostty`、`TERM_PROGRAM=Treemux`、`TERM_PROGRAM_VERSION=<app 版本>`、`GHOSTTY_SHELL_FEATURES=title,sudo`（`Treemux/Services/Terminal/ShellSession.swift:355-366`、`Ghostty/TreemuxGhosttyShellIntegration.swift:17`）。结果：Claude Code 把终端识别为 **ghostty**（它先看 `TERM`），Codex/Gemini/opencode 等把 treemux 当未知终端。
5. **标题**只有 Gemini CLI、Codex、Claude Code、Cursor（可选）、Copilot 会随状态变化；pi、opencode、Goose 的标题是静态的。

---

## 1. Claude Code（本机 2.1.319，Bun 编译 Mach-O，`~/.local/share/claude/versions/2.1.319`）

### 1.1 Hooks [已验证]
- 事件（二进制 @259937245）：`PreToolUse, PostToolUse, PostToolUseFailure, PostToolBatch, Notification, UserPromptSubmit, UserPromptExpansion, SessionStart, SessionEnd, Stop, StopFailure, SubagentStart, SubagentStop, PreCompact, PostCompact, PreModelSwitch, PostModelSwitch, PermissionRequest, PermissionDenied, Setup, TeammateIdle, TaskCreated, TaskCompleted, Elicitation, ElicitationResult, ConfigChange, WorktreeCreate, WorktreeRemove, InstructionsLoaded, CwdChanged, FileChanged, DirectoryAdded, MessageDisplay`。SessionEnd `reason`：`clear|resume|logout|prompt_input_exit|other`（无 `exit`）。
- 配置：`~/.claude/settings.json`、`.claude/settings.json`、`.claude/settings.local.json`、macOS 托管 `/Library/Application Support/ClaudeCode/managed-settings.json`、插件 `hooks/hooks.json`、`--settings`。形状 `{"hooks":{"<Event>":[{"matcher":"Bash","hooks":[{"type":"command","command":"…","timeout":30,"async":false}]}]}}`；`disableAllHooks`。优先级 managed > 命令行 > local > project > user（https://code.claude.com/docs/en/hooks.md、settings.md）。交互式首次需通过 workspace trust 对话框才加载 hooks。
- stdin 公共字段：`session_id, prompt_id, transcript_path, cwd, permission_mode, hook_event_name`（+ `agent_id/agent_type`）；各事件：`tool_name/tool_input/tool_use_id/tool_response`、`prompt`、`message/title/notification_type`、`last_assistant_message/stop_hook_active`、`SessionStart.source(startup|resume|clear|compact|fork)`、`PreCompact.trigger(manual|auto)`。`Notification.notification_type`：`permission_prompt`（提示等待约 6s 后才发）、`idle_prompt`（约 60s）、`auth_success`、`elicitation_dialog`、`agent_needs_input`、`agent_completed`…（hooks.md）。`PermissionRequest` 在弹权限框的**瞬间**触发，比 `Notification` 及时。
- stdout：纯文本进入上下文；JSON：`continue`、`stopReason`、`systemMessage`、`decision:"block"`+`reason`、`hookSpecificOutput.permissionDecision(allow|deny|ask|defer)`、`updatedInput`、`additionalContext`。退出码：0 成功 / 2 阻断（stderr 给模型）/ 其他非阻断。
- **TTY**：二进制 @273033129 显示 hook 以 `stdio: ['pipe','pipe','pipe']` spawn、stdin 写 JSON；文档 hooks.md 明确 "command hooks run in their own session without a controlling terminal. The hook process … can't open `/dev/tty` or send escape sequences directly"。`terminalSequence` 白名单：OSC 0/1/2、9（含 9;4）、99、777、BEL；仅交互式会话、非后台 hook 生效。

### 1.2 内置通知 [已验证，二进制 @276608946 / @281368353 + terminal-config.md]
- 设置 `preferredNotifChannel`，默认 `"auto"`，取值 `auto|iterm2|terminal_bell|iterm2_with_bell|kitty|ghostty|notifications_disabled`（`/config` 里叫 "Local notifications"）。
- `auto` 判定（@259671223 + @281368353）：`TERM==="xterm-ghostty"` → **"ghostty"**（先于 `TERM_PROGRAM`）→ `ESC ] 777 ; notify ; <title> ; <body> BEL`；`iTerm.app` → `ESC ] 9 ; <title>: <body> BEL`；kitty → OSC 99（`i=<id>:d=0:p=title`、`i=<id>:p=body`、`i=<id>:d=1:a=focus`）；`Apple_Terminal` → BEL（osascript 检查 audible bell）；其他 → 无。**treemux 实际走 ghostty → OSC 777**。
- OSC 9;4 进度（`mvt()`）：仅 ConEmu、`TERM_PROGRAM=ghostty`≥1.2.0、`iTerm.app`≥3.6.6 → treemux 拿不到。设置项 `terminalProgressBarEnabled`（默认 true）。
- iTerm2 标签状态：`ESC ] 21337 ; indicator=<#rgb>;status=<text>;status-color=<#rgb>`。

### 1.3 标题 [已验证，@281314802 `sot()`、@300257742 `fee()`]
- 写 `ESC ] 0 ; <title> BEL`。文本 = `${prefix} ${terminalTitle}`；prefix：空闲 `✳`，工作中 `◐`/`◑` 每 960ms 交替，tmux/screen 下固定 `✳`；**终端支持 OSC 7501 时不加前缀**。`terminalTitle = serviceName ?? sessionTitle ?? aiSessionTitle ?? agentTitle ?? haikuTitle ?? "Claude Code"`，不随 working/blocked 改变正文。
- `process.title = "claude"`；`CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1` 同时关闭标题与 OSC 7501 上报。

### 1.4 OSC 7501 上报 [已验证，二进制 @268276558 `Hio()`、@300261686 `_Me()`、@276617549 `XYs()`]
- 探测：启动时写 `\x1b[>7u\x1b[?u` + `\x1b]7501;?\x07` + `\x1b[c`，回复必须先于 DA1；终端回复匹配 `^\x1b\]7501;\?…(\x07|\x1b\\)` 即视为支持。
- 报告：`ESC ] 7501 ; state=<s>:app=claude-code[:id=<id>][:kind=<k>][:progress=0..100][:title=<b64>][:msg=<b64>] BEL`（kitty 下用 ST）。状态映射：busy 或 idle+queued → `working`(msg=workingDetail)；waiting → `blocked`，kind 映射 `{"permission prompt":"permission","sandbox request":"permission","worker request":"permission","goal proposal":"permission","input needed":"question","dialog open":undefined}`，msg=blockedText；上轮完成 → `done`；stopped → `idle`；出错 → `error`（认证类错误 → `blocked kind=auth`）。后台 teammate 以 `id`+`title` 单独上报。退出写 `state=clear`。
- 限制（文档 terminal-config.md "See session status in your terminal"）：需 ≥v2.1.295；tmux 内不生效；`--bg` 后台会话不报告。

### 1.5 屏幕特征串 [已验证]
`esc to interrupt`、`Do you want to proceed?`、`tell Claude what to do next`、`No, and ask again next time`；ghostty/darwin spinner 帧 `· ✢ ✳ ✶ ✻ ✻`。

### 1.6 进程 [已验证]
`ps` 实测 `COMM=claude ARGS="claude --version"`（Bun 改写 process title）。子进程环境标记：`CLAUDECODE=1`、`CLAUDE_CODE_SESSION_ID`、`CLAUDE_PID`、`CLAUDE_CODE_ENTRYPOINT`（env-vars.md）。

### 1.7 Alt screen [已验证]
设置 `tui: "default"|"fullscreen"`（fullscreen = alt-screen，等价 `CLAUDE_CODE_NO_FLICKER=1`；`CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=1` 关）；`/tui fullscreen` 切换；默认判定表见 fullscreen.md（首启 ≥v2.1.239 默认 fullscreen，否则 classic；tmux -CC / SSH 到 Windows 自动禁用）。另发 OSC 133（`A;redraw=0` 开始，`C`+`D` 结束）、sync output 2026（探测后启用）。

### 1.8 API / 远程 [已验证]
- headless：`claude -p --output-format stream-json`（`system/init`、`assistant`、`user`、`result{subtype,is_error,num_turns,total_cost_usd…}`）；`CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS=1` 时输出 `session_state_changed`：`running|idle|requires_action`。**没有** `claude ai "ask"` 这类命令。
- `claude agents --json`：外部读取所有会话状态（`kind interactive|background`、`state working|blocked|done|failed|stopped`（后台）、`pid`、`status busy|waiting|idle`、`waitingFor`）。`claude --bg` + `claude attach <id|name>`、`claude logs`、`claude stop`。
- 远程：hooks 是 CLI 所在机器的配置；项目级 `.claude/settings.json` 可随仓库分发；会话文件 `~/.claude/projects/<cwd 转义>/<session-id>.jsonl`。

---

## 2. Codex CLI（本机 0.172.0，Rust 原生，`~/.codex/packages/standalone/current/bin/codex`）

### 2.1 Hooks [已验证，二进制 + 本机 `~/.codex/hooks.json` + 源码]
- 事件 14 个：`PreToolUse, PermissionRequest, PostToolUse, PreCompact, PostCompact, SessionStart, SessionEnd, UserPromptSubmit, SubagentStart, SubagentStop, Stop, Interrupt, PreModelRequest, PostModelRequest`（`codex-rs/protocol/src/protocol.rs:1802-1817`）。无 `Notification` 事件。
- 配置：`$CODEX_HOME/hooks.json`、项目 `.codex/hooks.json`（需 trust）、`/etc/codex/hooks.json`、插件 `hooks/hooks.json`，或 `config.toml` 的 `[[hooks.<Event>]]`。形状与 Claude Code 相同（本机实例：`{"hooks":{"SessionStart":[{"hooks":[{"type":"command","command":"/bin/sh -c 'rex __internal session-start --agent codex …'","timeout":5}]}]}}`）。非 managed hook 需在 `/hooks` 审阅信任。
- stdin：`session_id, transcript_path, cwd, hook_event_name, model, turn_id, permission_mode` + 事件字段（`tool_name/tool_input/tool_response`、`prompt`、`stop_hook_active/last_assistant_message`、`SessionStart.source`、`PreCompact.trigger`）。输出 `decision/reason/hookSpecificOutput/stopReason/suppressOutput/systemMessage/additionalContext`；exit 2 阻断。
- **TTY**：`hooks/src/engine/command_runner.rs:516` 用 `ProcessMode::NewSession`（setsid），stdout/stderr 捕获。

### 2.2 通知 [已验证，二进制 @231003079 + 源码]
- `tui.notifications`（默认 true）、`tui.notification_method`：`auto|osc9|osc777|bel`（默认 auto）、`tui.notification_condition`：`unfocused|always`（默认 unfocused，依赖终端发 focus 事件 `?1004h`；终端不发则永不通知）。
- 序列（`tui/src/notifications/osc.rs`）：`ESC ] 9 ; <msg> BEL`、`ESC ] 777 ; notify ; Codex ; <msg> ST`、BEL；tmux 用 `\x1bPtmux;…\x1b\\`。类型 `agent-turn-complete`、`approval-requested`、`async-question`、`plan-mode-prompt`。
- `auto` 只对 Ghostty/iTerm2/Kitty/Warp/WezTerm 发 OSC 9，否则 BEL。识别顺序 `TERM_PROGRAM` → `GHOSTTY_RESOURCES_DIR` → … → `TERM`；`TERM_PROGRAM` 白名单含 `ghostty, rex, orca, iterm.app, wezterm, kitty…`，**不含 treemux**（`terminal-detection/src/lib.rs:308-430`）→ 推断 treemux 下为 BEL。
- `notify = ["prog", …]`：最后一个 argv 是 JSON `{"type":"agent-turn-complete","thread-id","turn-id","cwd","client":"codex-tui","input-messages":[…],"last-assistant-message"}`；stdin/stdout/stderr 全 null；项目级 config 不能设置。

### 2.3 标题 [已验证，`tui/src/terminal_title.rs` + 二进制]
- `ESC ] 0 ; <title> BEL`，默认项 `activity | thread-name | project-name`：`activity` 为盲文 spinner（100ms/帧）；待审批时前缀 `[ ! ] Action Required`（闪烁为 `[ . ]`）。`[tui].terminal_title` 可配置项：`model(-with-reasoning), reasoning, current-dir, project-name, hostname, git-branch, run-state(Starting|Ready|Working|Waiting|Thinking), context-remaining, context-used, used-tokens, thread-name, thread-title, task-progress, thread-id…`。退出写空标题。

### 2.4 OSC 7501 [已验证，`tui/src/terminal_program_status.rs`，二进制 @230991493]
- **无需探测**：stdout 是 TTY 且非老 VTE（<5400）即上报。`ESC ] 7501 ; state=<idle|working|blocked|done|error> : app=codex [:kind=permission|question|auth] [:id=<dialog-id>] ST`；退出 `state=clear`。`Done`/`Error` 保持到用户按键/粘贴/点击才回 `Idle`。iTerm2 另发 `ESC ] 21337 ; status=…;indicator=…;status-color=;detail=… BEL`。
- 另有可编程 **statusline MCP 协议**：Codex 每约 1s `resources/read`，`_meta["com.openai/codex-statusline-state"]` 带 `thread.agent.state`（`starting|ready|working|waiting|thinking`），可作旁路状态桥（内嵌 skill `create-statusline`，二进制提取件 `local/codex-create-statusline-SKILL.md`）。

### 2.5 屏幕特征串 [已验证，源码 main；0.172.0 二进制]
`Working (1s • esc to interrupt)`（源码 `status_indicator_widget.rs:318`；本机二进制由片段拼接）、`Thinking`、`Reconnecting to server…`、`{n}% context left`、`esc esc to edit previous message`、`Waiting for verification…`、`Trust this folder?`、`Working/InputRequired/Completed/Failed/Blocked`。

### 2.6 进程 / Alt screen [已验证]
`COMM=codex`；默认 alternate screen（`--no-alt-screen` 转 inline；`tui.alternate_screen=auto|always|never`）；启动发 DA1/DA2/`CSI ? u`/`CSI ?1007$p`/OSC 10;?/11;?，开 `?1004h ?2004h`、鼠标、kitty 键盘 `CSI >5u|>7u`；不用 mode 2026。子进程标记：`CODEX_SANDBOX`、`CODEX_THREAD_ID`、`CODEX_CI`。

### 2.7 API / 远程 [已验证]
- TUI 是 app-server 的客户端（`clientInfo.name="codex-tui"`），默认自动起共享 daemon（`--no-daemon` 内嵌）；`codex app-server`（stdio/`--listen ws://|unix://`）、`codex app-server daemon start|…`、`codex app-server proxy --sock`、`codex queue --thread <id> --message <text>`、`codex agents`、`codex --remote`。协议 v2：`initialize`、`thread/start|resume|list`、`turn/start|steer|interrupt`、服务器→客户端 `item/commandExecution/requestApproval`、`item/fileChange/requestApproval`、`item/tool/requestUserInput`，通知 `thread/status/changed`（`activeFlags: waitingOnApproval|waitingOnUserInput`）、`turn/completed`、`item/agentMessage/delta` 等。旧 `newConversation/sendUserMessage/exec_approval_request` 已移除。
- `codex exec --json`：`thread.started, turn.started, turn.completed, turn.failed, item.started|updated|completed, error`。
- 存储：`~/.codex/sessions/YYYY/MM/DD/rollout-<ts>-<uuid>.jsonl`、`session_index.jsonl`、`state_5.sqlite`、`thread_history_1.sqlite`、`~/.codex/ipc/ipc.sock`（本机存在）。
- 远程：项目 `.codex/config.toml` + `.codex/hooks.json`（需 trust）；SSH 时可能探测 Terminal.app 走 inline。

---

## 3. opencode（本机 1.3.17，Bun 编译 Mach-O；TUI = OpenTUI/Solid + libghostty wasm 渲染）

- **Hooks（插件）** [已验证，`packages/plugin/src/index.ts:172-276`]：`event`(catch-all)、`tool.execute.before{tool,sessionID,callID}`→`{args}`、`tool.execute.after{…,args}`→`{title,output,metadata}`、`shell.env`、`chat.message/params/headers`、`command.execute.before`。`permission.ask` 声明了但从未触发。位置 `~/.config/opencode/plugins/*.{ts,js}`、项目 `.opencode/plugins/`、config `plugin: [...]`。
- **状态事件** [已验证]：`session.status {sessionID,status}`，`status = {type:"idle"} | {type:"busy"} | {type:"retry",attempt,message,next}`；`session.idle`（deprecated）；`permission.asked`（完整请求对象）、`question.asked`、`session.error`、`message.part.updated`。
- **通知** [已验证]：**没有任何** bell/OSC 9/777/99/9;4。
- **标题** [已验证，二进制 @83676270]：`OpenCode` 或 `OC | <会话标题≤40>`，不随状态变；`OPENCODE_DISABLE_TERMINAL_TITLE=1` 关闭。
- **屏幕** [已验证]：忙时方块 spinner（关动画 `[⋯]`）+ `esc interrupt` / `esc again to interrupt`（5s 内连按两次才中断）；空闲显示输入提示；权限弹窗 `△ Permission required`，选项 `Allow once / Allow always / Reject`；页脚 `△ N Permission(s)`。**Ctrl+C 在空输入框直接退出**。
- **进程**：`COMM=opencode`。**Alt screen**：默认 alternate（`?1049h`），鼠标+kitty 键盘。
- **API/附着** [已验证，`cli/cmd/tui/thread.ts:171-185`]：默认 TUI **不监听任何端口**（server 跑在 Worker 内），第三方无法附着；`opencode --port N` 后可用 `GET /event`(SSE)、`GET /session/status`、`POST /permission/:id/reply`、`/tui/append-prompt|submit-prompt|execute-command{session_interrupt}|show-toast`（`server/routes/tui.ts`）。`opencode serve`、`opencode attach <url>`、`opencode acp`（ACP stdio JSON-RPC）、`opencode run --format json`。注意：仓库 main/官网已是 V2（共享 server + `~/.local/state/opencode/service.json`），1.3.17 是 V1。
- **远程**：插件/配置按机器 + 仓库 `.opencode/`。

---

## 4. pi（本机 1.7.0，Node 脚本，`~/.pi/agent/install/releases/1.7.0/…/dist/bundle/cli.js`）

- **Hooks（extensions）** [已验证，docs/extensions.md]：`~/.pi/agent/extensions/*.ts|js`、项目 `.pi/extensions`（需 trust）、settings `packages/extensions`。事件：`before_agent_start, agent_start, turn_start/turn_end, tool_execution_start/update/end, tool_call(可 block), tool_result, agent_end, agent_before_settle, agent_settled{aborted}`、`session_start{reason}`、`session_shutdown{reason}`、`input`、`context`、`ui_prompt_start/end`。`agent_end` **不是**最终空闲信号，要用 `agent_settled`。
- **OSC 7501** [已验证，`pi-tui/dist/program-status.js`、`terminal.js:203-217`]：探测 `\x1b[>7u\x1b[?u\x1b]7501;?\x1b\\x1b[c`（回复须先于 DA1）；报告 `ESC ] 7501 ; state=<s>:app=pi[:kind=<k>][:msg=<b64>] ST`。`working`（run/compaction）、`blocked`（`confirm`→permission、`select/input`→question、登录→auth；msg=对话框标题首行）、`done`/`error`（msg=错误首行）、`idle`。`PI_PROGRAM_STATUS=1|0` 覆盖。
- OSC 9;4 进度 `\x1b]9;4;3\x07`/`\x1b]9;4;0\x07`：设置 `terminal.showTerminalProgress` 默认 false。OSC 7577（resume）仅当终端设置 `OSC7577_TOKEN`。
- **通知**：无（无 bell/OSC 9/777）。
- **标题** [已验证，`interactive-mode.js:915-924`]：`π - <sessionName> - <cwdBasename>` 或 `π - <cwdBasename>`，不随状态变。
- **屏幕** [已验证]：`Working (esc to interrupt)`、`Retrying (n/m) in Ns... (esc to cancel)`、`Compacting context... (esc to cancel)`、`Auto-compacting...`、`Summarizing branch...`；spinner `⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏`。
- **进程** [已验证，实测 PID 36743]：`ps` 显示 `COMM=pi ARGS="pi "`，真实可执行是 Homebrew node；RPC 模式 `pi-rpc`。树：`login → -zsh → pi → bash -c`。子进程标记 `AI_AGENT=pi`、`PI_CODING_AGENT=true`、`PI_SESSION_ID/PI_SESSION_FILE`。
- **Alt screen** [已验证]：`tuiMode` 默认 `fullscreen`（`?1049h`），`regular` 为 inline；`--tui-mode` 或 `/settings` 切换。
- **API** [已验证]：`pi -p`、`--mode json`（JSONL：`agent_start, turn_start, message_*, tool_execution_*, agent_end, agent_settled`）、`--mode rpc`（命令 `prompt/steer/follow_up/abort/get_state{isStreaming,isCompacting,sessionId,sessionFile}`）。会话 `~/.pi/agent/sessions/--<path>--/<ts>_<uuid>.jsonl`。

---

## 5. Gemini CLI（本机 0.23.0，Homebrew node 脚本；main@2026-11-25 = 0.73.0-nightly）

- **Hooks** [已验证，docs/hooks/reference.md + 本机 0.23.0 `hooks/hookRunner.js`]：事件 `BeforeTool, AfterTool, BeforeAgent, AfterAgent, Notification, SessionStart, SessionEnd, PreCompress, BeforeModel, AfterModel, BeforeToolSelection`；配置 `~/.gemini/settings.json` `hooks.<Event>[{matcher, sequential, hooks:[{type:"command", command, name, timeout(ms)}]}]`，`hooksConfig.enabled/disabled[]`。stdin `session_id, transcript_path, cwd, hook_event_name, timestamp`；`SessionStart.source=startup|resume|clear`、`SessionEnd.reason=exit|clear|logout|prompt_input_exit|other`、`Notification.notification_type="ToolPermission"`。输出 `systemMessage, continue, stopReason, decision(allow|deny|block), reason, hookSpecificOutput`；exit 0/2/其他=警告。执行 `stdio: ['pipe','pipe','pipe']`，env `GEMINI_PROJECT_DIR`+`CLAUDE_PROJECT_DIR`。项目配置受 `security.folderTrust.enabled`（默认关）约束。
- **通知** [已验证，`packages/cli/src/utils/terminalNotifications.ts`]：`general.enableNotifications` 默认 **false**；`general.notificationMethod = auto|osc9|osc777|bell`。OSC 9 `\x1b]9;<title> | <subtitle> | <body>\x07`；OSC 777 `\x1b]777;notify;<title>;<subtitle> | <body>\x07`；auto：iTerm2→OSC 9，Alacritty/Apple/VSCode/WT→BEL，**其他→OSC 777**。事件：`attention`（"Gemini CLI needs your attention"）、`session_complete`。本机 0.23.0 的 dist 里**没有**通知模块（旧版 `notifications.style` 配置已不存在）。
- **标题** [已验证，`packages/cli/src/utils/windowTitle.ts`]：`ui.dynamicWindowTitle`（默认 true）→ `✋  Action Required (<ctx>)`、`⏲  Working… (<ctx>)`、`◇  Ready (<ctx>)`、`✦  Working… (<ctx>)`（`ui.showStatusInTitle` 时 `✦  <thought> (<ctx>)`），补空格到 80 列；`ESC ] 0 ; <title> BEL`，退出清空；`ui.hideWindowTitle` 关闭。ctx = `CLI_TITLE` 或目录名。**无 OSC 7501**。
- **屏幕**：`(esc to cancel, 12s)`、`Do you want to proceed?`、`Press Esc again to rewind|clear prompt`。
- **进程** [已验证]：`COMM=/opt/homebrew/opt/node/bin/node ARGS="node …/gemini --version"`（需按 argv 识别）。
- **Alt screen**：`ui.useAlternateBuffer` 默认 false（inline）。
- **API/远程**：`gemini -p --output-format json|stream-json`（`init, message, tool_use, tool_result, error, result`）、`gemini --acp`。本机 0.23.0 比线上旧很多。

---

## 6. 其他（摘要，证据见各子代理 FINDINGS）

- **Amp**（`@ampcode/cli`，原生 Bun 二进制 `amp`）：无 shell hooks，仅插件事件 `session.start/agent.start/tool.call/tool.result/agent.end`；通知 `afplay`，SSH/`AMP_FORCE_BEL` → BEL，bundle 有 OSC 777；**不写标题**；TUI 总是 `?1049h`；屏幕 `Thinking/Streaming/Running Tools`，中断键 `esc esc`；`-x --stream-json`（Claude 兼容格式）。
- **Cursor CLI**（`cursor-agent`，实为 `node index.js`，需按 argv[0]/`CURSOR_AGENT=1` 识别）：`~/.cursor/hooks.json`/`.cursor/hooks.json`，21 事件，兼读 Claude `settings.json`；通知默认开：ghostty/warp → OSC 777，iterm2 → OSC 9，kitty → OSC 99，Apple → BEL；标题 `Cursor Agent (<branch>)`，`display.showStatusIndicators` 可加 emoji 状态；主界面 inline；`--output-format stream-json`、`agent acp`。
- **GitHub Copilot CLI**（`copilot`，Node SEA 原生）：`~/.copilot/hooks/*.json`、`.github/hooks/*.json`，14 事件（接受 Claude 风格事件名）；`terminalNotifications`（默认关，ghostty/WezTerm → OSC 777）、`terminalProgress`（默认开 → OSC 9;4）；标题 `<intent> - <title> - GitHub Copilot`；总是 alt screen；`-p --output-format json`、`--acp`。
- **Qwen Code**（0.29.1，node）：Claude 风格 hooks，默认启用；**发 OSC 7501 `app=qwen-code`**；通知按终端 OSC 9/99/777/BEL（默认 `terminalBell` true）；标题 `Qwen - <dir>` + 状态前缀 `◐ `/`✳ `；默认 alt screen；`--output-format stream-json`、`--acp`、`qwen serve`。
- **Goose**（1.61.x，Rust）：hooks 走插件 `~/.agents/plugins/<p>/hooks/hooks.json`；**发 OSC 7501 `app=goose`**（`GOOSE_CLI_PROGRAM_STATUS`）；`GOOSE_CLI_BELL` 默认关；标题 `🪿 <dir>` 静态；屏幕 `Thinking...  (Ctrl+C to interrupt)`；`goose run --output-format stream-json`、`goose acp`。
- **Aider**（0.86.2，Python）：无 hooks、无标题、无 OSC；`--notifications` → osascript；屏幕 `> `/`diff> ` 提示符、`(Y)es/(N)o…`。
- **Kiro CLI**（3.7.x，原 Amazon Q CLI）：`.kiro/hooks/*.json`、`~/.kiro/hooks/`；**发 OSC 7501**（`KIRO_NO_PROGRAM_STATUS=1` 关）；`chat.notificationMethod auto|bell|osc9`；默认 inline，`/fullscreen` 切换；`--output-format stream-json`、`kiro-cli acp`。
- **OpenHands CLI**（已停止维护）：`.openhands/hooks.json`；inline Textual；`⠋ Working (12s • ESC: pause)`。

---

## 汇总表

| CLI | 版本 | hooks 事件 | 配置位置 | 自带通知 / 状态上报 | 标题行为 | 屏幕特征串 | 进程形态 | 远程可用性 |
|---|---|---|---|---|---|---|---|---|
| Claude Code | 2.1.319 | 35 个（见 1.1） | `~/.claude/settings.json`、`.claude/settings.json`、`.local.json`、插件 | OSC 7501（需回复探测）；auto→OSC 777（treemux 下）；OSC 9;4 仅 ghostty/iTerm | `✳/◐/◑ + 会话标题`，支持 7501 时无前缀 | `esc to interrupt`、`Do you want to proceed?` | 原生 Bun，comm=`claude` | 项目级 settings 可分发；hook 无 tty |
| Codex | 0.172.0 | 14 个 | `~/.codex/hooks.json`、`.codex/hooks.json`、`[hooks]` | OSC 7501（无条件）；auto→BEL（treemux 下，需 focus 事件） | `⠋ spinner / [ ! ] Action Required \| 线程名 \| 项目`，可配置 | `Working (… • esc to interrupt)`、`% context left` | 原生 Rust，comm=`codex` | 项目级需 trust；有 daemon/app-server |
| opencode | 1.3.17 | 插件事件 | `~/.config/opencode/plugins`、`.opencode/plugins` | 无 | `OpenCode` / `OC \| 标题`（静态） | `esc interrupt`、`△ Permission required` | Bun，comm=`opencode` | 默认无端口，需 `--port` |
| pi | 1.7.0 | extension 事件 | `~/.pi/agent/extensions`、`.pi/extensions` | OSC 7501（需回复探测）；OSC 9;4 可选 | `π - 名 - 目录`（静态） | `Working (esc to interrupt)` | node，comm=`pi` | 项目级需 trust |
| Gemini CLI | 0.23.0 / 0.73 nightly | 11 个 | `~/.gemini/settings.json` | 默认关；开后 auto→OSC 777 | `✦ Working… / ✋ Action Required / ◇ Ready`（动态） | `(esc to cancel, 12s)` | node 脚本，comm=`node` | folderTrust 可选 |
| Amp | 2026.11 | 插件事件 | `~/.config/amp/plugins` | afplay / BEL / OSC 777 | 不写 | `Thinking`… | 原生 Bun | 机器级 |
| Cursor CLI | 2026.11.22 | 21 个 | `~/.cursor/hooks.json`、`.cursor/hooks.json` | 默认开，OSC 777/9/99/BEL | `Cursor Agent (<branch>)`，可选 emoji | `Waiting for approval...` | node（argv0） | 项目级需 trust |
| Copilot CLI | 1.0.117 | 14 个 | `~/.copilot/hooks/*.json`、`.github/hooks/*.json` | OSC 777（默认关）；OSC 9;4 默认开 | `<intent> - <title> - GitHub Copilot` | `(Esc to stop)` | Node SEA | 仓库 hooks 需 trust |
| Qwen Code | 0.29.1 | Claude 风格 | `~/.qwen/settings.json`、`.qwen/` | OSC 7501；OSC 9/99/777/BEL | `Qwen - <dir>` + `◐/✳` | `esc to cancel`、`Do you want to proceed?` | node | 项目 hooks 需审批 |
| Goose | 1.61.x | 12 个（插件） | `~/.agents/plugins` | OSC 7501；BEL 可选 | `🪿 <dir>`（静态） | `Thinking... (Ctrl+C to interrupt)` | Rust | 机器级 |
| Aider | 0.86.2 | 无 | — | 无（`--notifications`→osascript） | 无 | `> `、`(Y)es/(N)o` | Python | `.aider.conf.yml` |
| Kiro CLI | 3.7.x | 15+ | `.kiro/hooks/*.json`、`~/.kiro/hooks/` | OSC 7501；`auto\|bell\|osc9` | 默认关 | Yes/Trust/No | 原生 | 项目级 |
| OpenHands | 1.16.0（停维） | 6 个 | `.openhands/hooks.json` | 无 | 无 | `Working (… ESC: pause)` | Python | 项目级 |

## 对终端 App 最稳健的通用方案（按可靠性）

1. **OSC 7501 程序状态（直通解析）** — 结构化、带 `app=` 身份、含 blocked 的 `kind`；覆盖 Claude Code/Codex/pi/Qwen/Goose/Kiro。依据：各实现均写 stdout；规范定义了生命周期（进程退出或 OSC 133 A 时丢弃 working/blocked，done/error 保留）。要点：需回答 `OSC 7501 ; ?`（Claude Code/pi 靠探测，Codex 无条件发）；treemux 需升级 libghostty（PR #14560）或在喂给 libghostty 前自行解析；同一 PTY 多会话（Claude 后台 teammate 用 `id`）。
2. **标题（OSC 0/2）** — 透传 ssh，Gemini/Codex/Claude/Cursor/Copilot 带状态；但各家的 disable 开关和格式不同，pi/opencode/Goose 静态，不能作为唯一来源。
3. **自带通知序列（OSC 9 / 777 / 99 / BEL / 9;4）** — 一次性事件，适合“提醒”，不保留当前状态；是否发出取决于各 CLI 对终端的识别与用户设置。treemux 应全部能处理：Claude Code 发 OSC 777，Codex 发 BEL（且要转发 focus 事件），Gemini 开启后发 OSC 777，Copilot 发 OSC 9;4。
4. **Hooks 旁路** — 所有主流 CLI 都有带 `session_id/cwd` 的 hooks，但 hook 进程拿不到 tty，需通过终端 CLI/socket/文件回传；是每台机器的配置，Claude Code 的 `terminalSequence` 是唯一官方直写通道。
5. **Agent 原生 API** — `claude agents --json`、Codex app-server/`codex queue`、opencode `--port` + SSE、pi RPC；信息最全，但要求终端拉起/拥有会话或用户额外配置。
6. **进程树 + 子进程环境标记** — `comm` 已被 claude/codex/opencode/pi 改写为 CLI 名，gemini 是 node，Cursor 是 node（看 `CURSOR_AGENT`）；适合做“图标识别”，不反映状态。
7. **屏幕文本抓取** — 最后手段：i18n、宽度、alt-screen 重绘都会破坏；精确串见上表。

## 未解决问题

1. treemux bundled libghostty 的具体版本，以及升级到含 `GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS` 的构建需要什么版本（上游 2026-10-06 后的 main）。
2. Codex 在 `TERM_PROGRAM=Treemux` + `GHOSTTY_RESOURCES_DIR` 下识别的最终结果（推断 Unknown→BEL）未实测。
3. Claude Code 在 2.1.319 的 fullscreen/alt-screen 默认值取决于首启版本与 feature flag，未实测。
4. hook 进程通过 `/dev/tty` 写序列在 Gemini/opencode/pi 下是否可行（无 setsid 时理论可行）未实测。
5. 第三方能否附着到已运行的 Codex TUI 会话（共享 daemon 的 Unix socket 订阅同一 thread）未验证。
6. Kiro CLI 的 OSC 7501 `app=` 值与 msg 内容；Amp OSC 777 触发时机；Copilot 嵌套 `hookSpecificOutput` 规则。
7. 本机 Gemini CLI 0.23.0 与线上 0.73 差异大，通知/标题结论基于 main 源码。
8. 所有“实际字节”均未用真实会话抓取（规则禁止启动交互会话），依据是二进制/源码中的字面量。