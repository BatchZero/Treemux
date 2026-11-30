# Rex by Superlogical 调研报告（只读研究，未修改任何 Rex/treemux 状态）

> 研究范围：公开文档（全部页面 markdown）+ 本机安装（`/Applications/Rex.app` 0.1.0-preview.37 / build 2181，Rex Server 0.1.0-preview.25 / build 2147，API revision 24）。所有本地命令均为只读（`ls`/`otool`/`strings`/`lsof`/`launchctl print`/`rex ls|inspect|api list|block call process|program_status|program_resume_records|capture` 等），未创建/关闭/重命名任何 session、tab、pane，未 kill 任何进程。证据文件保存在 `/tmp/research/rex/`（`llms-full.txt`=全部文档、`server.strings`/`rex.strings`=二进制字符串、`block-inspect.json`、`api-list.txt`、`snapcopy/`=快照 DB 副本、`skill-guide.md`）。

---

## 0. 一句话结论

- **架构已验证**：Rex = **独立的 Go 编写的 Rex Server 进程（拥有全部 PTY）** + **多个瘦客户端（macOS/iOS/CLI）**，通过 **Unix socket（或 ssh/HTTP/Tailscale）上的 HTTP + WebSocket（`rex.control.v1` 控制 + `rex.data.terminal.v1` 数据）** 通信。Server 由 **launchd LaunchAgent** 托管（`gui/<uid>` 域），**GUI 退出/重启不影响 Server**（本机实证：Server 09:03 启动，GUI 10:12 重启，Server 未重启，终端全部保留）。
- **远程持久化已验证**：不是 tmux，而是**在远程主机上运行同一个 Rex Server**，客户端通过 `ssh -L <本地unix socket>:<远程unix socket>` 转发连接；远程 Server 同样持久化。
- **AI 感知已验证**：三层机制 ——(a) Server 侧进程树识别前台程序（`process`/`process_changed`）；(b) 程序自报状态 **OSC 7501 Program Status Protocol**（working/blocked/done/error + `app=`）；(c) 程序自报恢复命令 **OSC 7577 Program Resume Protocol**（带 token 签名）。客户端有 180+ 个按程序名的图标（含 claude/codex/opencode/gemini/pi/copilot/cursor 等），并在 tab/Dock/系统通知/声音上展示状态。**本机实证：Pi 正在向 Rex 上报 `state=working, app=pi` 和 resume record。**
- **关键对 treemux 的启示**：Rex 的持久化 **不是因为“终端跑在后台”，而是因为 PTY 的所有者是一个不随 GUI 退出的进程**；GUI 只是“显示器”。

---

## 1. 产品定位与文档要点

**已验证（文档）**：

- 定位："the multiplexer for all work"。文档入口 `https://www.superlogical.com/rex/docs.md`（索引）、`https://www.superlogical.com/rex/docs/llms-full.txt`（全部文档合一，13,039 行）、`https://www.superlogical.com/rex/docs/search.json`（1,155 个小节）、`https://www.superlogical.com/llms.txt`。每页可加 `.md` 后缀取 markdown。
- 阶段：beta；macOS 应用 + Linux/FreeBSD/Windows Server 对所有测试者开放；iOS/Windows 应用需报名（`installation.md`）。
- 文档页面清单（含 URL）：
  - Installation: `https://www.superlogical.com/rex/docs/installation`
  - **Session Restore**: `https://www.superlogical.com/rex/docs/features/session-restore`
  - Configuration File: `.../customize/config`（Lua `init.lua`，由 **server** 读取）
  - Keyboard Shortcuts / Key Sequences / Key Modes: `.../customize/keyboard-shortcuts`、`key-sequences`、`key-modes`
  - **Resume Rules**: `.../customize/resume-rules`
  - Custom Actions / Custom UI: `.../customize/actions`、`custom-ui`
  - **The CLI**: `.../automate/cli`
  - **Agents**: `.../automate/agent-skill`
  - Lua Scripts / Lua Events / Shell Scripting: `.../automate/lua-scripts`、`lua-events`、`shell-scripting`
  - **Server API**: `.../automate/server-api`
  - **Program Status Protocol (OSC 7501)**: `.../build/program-status`
  - **Program Resume Protocol (OSC 7577)**: `.../build/program-resume`
  - Server: `.../linux/installation`、`freebsd/installation`、`windows/installation`、`windows/running`、`linux/server-modes`、`shared-server`、`login-server`、**`remote-access`**、`upgrading`
  - References: `.../reference/cli`、`api`、`mac-actions`、`mac-settings`、`ios-actions`、`ios-settings`、`lua`、`events`、`privacy`
  - Beta: `.../beta/community-mcp`
  - 侧栏中 "Block Plugins"、"Resources and Limits" 为**占位（无链接，尚未发布）**。
- Privacy 页明确：**"Rex for Mac runs a Rex server on your Mac and talks to it over a Unix socket ... The app starts it without any network listeners or Tailscale."**（`llms-full.txt` 12940 行附近）。

---

## 2. 进程 / 架构模型

### 2.1 进程拓扑（本机实证，已验证）

```
launchd (PPID 1)
 ├─ PID 1356  rex server run --listen unix:///Users/yanu/Library/Application%20Support/rex/server.sock
 │             --websocket-origin-pattern https://rex.superlogical.com --log-max-size 50MiB
 │             --max-sessions 64 --max-blocks 1024 --max-windows 64 --max-panes 64 --log-format text
 │    （启动于 2026-11-30 09:03:17，版本 0.1.0-preview.25，launchd label:
 │      com.superlogical.rex.server.a5024e9c…fadf0b）
 │    ├─ /usr/bin/login -flp yanu /bin/bash --noprofile --norc -c '… exec -a "-$name" -- "$@"' rex-login zsh /bin/zsh   ← 每个终端 ×N（PTY 由 Server 持有）
 │    └─ …
 └─ PID 21966 /Applications/Rex.app/Contents/MacOS/Rex   （GUI，启动于 10:12:20，preview.37）
      ├─ PID 21987 rex __internal ssh-tunnel ssh://<user>@<remote-host>   （远程主机隧道）
      │     └─ /usr/bin/ssh -N -T -o ExitOnForwardFailure=yes -o StreamLocalBindUnlink=yes -o StreamLocalBindMask=0177
      │            -o ServerAliveInterval=15 -o ServerAliveCountMax=3 -o ControlMaster=no -o ControlPath=none
      │            -L "/Users/yanu/Library/Application Support/rex/ssh/e70e730a4742d6ca.sock":<远程 socket>
      └─ PID 21996 rex server logs --follow
```

证据：`ps -axo pid,ppid,lstart,command`；`launchctl print gui/501/com.superlogical.rex.server.<id>`。

### 2.2 Server 的 launchd 注册（已验证）

- `launchctl list` → `1356  0  com.superlogical.rex.server.a5024e9cf54e…fadf0b`；`type = LaunchAgent`，`domain = gui/501`，`runs = 1`，`last exit code = (never exited)`，`minimum runtime = 10`，`exit timeout = 5`，`jetsamproperties category = daemon`。
- `~/Library/LaunchAgents`、`/Library/LaunchAgents|LaunchDaemons` **均无** Rex plist；launchd 记录的 plist 路径为 `~/Library/Application Support/rex/servers/<server-id>/com.superlogical.rex.server.<id>.plist`，但**该文件在磁盘上不存在**（`ls -la` 仅见 `runtime.json`、`snapshot/`、`snapshot.lock`、`start.lock`）→ **推断**：Server 二进制写出临时 plist → `launchctl bootstrap` → 删除 plist（二进制中有 `launchd.writePlist`/`launchd.Bootstrap`/`launchd.Bootout`/`launchd.Kickstart`/`launchd: removing old plist`、`launchd: waiting for job %s to unload`、`<plist version="1.0">`）。因此注销/重启后该 job **不会自动恢复**，需由 App/CLI 再次拉起（与文档 Linux 部分一致：默认随登录存在；`rex server install` 才 enable-linger）。
- 环境变量（launchd job）：`REX_SERVER_READY_PATH=…/ready.fifo`（就绪 FIFO）、`REX_SERVER_START_LOCK_HELD=1`、`REX_SERVER_LOG_PATH`、`REX_SERVER=unix://…/server.sock`；stdout/stderr → `~/Library/Application Support/rex/servers/<id>.log`。
- Server 包来源：`/Applications/Rex.app/Contents/Helpers/Rex Server.rex`（bundle id `com.superlogical.rex.server`，`LSUIElement=true`）被复制到 `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/<build>/Rex Server.app`；`Versions/Current` 为**目录**（非 symlink）。`Info.plist` 键：`RexServerBundleIdentifier`、`RexServerName`。
- **GUI 退出不影响 Server（实证）**：Server 日志
  ```
  09:03:18 INFO Rex server ready endpoint=unix:///…/rex/server.sock instance_id=2977b98a-…
  09:03:18 INFO control opened …
  10:12:20 INFO control closed … duration=1h9m2.5s
  10:12:20 INFO data connection lost, waiting for resume … protocol=rex.data.terminal.v1
  10:12:20 INFO control connection lost, keeping client for reconnect
  10:12:21 INFO control opened …      ← GUI 重启后重新连接，Server 未重启
  ```
  `rex server status --json` → `"pid":1356,"started_at":"2026-11-30T01:03:18Z"`，而 GUI 进程 `lstart` 为 10:12:20。
- 历史上 8 次 "Rex server stopped" 均紧随 GUI 控制连接关闭 15–70 秒后，且 `from_build` 逐次变化（`0.0.1793645657` → `preview.20` → `preview.25`）→ **推断**：这些重启是 **App 升级后更换 Server 版本**（Mac 设置 "Compatibility" / 动作 `client.server.restart` "Restart Server… Stops the local Rex server and starts it again"），不是常规退出行为。GUI 内有 `RexMacOS.RexLocalServer.ProcessManager/ProcessModel/AutomaticRestartPolicy/CLIExecutor`（Swift 符号）。

### 2.4 IPC 端点与协议（已验证）

- 监听：`lsof -a -p 1356 -U` → `~/Library/Application Support/rex/server.sock`（`srw-------`，0600），Server 在其上有 1 个监听 + 多个已接受连接；GUI（PID 21966）持有 ~8 条指向同一 socket 的 Unix 连接（控制流 + 每个终端一条数据流）。**无任何 TCP/UDP 监听**（`lsof -i` 为空）。
- 身份：`principal = {kind:"peer", transport:"unix", display:"uid 501", uid, gid, pid}`（对端凭证），`admission: "peer_credentials"`。
- 传输：HTTP + WebSocket。日志中 `GET /api/control → 101`（子协议 `rex.control.v1`，"control subprotocol rex.control.v1 is required"）、`GET /api/data → 101`（子协议 `rex.data.terminal.v1` / `rex.data.bytes.v1`）、`GET /api/help`、`GET /llms.txt`。控制帧为 JSON（"control hello must be the first client frame"、"encoding API request body"、"decoding control frame"）；数据流使用 CBOR（`github.com/fxamacker/cbor/v2`）与 zstd（`klauspost/compress`）—— **推断**：数据流帧用 CBOR 编码、scrollback 用 zstd 压缩（`mux.WithScrollbackCompression`、`parzlib`）。
- Server 关键依赖（`strings` + Go 包路径，已验证）：`go1.27.4`；`tailscale.com/tsnet`（内置 Tailscale）、`github.com/coder/websocket`、`github.com/yuin/gopher-lua`（Lua 5.1）、`github.com/mattn/go-sqlite3`、`github.com/spf13/cobra`、`github.com/google/jsonschema-go`、`github.com/xo/terminfo`、`github.com/charmbracelet/x/ansi|x/term|x/termios`、**`go.mitchellh.com/libghostty`（654 个符号：`Terminal.ActiveScreen`、`Formatter.Format/SetTrim/SetUnwrap/SetEmit`、`GridRef.Cell/Row/HyperlinkURI`、`KeyEncoder`、Kitty graphics）**。
- 内部包（已验证）：`internal/{server,session,netapi/control,server/http,server/lifecycle,server/persist,snapshot,launchd,overlay,undoredo,procinfo,hosts,home,sshtunnel,sshhelper,openssh,blockplugin,keepalive,backlog}`、`blocks/terminal/internal/{mux,term,resumestore,resumemark,savedstate,sealfile,proctree,procinfo…,kittyapc,kittymedium,portscan,portwatch,transfer,dataspool,poller,locale,termenv}`、`blocks/{filesystem,tunnel,onboarding}`、`sdk/{apiclient,apitypes,block,blockexec,blockremote,blockserver}`、`internal/agentharness/known/{claude,claude_resume,codex,opencode,pi}`、`internal/rexskill`、`internal/programresume/{relay,encode}`。

### 2.5 客户端如何渲染（已验证 + 推断）

- **Server 持有 PTY，并在 Server 内为每个终端运行一个 headless libghostty 模拟器**（`term.(*Terminal).newEmulator/installEmulator`、`Screen.IsAlternate`、`ClearScreenBuffer`、`libghostty: unknown key name`），用于：`format`/`capture`（text/HTML/VT 输出，`Formatter`）、`modes`、`process`、OSC 解析（7501/7577/133/7/9;4/52/9/777）、Kitty graphics 中转（`kittyapc`/`kittymedium`）。
- **Server 同时保留原始 PTY 字节流的压缩 scrollback 环（≈64 MiB）**，并以 `rex.data.terminal.v1` 数据流**转发字节**给客户端；`mux` 有 `chunkQueue`/`outputChunk.Encode`/`fanoutChunkLocked`/`WithMaxClientBacklogBytes`/`WithStalledClientTimeout`/`WithIdleSuspend`/`WithReaderParking`/`resizeAPC`/`themeAPC`/`resetMutation`/`suspendedSnapshot`/`resumeFromSnapshotLocked`/`compressPass`。日志实证："data connection lost, waiting for resume"、"a terminal stream ends because its backlog overflowed while no client was attached"。
- **客户端 Rex.app 内嵌 libghostty（Swift 包 `swift-ghostty`，`GhosttyRender` + Metal `default.metallib`/`Shaders.msl`、`TextSymbols-*.ttf`/`SymbolsNerdFont`）做真正的终端渲染**；二进制中有 `GhosttyKit`/`libghostty` 及 GhosttyKit API 定义 JSON，含 Rex 自定义扩展 `PROGRAM_STATUS`（`GhosttyTerminalProgramStatusFn` 回调、action enum `PROGRAM_STATUS`、`osc_program_status`、feature-detect 回复 `]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth`）→ **推断**：Superlogical 维护了 libghostty 的 fork，客户端与服务端各自解析 OSC 7501。
- **推断**：客户端 attach 时 Server 从 scrollback 起点（或近端）回放字节，客户端模拟器重建屏幕与历史（文档："restores all your sessions as-is with full history"）。

### 2.6 "Rex apps" / "connected Rex apps" 的含义（已验证）

- **client** = 任何连接到 Server 的程序（Rex.app、Rex iOS、`rex` CLI）。`rex client ls --json` 返回 `client_id / info{kind:"app"|"cli", platform, name, version, label} / principal / connected_at / connection_state / session_ids`。
- **Client actions**（`pane.split`、`session.select`、`client.font.increase`…）由 App 执行：`rex -C <client> do <action>` → `client.perform` → Server 发 `client_perform_requested` 事件 → App 执行并 `client.reply`。需 App 开启 **Remote Control**（设置 General > Client Info > Remote Control，默认关）。
- 同一 Server 可被多个客户端（Mac + iPhone）同时 attach；block 有 **owner** 概念（`session.own_block`/`disown_block`，owner 决定终端尺寸等；`block_owner_changed` 事件）。`Info.plist` 有 `NSUserActivityTypes: com.superlogical.rex.handoff.pane`（Handoff）。Server 还能让 App 提问（`rex.ui.input/pick` → `client_prompt_requested`）。
- 每台设备有 `host-id`；"home" 概念（`rex home`）同步 hosts 列表。

---

## 3. 会话持久化机制

### 3.1 本地（App 关闭后继续运行）—— 已验证

- **机制**：PTY 属于 launchd 托管的 Server 进程（PPID 1），与 GUI 生命周期解耦。GUI 关闭只断开 WebSocket；Server 保留 session/window/block、scrollback、进程。GUI 重开后 `session.bootstrap`（一次调用完成：收事件 + 列 session + attach + 预发 data ticket）→ `data.connect` 重连数据流。
- 客户端断线后 Server **保留 client 60 秒**以便重连（文档 `client.list`；日志 "keeping client for reconnect"）。
- Server 空闲时 **暂停 PTY 读取并落盘快照**（`WithIdleSuspend`、`suspendedSnapshot`、`dataspool`、"mux: suspended terminal has no snapshot"、"sealing terminal snapshot failed after the emulator was released, the terminal will resume empty"）→ **推断**：长时间无人 attach 的终端其 scrollback 被封存到 `~/Library/Application Support/rex/terminal/<pid>-<hash>/<block>.snap`（文件头 `REXSEAL`，`sealfile` 包：按进程密钥封装），重新 attach 时读回。

### 3.2 Server 重启 / 崩溃后的恢复 —— 已验证

- **持久化存储**：`~/Library/Application Support/rex/servers/<server-id>/snapshot/snapshot.db`（**SQLite，WAL 模式**，`-shm`/`-wal`）。表结构（副本 `snapcopy/`）：
  - `meta(key,value)`：`reader_version=1, written_at, clean_shutdown=0/1, host_id, server_build, run_count`
  - `sessions(id, position, label, label_is_default, revision, active_window_id, layout TEXT)`：`layout` 为 `session.view` 形态的 JSON（`windows[].tiled.root` 二叉 split 树、`blocks[].options{cwd, size{columns,rows,cell_*_px}, theme{palette…}, path_prepend}`）。
  - `blocks(id, session_id, creator_name, flavor, label, host_id, placement, options BLOB, options_cipher, state_gen, state_written_at)`。
  - 每个 block 另有 `snapshot/blocks/<block-id>/state.json`：`{"version":1,"pwd":"file://host/path","process_cwd":"…","size":{"cols":101,"rows":34}}`。
- **恢复流程**（日志实证）：`restored saved sessions component=persist sessions=2 … clean_shutdown=true` → `starting restored blocks blocks=9 workers=8` → `terminal: not replaying creation options on restore dropped=[path_prepend]` → `terminal TERM decided term=xterm-256color reason="the xterm-rex entry is not installed on this host"` → `started restored blocks blocks=9 fresh_blocks=0`。
- **程序恢复三选一**（文档 `session-restore.md`）：① 程序支持 OSC 7577 → 重跑其上报命令；② 匹配 `detect` 规则（看前台进程命令行）→ 重跑；③ 否则在该 pane 原 cwd 开一个 shell。失败一次不再重试（`already_tried`）；root/SYSTEM 下禁用。
- 内置 trust 规则：`claude --resume <uuid>`（44 kept/12 dropped flags）、`codex resume <uuid>`、`copilot`、`crush`、`gemini`、`opencode --session <id>`、`pi --session <uuid>`；可用 `rex.set("resume.trust.<x>", …)` 调整，`rex config check` 列出。
- `rex server run --restore=false` 不恢复也不保存；`rex server stop --discard` 删除快照；`--state-dir DIR` 改路径。崩溃安全：**每条 record 与删除都即时落盘**（OSC 7577 规范 "A terminal that saves records SHOULD save each record, and each removal, when it happens"）。
- **推断**：`options_cipher` 列存在 + `sealfile`（REXSEAL 头）说明部分状态（resume command 等可能含密钥）已做封装加密；但文档仍称 "We plan to encrypt these files in the future"。

### 3.3 远程 / SSH 主机的持久化 —— 已验证

- **不是 tmux**。模型：远程主机上运行**同一个 Rex Server**（Linux/FreeBSD/Windows 版），本地客户端连过去。文档 `remote-access.md`：Server 默认只听 Unix socket；远程接入方式 = **SSH（推荐）** / 内置 Tailscale（tsnet）/ Tailscale Serve / tailnet 地址 / 明文 HTTP（`--allow-anonymous`）。
- `ssh://[USER@]HOST[:PORT][/SOCKET]`：客户端用系统 `ssh`，找到（或自动启动，除非 `REX_AUTOSTART=0`）SSH 用户的 personal server。**注意**：Linux personal server 随登出而消失（"your personal server's socket goes away when you log out which will kill all your running sessions"，需 `loginctl enable-linger` 或 `rex server install`）；`rex server install ssh://host` 可一键在远程装 Rex 并加入 hosts。
- **本机实证**：`hosts-endpoints.json` 记录 `"ssh://<user>@<remote-host>": "/run/user/1001/rex/server.sock"`；GUI 子进程 `rex __internal ssh-tunnel ssh://<user>@<remote-host>` → `ssh -N -T … -L "<本地 unix socket> <远程 unix socket>"`（**Unix-domain socket 转发**，`StreamLocalBindMask=0177`），本地 socket 在 `~/Library/Application Support/rex/ssh/<hash>.sock`，另有 `askpass-<pid>.sock` 供 SSH 提问回传到 GUI。hosts 列表存于 `overlay/hosts/everywhere.json`（`{label, endpoints[], icon, id}`）。
- 结论：**远程会话的持久化 = 远程 Rex Server 的持久化**（与本地同机制：systemd user unit / linger / socket activation；升级会重启 server 但恢复 session）。
- tmux/zellij 相关：Rex 自身不依赖；仅在 Onboarding/Migrate 中提供"从 ghostty/tmux/zellij 迁移"（`client.onboarding` 关键字、`RexApp_RexMigrate.bundle`）。

### 3.4 Scrollback 处理 —— 已验证（文档）+ 推断（实现）

- 每 terminal ≈ **64 MiB** scrollback（约 10 万行@80 列），超限丢最旧；全屏程序（alt screen）无 scrollback，`rex capture` 只返回当前屏。
- `rex capture --format text|html|vt`、`--trim`、`--unwrap`；`format` 方法支持分页 `max_bytes` + `blob_read`。
- 推断实现：Server `mux` 维护压缩 chunk 队列（zstd），客户端 attach 时回放；`WithMaxClientBacklogBytes` 限制落后客户端积压，落后过多断开其数据流（"backlog overflowed"）。`window move --to` / `session.transfer_window` 可把带 scrollback 的 tab 移到另一 session。

---

## 4. CLI 命令面与协议

### 4.1 命令清单（`rex --help` 实测 + `reference/cli.md`，已验证）

- 命令组：`new` `ls|list` `run` `split` `do` `send` `send-key` `capture` `kill` `open` `cp` `forward{new,open,share,ls,close}` `focus` `zoom` `move` `swap` `resize` `session{new,ls,inspect,rename,move,kill}` `window{new,ls,inspect,focus,rename,move,close}` `block{new,ls,inspect,focus,types,send,send-key,capture,zoom,move,swap,stream,call,rename,close}` `client{ls,inspect}` `events` `wait` `api{call,list,describe}` `actions` `server{run,start,status,logs,tailscale{on,off,logout,login,rename,pair},stop,install,uninstall}` `config{check,reload}` `keymap` `login-server` `home{,set,unset}` `hosts{,list,add,edit,remove,check}` `whoami` `completion{bash,zsh,fish,powershell,nu}` `terminfo{status,setup,remove,show,host{install,forget,ls}}` `skill{status,setup,remove,show}` `version`；隐藏 `__internal {skill, ssh-tunnel, dial-stdio, tcc-preflight}`。
- 全局 flag：`--autostart`、`-C/--client`、`-S/--server`、`--timeout`、`-v`。目标选择 `-s/-w/-b/-C/-S`；环境 `REX_BLOCK`、`REX_SERVER`、`REX_CLIENT`、`REX_BIN_DIR`、`REX_SESSION`、`REX_AUTOSTART`、`REX_RUNTIME_DIR`、`REX_CONFIG`、`REX_HOME`、`REX_TERM`、`OSC7577_TOKEN`。退出码 0/1/2/3/4/130。
- 终端内环境实测：`TERM_PROGRAM=rex`、`TERM_PROGRAM_VERSION`、`TERM=xterm-256color`、`PATH` 前置 `REX_BIN_DIR`。

### 4.2 Server API（`rex api list -q` 实测 102 个方法，已验证）

- 控制类：`block.{close,event,method}`、`block_creator.list`、`client.{action,inspect,key,keymap,list,perform,reply,set_label,set_script,undo_close}`、`data.connect`、`focus_history.reverse`、`help.all`、`hosts.{list,put,remove}`、`server.{apple.grant_file_access,apple.privacy_status,config_reload,status,stop,tailscale.*,version,whoami}`、`session.{attach,attach_all,bootstrap,close_layer,close_window,create,describe_block,destroy,detach,detach_block,disown_block,float_block,focus_*,help,list,list_blocks,list_clients,lower_layer,move,move_block,move_window,new_block,new_layer,new_split,new_window,own_block,raise_layer,resize_layer,resize_pane,set_block_label,set_label,set_layer_state,set_window_label,swap_blocks,transfer_window,view,zoom_block}`、`target.{complete,resolve}`。
- Terminal block 方法（20）：`blob_read, clear, clipboard_read, download_begin, format, input_mode, list_dir, modes, ports, process, program_resume_records, program_status, pwd, reset, resize, set_theme, size, title, upload_begin, write`。
- Terminal block 事件（15）：`bell, child_exited, clipboard_written, desktop_notification, ports_changed, process_changed, program_resume_changed, program_status_changed, program_status_removed, progress_report, pwd_changed, selection_copied, size_changed, title_changed, url_clicked`。
- 其他 creator：`com.superlogical.fs.{download_begin,upload_begin}`、`com.superlogical.onboarding.{set_step,state}`、`com.superlogical.tunnel.info`。
- 自描述：`rex api describe <m>` 输出 JSON Schema（input/output/required/`additionalProperties:false`）+ 示例；`--json` 得完整 help 文档；HTTP `GET /api/help`、`/llms.txt`。API 有 **revision**（本机 24）并内嵌修订历史（`apihistory/r0000_first.go … r0021_tiled_zoom.go`）。

### 4.3 实测 JSON 结构示例（已验证，敏感字段已脱敏）

`rex ls --json`：
```json
{"sessions":[{"session_id":"session:01a1aa41-…","label":"humming-thicket"},{"session_id":"session:01a22a38-…","label":"treemux"}]}
```
`rex session inspect <label> --json`（结构）：`{revision, session_id, label, active_window_id, windows:[{window_id, label, focused_block_id, layers:[{layer_id, kind:"tiled", bounds, layout:{rect, split:{split_id, direction, ratio, before:{block_id|split}, after:{…}}}, blocks:[{block_id, label, creator_name, flavor, host_id, owner}]}], clients:[{client_id, principal:{kind,transport,display,uid,gid,pid}, info:{kind,platform,name,version,label}, connected_at, connection_state}]}`。
`rex block inspect <id> --json`：`{session_id, block:{block_id,label,creator_name,flavor,host_id,placement:"placed",window_id,owner}, api:{events:{…schema}, methods:{…schema}}}`。
`rex block call <id> process`（脱敏）：`{last_exit:null, child:{pid,user,name:"login"}, foreground:{pid:36743,user_id:501,name:"node",argv0:"pi",path,invoked_path,cwd}, ancestors:[{pid,name:"zsh",argv0:"-zsh"},{name:"login"}], home}`。
`rex block call <id> program_status`：`{"records":[{"state":"working","app":"pi","effective_app":"pi","updated_at":"…","owner":{"pid":36743,"name":"node"}}]}`。
`rex block call <id> program_resume_records`：`{"records":[{"owner":{"pid":36743,"name":"node"},"program":"pi","cwd":"…","reported_at":"…","chosen":true,"untrusted_reason":"no_rule","command":["<pi>","--session","<uuid>"]}]}`（本机 Server 为 preview.25，尚无内置 `pi` 规则 → `no_rule`；日志同样有 "program resume record set/not trusted program=pi reason=no_rule"）。
`rex server status --json`：`{endpoint, pid, instance_id, host_id, started_at, rex_version, api_revision:24, exit_empty:false, session_count, log_path, tailscale:{state:"disabled"}, listeners:[{endpoint, addresses, transport:"unix", admission:"peer_credentials", primary:true}], you:{kind:"peer",transport:"unix",display:"uid 501",uid,gid,pid}}`。
`rex capture -b <id> --trim`（纯文本屏幕）、`format {"format":"vt"}`（含 SGR/RGB 的转义序列，`{"content":"…"}`）。
事件流：`rex events [-s SESSION] --json` 每行一个对象，形态 `{"type":"session_event","payload":{"session_id","event":{"type":"block_event","payload":{"block_id","creator_name","name","payload":{…}}}}}`。

### 4.4 自动化面（已验证）

- **Lua**：`init.lua`（server 读；`rex.bind/unbind/mode/action/set/host`）；`rex do script.lua` / `-e` / stdin；`rex.on(event, fn)`、`rex.wait`、`rex.sleep`、`rex.after/every`、`rex.exec`、`rex.session.<method>`、`rex.block.call`、`rex.call`、`rex.invoke`、`rex.client.queue`、`rex.server(label)`、`rex.ui.input/pick`。
- **Skill/Hook**：`rex skill setup` 向 Claude Code（`~/.claude/skills/rex` + `~/.claude/settings.json` hook）、Codex（`~/.agents/skills/rex` + `~/.codex/hooks.json`）、OpenCode/Pi（仅 skill）安装；`--session-naming` 让 agent 自动命名 session。本机 `rex skill status`：Claude skill current/hook missing；Codex current/current；OpenCode、Pi skill current（hook unsupported）。

---

## 5. AI / agent 识别、通知、图标

### 5.1 识别机制（已验证）

1. **进程级（Server 侧，无需程序配合）**：`procinfo`/`proctree` 读取每个 PTY 的前台进程（`pid, name, path, invoked_path, argv0, cwd, ancestors`），发 `terminal.process_changed`；用于 tab 标题（"Prefer Generated Titles"）、**图标映射**、`detect` 恢复规则、`rex forward open` 端口发现（`portscan/portwatch`）。
2. **协议级 OSC 7501 Program Status**（程序自报）：`ESC ] 7501 ; state=working|done|blocked|error|idle|clear [:kind=permission|question|auth][:progress=0-100][:app=<id>][:id=<path>][:title=<b64>][:msg=<b64>] ESC \`。记录按 `id` 层级、每 report 整体替换、限额（4096B/256 records）、`working/blocked` 在进程退出或下一 prompt（OSC 133 A）时清除，`done/error` 存活至用户查看。Server 发 `program_status_changed/removed`，Lua 可 `rex.on("terminal.program_status_changed")`；`program_status` 方法可查询。feature detect：`OSC 7501;?` → `? : states=… : kinds=…`。terminfo `xterm-rex` 含 `Pst=\E]7501;%p1%s\E\\`。
3. **协议级 OSC 7577 Program Resume**（程序自报恢复命令）：`pid/time/argv(b64,…)/cwd/need/clear` + `mac=SHA256(body+":"+token)`，token 来自终端给首进程的 `OSC7577_TOKEN` 环境变量（22–64 随机字符，每 terminal 独立，不得转发到 ssh/容器/沙箱）。Server 校验 mac/time(±60s)/pid 后存 record，并用 **trust 规则**二次裁决（`no_rule/dir_not_allowed/flag_not_listed/…`）。Claude Code 通过 Rex 安装的 hook 上报 `claude --resume <uuid>`；Pi ≥1.6.1 自报（本机实证）。
4. **OSC 9;4** 进度、**OSC 9/777** 桌面通知、**OSC 52** 剪贴板、**OSC 7/133**（cwd/prompt，由 shell 集成发出）均被 Server 解析为事件。

### 5.2 图标（已验证）

- `Rex.app/Contents/Resources/SuperBlockIcons_SuperBlockIcons.bundle/Contents/Resources/Assets.car`（`assetutil --info`：857 条目、183 个名字）：`block-glyph-<program>`，含 **claude, codex, opencode, gemini, copilot, cursor, crush, goose, grok, devin, kimi, kiro, junie, mistral, ollama, pi, droid, antigravity, openclaw, cua, hermes, mastra, tessl, amp?（无）, aider?（无）, hugging-face, llama-cpp, e2b, daytona, modal, …** 以及 shells（zsh/bash/fish/nushell）、编辑器（neovim/vim/emacs/micro/nano/hx/kakoune/zed-delta/sublime/xcode）、语言/工具（go/rust/python/node/bun/deno?/docker/podman/kubectl/…）。
- 映射表内嵌在 Rex 二进制字符串中（进程名 → glyph，例如 `claude code`/`claude-code`/`cursor-agent`/`mastracode`/`Vibe CLI`/`python3.13`/`lazygit`…）。Swift 类型：`SuperBlockIcons.BlockIconCatalog/BlockIconResolver/BlockIconDefinition/BlockIconCommandIndex/BlockIconPackageEditor/BlockIconConfiguration`（**推断**：支持自定义图标包/命令索引）。Tab 上显示 0–5 个 pane 图标（设置 "Tab Icon Count"），彩色/单色可选。

### 5.3 通知与"注意力"UI（已验证，文档 + 二进制符号）

- Program Activity 设置：tab 指示（working 点、进度饼、needs-attention 点与消息）、**系统通知**（Rex 在后台时程序上报状态即发 macOS 通知，点击跳到该 tab）、**Dock 角标**（需关注 tab 数；`RexDockTile.docktileplugin`）、**声音**（blocked/error/done 各自音量），可按 working/blocked/error/done 四种状态分别配置。侧栏 "Activity" 视图（按 session 或按优先级分组），`pane.view_activity` "View Activity…"，`client.tab.unread` "Mark as Unread"，`client.tab.mute`。
- 传统终端通知：OSC 9/777 → `RexUserNotificationRouter`/`UNUserNotificationCenter`（设置 "Terminal notifications"）。
- Lua 示例：`rex.on("terminal.bell")` + `osascript display notification`。
- 未发现：**基于屏幕内容/输出模式的 agent 启发式识别**（Rex 明确放弃此路：文档 "Tools that show many programs at once fall back to heuristics such as parsing window titles or matching screen contents … With this protocol the program that knows its state reports it"）。

---

## 6. 对 treemux（Swift + libghostty，PTY 在 GUI 进程）的借鉴

### 可直接借鉴（思路/协议层）
1. **OSC 7501 Program Status Protocol**（公开、通用、无 Superlogical 专有内容）：在 libghostty 的 VT 解析层（或 GhosttyKit 之上）拦截 `OSC 7501`，维护 per-terminal record 树，驱动 tab 图标/角标/系统通知/声音。Pi 已原生上报（本机实证），Claude Code/Codex 可通过安装 hook/包装脚本上报。可直接复用其 state/kind/progress/app/msg 语义与限额、以及 “done/error 存活、working/blocked 随 prompt/退出清除” 的生命周期规则。
2. **OSC 7577 Program Resume Protocol**：即便不做后台常驻，也可用于“App 重启后恢复 Claude Code/Codex 会话”：给每个 PTY 首进程注入 `OSC7577_TOKEN`，解析并校验 report，保存 record（含 cwd、size），重启时在 **用户信任规则** 下重跑 `claude --resume <uuid>` 等。其 trust 规则模型（命令白名单 + flag keep/drop/refuse + dir 限制 + `except` 子命令 + 防 `npx <any>`）非常值得照抄。
3. **进程树识别前台程序**（macOS：`proc_pidinfo`/`KERN_PROCARGS2`，Rex 用 `procinfo.ReadInvocation/ReadJobControl`）→ 用于 tab 标题、按程序名图标、`detect` 规则。Rex 的图标目录证明“按程序名”而非“按内容启发式”是可行且可维护的路线。
4. **CLI/Server API 设计**：自描述 JSON Schema API（`api list/describe/call`）、带 `seq` 的事件流、`session.view` + `revision` 的快照/增量模型、`undoable` 关闭（1 分钟内可撤销）、`REX_BLOCK/REX_SERVER` 环境上下文 —— 对 treemux 若要加 CLI/agent 自动化可直接参考。
5. **会话状态持久化格式**：SQLite（sessions/layout JSON/blocks/options）+ per-block `state.json`（pwd/size）+ `clean_shutdown` 标记 + `host_id`/`machine-owner`（NFS 共享 home 下按机器 ID 分目录）—— 简单、可移植。

### 不可直接照搬 / 需架构性改动
1. **“关闭 App 后终端继续运行”的根本前提是 PTY 属于一个不随 GUI 退出的进程**。treemux 目前 PTY 在 GUI 进程内，要实现同等能力必须二选一：(a) 拆出 **独立的 Swift helper（XPC/launchd LaunchAgent）持有 PTY**，GUI 通过 Unix socket（WebSocket/XPC）attach/detach（Rex 路线）；(b) 保持单进程，只做 **“重启后恢复”**（OSC 7577 + cwd/布局恢复），不承诺“后台运行”。(a) 需要 SA/helpers 签名、权限（TCC 归属变为 helper）、升降级与兼容性管理（Rex 为此做了 "Compatibility"/"Restart Server"/API revision 协商）。
2. **Rex 的渲染分工（Server 回放原始字节 + 客户端模拟器）** 意味着服务端也要有一套 VT 状态机（Rex 为此在 Go 里嵌了 libghostty）用于 `capture/format/modes`；treemux 若走 helper 路线，可考虑 **helper 只转发字节**，`capture` 由 GUI 侧模拟器完成，或用 Swift 复用 libghostty 的 headless surface（GhosttyKit 支持 `ghostty_surface_new` 无窗口）。
3. Rex 的 **Go 技术栈**（gopher-lua、cobra、tsnet、sqlite、coder/websocket）与 treemux 的 Swift 栈不同；SwiftNIO（Rex.app 自带 `swift-nio_NIOPosix.bundle`）+ SQLite.swift + WebSocket 可对应实现。
4. **远程持久化 = 远程 Rex Server**：treemux 若不想维护 Linux 守护进程，可退而求其次用 **tmux/zellij 作为远程会话保持层**（Rex 文档明确把这列为"nested terminal"权宜方案），但这与 Rex 的"原生 server"体验（agent 感知、capture、resume）不等价。
5. Rex 的 **安全模型**（Unix socket peer credentials、无鉴权 HTTP 需 `--allow-anonymous`、token 防 `cat`/ssh 远端注入 resume 命令）是其多客户端/远程设计的基础，treemux 单机版可简化但 OSC 7577 的 token 校验不应省略。

---

## 7. 未解决问题清单

1. **`rex.data.terminal.v1` 数据流帧格式**（HELLO 字段、是否从 scrollback 起点全量回放、CBOR 结构、resize/theme APC 的具体编码）未公开；文档只描述 `data.connect` ticket 与 subprotocol。需抓包或反汇编才能确定。
2. **`REXSEAL` 封装文件**（`terminal/<pid>-<hash>/*.snap`）的明文结构、密钥生命周期（是否随进程/随 host-id）、与 `sealfile.Key` 的关系未确认；`blocks.options_cipher` 列在本机均为空，何时启用未知。
3. **GUI 退出时是否在某些情况下主动停止 Server**：日志中 8 次 "Rex server stopped" 都紧随 GUI 断开 15–70 s，均伴随 Server 版本升级；当前这次未重启。`AutomaticRestartPolicy` 的具体策略（是否“最后一个 App 退出后 N 秒停 server”）未确认——`exit_empty=false` 表明 Server 自身不会因空闲退出。
4. **launchd plist 为何不在磁盘上**：已验证文件不存在、job 仍在 launchd 中；"写临时 plist → bootstrap → 删除"为推断。注销/重启后 Server 是否由 App 自动重建 job（`ProcessManager`）未实测。
5. **客户端与 libghostty fork 的关系**：`swift-ghostty` + GhosttyKit `PROGRAM_STATUS` 扩展已验证存在；fork 是否开源、Rex 客户端是否同时用 Ghostty 的 `ghostty_surface_*` 做本地模拟（而非自写）—— 高度可能但未读源码。
6. **Server 内 headless libghostty 与 `charmbracelet/x/ansi` 的分工**（谁解析 OSC 7501/7577、谁做 `format`）未精确定位。
7. **"Block Plugins"（`--block-dir` 可执行插件、`blockexec/blockremote/blockserver`）与 "Resources and Limits"** 文档页未发布，仅有侧栏占位。
8. 本机 Server 为 preview.25（API rev 24），文档描述的较新特性（`session.bootstrap` 预发 data ticket、`event_dropped`、`focus_history`、`undo_close`、`modes`、`ports_changed`）在当前运行版本上不一定可用；`rex version` 对 2181 与 2147 两个二进制均报 preview.25，而 Rex.app Info.plist 自称 preview.37 —— App 版本号与 Server 版本号是两套。
9. 未验证 iOS 客户端、Tailscale 路径、Linux personal server 在登出时的 socket 行为（仅文档）。

---

## 附录：证据索引（`/tmp/research/rex/`）

- `llms-full.txt`（全部文档）、`docs.md`、`installation.md|html`、`search.json`、`llms.txt`
- `server.strings`（Server 二进制字符串：Go 包路径、launchd、协议、API 修订）、`rex.strings`（GUI：图标映射、GhosttyKit API JSON、通知/活动类型）
- `api-list.txt`（102 个方法）、`block-inspect.json`（terminal block 的 15 事件/20 方法 schema）、`actions.json`
- `snapcopy/snapshot.db*`（SQLite 快照副本）、`skill-guide.md`（`rex __internal skill` 输出）
- 关键只读命令：`ps -axo pid,ppid,lstart,command`；`launchctl print gui/501/com.superlogical.rex.server.<id>`；`lsof -a -p <pid> -U`；`otool -L`；`assetutil --info`；`rex server status|ls|session inspect|block inspect|block call process|program_status|program_resume_records|capture|api list -q|skill status|whoami --json`。