# t3code（T3 Code, pingdotgg/t3code）调研报告：会话持久化 + AI CLI 感知

> 调研方式：`gh api repos/pingdotgg/t3code` 取元数据；`git clone --depth 1 --filter=blob:none` 到 `/tmp/research/t3code/repo`（HEAD `a6c4d640`，2026-11-29 18:18 PST，33846 个文件，657 MB）。所有"已验证"结论均给出仓库内路径 + 行号（基于该 HEAD）。标"推断"的为基于代码的合理推断，未在源码中直接证实。

---

## 0. 一句话结论（先看这个）

T3 Code **不是**"识别终端里正在跑哪个 agent CLI"型产品，而是**反过来的**：它自己通过 SDK / 结构化协议（Claude Agent SDK、Codex app-server、ACP、各家 SDK）**直接驱动** Claude Code / Codex / opencode 等，所以 agent 状态（working / waiting approval / done）是从协议事件里得到的，**不做屏幕文本启发式、不做 shell integration（OSC 133/633/7/1337 一个都没有）、不装 hook 到 Claude/Codex 配置里**。终端只是每个 thread 的附属功能，"感知"仅限 **进程树轮询（`ps -eo pid=,ppid=,comm=`）→ 显示正在运行的子进程名 + 一个脉冲小图标**，没有 per-tool 图标映射。

会话持久化是 **client/server 架构的自然结果**：PTY 全部归 `apps/server`（Node.js + node-pty）进程所有；桌面端是 Electron，把 server 当子进程 spawn（`ELECTRON_RUN_AS_NODE=1`）。**Cmd-Q 退出桌面 app 会 SIGTERM 子 server，PTY 随之死亡**；真正"关掉窗口还在跑"要靠 `t3 service install` 装成 launchd LaunchAgent / systemd user unit / 计划任务的后台服务，然后用桌面 app / web / 手机当客户端连上去。远程 SSH 走 **"warpify 式"远程自举**：在远端 `~/.t3/runtime/versions/<ver>/` 下载自包含 tarball，`nohup` 起一个 `t3 serve --host 127.0.0.1 --port <p>`，本地 `ssh -L` 转发；**桌面端断开时如果该 server 是它拉起的，会把它 kill 掉**（除非远端本来就跑着 server）。

---

## 1. 仓库概况（已验证，来源：GitHub API + 仓库文件）

| 项 | 值 |
|---|---|
| 仓库 | `pingdotgg/t3code`（org：pingdotgg），homepage https://t3.codes |
| 描述 | "The best way to control Claude Code, Codex and more from any computer or phone" |
| Stars / Forks / Open issues | 84,013 / 14,748 / 4,049（2026-11-30 抓取） |
| 创建 / 最近 push | 2026-02-08 / 2026-11-30 |
| 默认分支 | `main` |
| 主语言 | TypeScript（GitHub 标注）；另有 Swift（iOS）、Kotlin（Android）、Zig/Rust（native） |
| License | **MIT，但仅限源代码**；"T3 Code" 名称/logo/图标是商标，fork 必须换品牌（`README.md` "Trademarks and forks"、`TRADEMARK.md`） |
| 提交数 | ~15,129（API 分页 `page=15129`，`per_page=1`） |
| 发版节奏 | 当前 `apps/server/package.json` version `0.1.13`；nightly `0.1.14-nightly.2026113x`，约每天 2 个（`gh api .../releases`） |
| 贡献者 | API 首页返回 30+（未翻页） |
| 规模 | 非 test 代码：server ≈350k 行、web ≈379k、packages ≈386k、mobile ≈209k、desktop ≈50k（TS/TSX/Swift/Kt）；test 文件 2331 个 → **明显是生产级代码**（大量 Effect 类型、回放 fixture 测试、可观测性） |

**Monorepo 结构（`pnpm-workspace.yaml` L1-7）**：

```
apps/
  server      Node.js(Bun/Node) 服务端：PTY、providers、orchestration、Git、SQLite 状态、HTTP+WS RPC、CLI(t3)
  web         React 19 UI（桌面 renderer 和 web 共用），含 libghostty-vt WASM 终端渲染
  desktop     Electron 44 壳：spawn 本地 server、SSH 环境、更新、托盘/徽标等
  mobile      Expo/React Native：iOS 用 GhosttyKit.xcframework（fork），Android 用 libghostty-vt(JNI)
  marketing   官网
packages/
  contracts   Effect Schema 定义的 wire 协议（RPC、terminal、orchestrationV2 …）
  client-runtime  web/desktop/mobile 共用的连接管理与状态
  provider-*  claude/codex 在 apps/server 内；cursor/grok/kiro/muse/opencode/pi/fx/acp 各一个包
  source-control-* / issue-tracker-* / ssh / tailscale / secret-provider-*
native/
  libghostty-vt   上游 libghostty-vt 的 pin（VERSION 3ff6d08f…）+ C 头
  resource-monitor / *-snap-shot / apple-speech / browser-secret
infra/relay   T3 Connect relay（Cloudflare Worker，开源）
```

**开源范围**：server/desktop/web/mobile/relay 全部在仓库内；**T3 Chat（付费账号/配额）与 Clerk 身份是外部服务**（`docs/internals/06_t3-connect.md` L55-59）。

---

## 2. 技术栈与进程/架构

### 2.1 技术栈（已验证）

- **语言/框架**：TypeScript + [Effect](https://effect.website) 4.1.6（`pnpm-workspace.yaml` catalog），React 19.3，Electron 44.10.1（`apps/desktop/package.json`），Expo/RN（mobile）。
- **PTY**：`node-pty` 1.2.0-beta.15（`apps/server/package.json` dependencies；`pnpm-workspace.yaml` overrides；带一个小 patch `patches/node-pty@1.2.0-beta.15.patch`，仅改 Windows ConPTY flush 间隔和 watch-mode 环境变量）。适配层 `apps/server/src/terminal/NodePtyAdapter.ts`。
- **终端仿真核心**：**libghostty**（和 treemux 同源）：
  - Web/Desktop renderer：`apps/web/src/terminal/ghostty/`，用上游 **`libghostty-vt` 编成 WASM**（`vendor/ghostty-vt.wasm`），Zig 0.15.2 `zig build -Demit-lib-vt -Dtarget=wasm32-freestanding -Doptimize=ReleaseSmall`（`apps/web/scripts/build-libghostty-wasm.sh` L92-101；README 明说 "It is intentionally not an xterm compatibility layer"）。Canvas 2D 渲染（`renderer.ts`）。
  - Android：同一 `libghostty-vt` 通过 JNI（`apps/mobile/modules/t3-terminal/android/.../GhosttyBridge.kt`）。
  - iOS：**GhosttyKit.xcframework 来自 Yash Singh 的 Ghostty fork**（`t3code/custom-io-ordered-feed` 分支，基于 VVTerm 的 `vvterm/custom-io-padding`），`apps/mobile/modules/t3-terminal/THIRD_PARTY_NOTICES.md` L3-10。关键：这个 fork 加了 `use_custom_io` 字段和 `ghostty_surface_set_write_callback()`，让 Ghostty surface **不持有 PTY、由外部 feed 字节**（见 §3.5）。
- **Server 运行时**：Node `^22.16 || ^23.11 || >=24.10`（`apps/server/package.json` engines），`bin: t3 -> dist/bin.mjs`；也可打成单文件可执行（`build:exe`），远程自举用的就是这种自包含 tarball。
- **Agent 驱动**：`@anthropic-ai/claude-agent-sdk`、`@cursor/sdk`、`@muse-code/sdk`、`effect-codex-app-server`（Codex app-server JSON-RPC）、`effect-acp`（ACP）。
- **状态**：SQLite `statev2.sqlite`（`apps/server/src/config.ts` L153）+ 事件日志/投影（`docs/internals/01_architecture.md` "Durable intent and side effects"）。

### 2.2 进程模型（已验证）

**是 client/server。server 单独成进程，拥有所有 PTY；客户端零 PTY。**

```
┌───────────────────────────────── 某台"环境"机器 ─────────────────────────────────┐
│  t3 server (Node, apps/server/dist/bin.mjs)                                   │
│   ├─ HTTP :3773 (默认端口 config.ts L30) + WebSocket  GET /ws (ws.ts L3927-3968)│
│   │    Effect RpcServer（@effect/rpc），升级时鉴权，按 scope 授权每个方法        │
│   ├─ TerminalManager (terminal/Manager.ts)：node-pty PTYs, 5000 行/8MiB history │
│   ├─ Providers：claude-agent-sdk / codex app-server / ACP …（stdio/JSON-RPC）    │
│   ├─ Orchestrator v2（事件溯源 + SQLite 投影 + outbox）                          │
│   └─ ~/.t3/userdata/{statev2.sqlite, settings.json, logs/terminals/*.log, ...}  │
└────────────────────────────────────────────────────────────────────────────────┘
      ▲ spawn 为子进程 (ELECTRON_RUN_AS_NODE=1, --bootstrap-fd 3)   ▲ 连接 (HTTP+WS)
┌─────┴──────────────────┐   ┌───────────────────┐   ┌──────────────┴─────────────┐
│ Electron desktop       │   │ t3 service (launchd│   │ web / 手机 / 另一台桌面     │
│ (apps/desktop)         │   │ /systemd/计划任务) │   │ (直连 / Tailscale / T3 Connect)
│ renderer = apps/web    │   │ 同一个 t3 二进制    │   │ SSH：远端再起一个 t3 server
└────────────────────────┘   └───────────────────┘   └────────────────────────────┘
```

证据：
- 架构文档：`docs/internals/01_architecture.md` L3-12（"Server (`apps/server`). Owns provider processes, terminals, Git, checkpoints, durable state"）。
- 桌面端 spawn server：`apps/desktop/src/backend/DesktopBackendConfiguration.ts` L568-594 —— `executablePath: process.execPath`（即 Electron 自己），`args: [backendEntryPath(apps/server/dist/bin.mjs), "--bootstrap-fd", "3"]`，`env.ELECTRON_RUN_AS_NODE = "1"`，bootstrap JSON 经 fd 3 传入，遥测 fd 4/5、浏览器 fd 6/7。
- 退出即停 server：`apps/desktop/src/app/DesktopApp.ts` L164-175 `stopAllPoolInstances` → `instance.stop({ timeout: BACKEND_QUIT_STOP_TIMEOUT })`（SIGTERM 后 5s 宽限再 SIGKILL，`DesktopBackendManager.ts` L48-54）；`DesktopLifecycle.ts` L284 `before-quit` 触发。macOS 上 `window-all-closed` **不**退出（L296-306，仅非 darwin 才 `app.quit`），所以"关掉所有窗口但 app 还在 Dock 里"时 server 还活着；文档 `docs/user/remote-access.md` L9 明确："closing the desktop app's last window stops its local server—use the background service for unattended access"。
- 后台服务：`t3 service install`：
  - macOS：LaunchAgent `~/Library/LaunchAgents/com.t3tools.t3code.service.plist`，`RunAtLoad`、`KeepAlive`、`ProcessType Interactive`、`ExitTimeOut 90`、`T3CODE_HOME` 环境变量（`apps/server/src/cloud/bootService.ts` L154-207，label 常量 L65；路径拼接 `serviceLauncher.ts` L213-216）。"Starts at login, stops at logout"（`docs/user/background-service.md` L42）。
  - Linux：systemd user unit `t3code.service`，`Restart=always`、`KillMode=mixed`、OOM 相关权重（`bootService.ts` L104-150）；需 linger。
  - Windows：`schtasks` 任务（`serviceLauncher.ts` L141-170）。
  - **同一 T3 home 只能有一个 server 持有**（SQLite 锁 `server-owner.sqlite`，`DesktopHomeOwner.ts` L38-60）；若后台服务已占着同一个 home，桌面 app 不是"连上去"而是**报错让你 `t3 service uninstall` 或换一个 `T3CODE_HOME` 再配对**（L94-137 的文案）。
- IPC 协议：Effect RPC over WebSocket，方法名见 `packages/contracts/src/rpc.ts` L505+（`terminal.open/attach/observe` L575-577，`subscribeTerminalMetadata` L760）；终端输出流有应用层窗口（字节预算 64 KiB / 8 chunk，`OutputProtocol.ts` L18-21）和 2 ms 合批（L150-158）。

---

## 3. 会话持久化机制

### 3.1 本地：PTY 归 server 进程，内存态 + 历史落盘（已验证）

- 会话表是 **内存 `Map`**：`TerminalManagerState { sessions: Map<string, TerminalSessionState> }`（`Manager.ts` L390-393）；key 是 `threadId + terminalId`（terminalId 由客户端选，`contracts/terminal.ts` L230 "Terminal ids are client-chosen; the server never allocates them"）。
- **server 进程退出 = PTY 全部被 kill**：TerminalManager finalizer 遍历 sessions → `runKillEscalation`（`Manager.ts` L3430-3460）。没有"server 重启后 PTY 还在"的机制；文档 `01_architecture.md` L42："Effects tied to a lost provider process are retired on recovery rather than replayed"。
- **跨"客户端断开/重连"的持久化**：客户端只是 viewer，`terminal.attach` 的 stream 断了 PTY 照跑；再 attach 时 server 推 **snapshot（history 原始字节 + cwd/pid/cols/rows/label）+ 后续 output 事件**（`OutputProtocol.ts` L239-249 溢出时走 `resync` 重新订阅拿快照）。
- **跨"server 重启"的持久化**：只有 **scrollback 文本**（原始 PTY 输出）落盘在 `~/.t3/userdata/logs/terminals/terminal_<base64url(threadId)>_<base64url(terminalId)>.log`（`config.ts` L175 `terminalLogsDir`；`Manager.ts` L2136-2160 文件名规则，超过 143 字节改用 hash），追加写、250 ms debounce（L112-113、L2440-2475）。重新打开终端时 `readHistory` 读回并 `neutralizeInheritedHistory` 处理（L1256-1294、L3480-3500）。
- **reboot 后**：PTY 没了；后台服务若已安装会随 login 启动（launchd RunAtLoad/KeepAlive），客户端重连后看到的是 thread 列表 + 历史 scrollback，终端需要重新开（移动端 `restartIfNotRunning: true`，`ThreadTerminalRouteScreen.tsx` L537）。

关键代码 1 —— 快照结构（`packages/contracts/src/terminal.ts` L338-362）：
```ts
export const TerminalSessionSnapshot = Schema.Struct({
  threadId: Schema.String.check(Schema.isNonEmpty()),
  terminalId: Schema.String.check(Schema.isNonEmpty()),
  cwd: Schema.String.check(Schema.isNonEmpty()),
  worktreePath: Schema.NullOr(TrimmedNonEmptyStringSchema),
  status: TerminalSessionStatus,            // "starting" | "running" | "exited" | "error"
  pid: Schema.NullOr(Schema.Int.check(Schema.isGreaterThan(0))),
  supportsConditionalWrites: Schema.optional(Schema.Boolean),
  history: Schema.String,                   // raw PTY bytes to replay
  historySequenceState: Schema.optional(…),  // parser state if prefix was cut mid-sequence
  exitCode: Schema.NullOr(Schema.Int),
  exitSignal: Schema.NullOr(Schema.Int),
  label: Schema.String.check(Schema.isMaxLength(128)),
  updatedAt: Schema.String,
  sequence: Schema.optional(…),
  cols: Schema.optional(TerminalColsSchema), // "The PTY grid every renderer of this terminal should draw"
  rows: Schema.optional(TerminalRowsSchema),
  error: Schema.optional(…),
});
```

关键代码 2 —— attach 时"resume / restart"语义（`Manager.ts` L3636-3700 节选）：
```ts
const openOrAttachForStream = Effect.fnUntraced(function* (requestedInput: TerminalAttachInput) {
  const input = withSharedGrid(toSessionKey(requestedInput.threadId, terminalId), requestedInput);
  const existing = yield* getSession(input.threadId, terminalId);
  if (Option.isNone(existing)) {
    if (input.resume && closedSessionKeys.has(toSessionKey(input.threadId, terminalId))) {
      return null;                                   // client resubscribe after an explicit close: stay closed
    }
    if (!input.cwd) return yield* new TerminalSessionLookupError({ … });
    …                                                // else open a brand-new PTY (reads inherited history from disk)
  }
  const session = existing.value();
  …
  if (!input.resume && !session.process && input.cwd && input.restartIfNotRunning === true) {
    …                                                // reopen an exited terminal in a fresh PTY
  }
  …
  return snapshot(session, input.supportsSnapshotSequenceState);
});
```

关键代码 3 —— 重放前清理继承历史，避免旧模式/查询污染新 shell（`Manager.ts` L1256-1294）：
```ts
// Pop beyond Ghostty's eight-entry Kitty stacks on both screens before clearing
// flags. A 1049 round trip preserves the main cursor, text, and scrollback.
const INHERITED_INPUT_RESET =
  "\u001b[?1049h\u001b[<100u\u001b[=0;1u\u001b[?1049l" +
  "\u001b[?1;9;66;67;1000;1002;1003;1004;1005;1006;1015;2004l" +
  "\u001b[?25;1035;1036h\u001b[<100u\u001b[=0;1u\u001b[>4m";

function neutralizeInheritedHistory(history: string, maxLines: number, maxBytes: number): string {
  … // scan for alt-screen enter/leave (47/1047/1049), then:
  return history + leaveAlternateScreen + INHERITED_INPUT_RESET;
}
```
并在 `sanitizeTerminalHistoryChunk`（L1524+）里**剥掉** DA/DSR/DECRQM/XTVERSION/Kitty `?u` 查询和 OSC 10/11/12/4 调色板查询（L1295-1353），"replaying queries triggers fresh replies without visual value"。客户端侧对应 `retainedTerminalHistory`（`contracts/terminal.ts` L158-205）：在 UTF-8 码点边界和转义序列边界截断，必要时用 `historySequenceState` 让渲染器跳过残缺前缀（`skipTerminalSnapshotContinuation` L127-148）。

**Re-attach 方式 = 字节重放（byte replay），不是 server 端 screen model。** server 不维护屏幕网格，只有 `BoundedTerminalHistory`（L1034+，按行数 5000 和字节 8 MiB 双上限）。

### 3.2 多 viewer 共享网格（已验证）

- server 记录每个 viewer 的 grid，PTY 尺寸取"共享网格"，尺寸变化通过 `activity` 事件广播（`Manager.ts` L2244-2277，注释 "Renderers draw the PTY grid, so every size change reaches them. It rides on activity because older clients reject unknown event types"）。
- 终端查询（DA/DSR/DECRQM）的应答由**某一个** attached renderer 回（`answersQueries` L358、L2219-2224；`terminal.write` 带 `reply: true`，`contracts/terminal.ts` L289-290），经 server 转发给 PTY。Web 侧 `surface.ts` L556 `onReply` 回调；iOS 用 fork 的 write callback（`T3TerminalView.swift` L839）。

### 3.3 状态文件 / 目录（已验证，`config.ts` L149-176）

```
~/.t3/                          (T3CODE_HOME；桌面 app 有自己的 baseDir，dev 用 "dev" 子目录)
  userdata/
    statev2.sqlite              线程/事件/投影/设置等主库
    settings.json, keybindings.json
    environment-id, server-runtime.json   # 后者含 {pid, port, origin}，SSH 复用判断用
    logs/terminals/*.log        终端 scrollback（原始字节）
    logs/provider/events.log
    attachments/, browser-artifacts/, secrets/, themes/
  worktrees/  workflows/  caches/
  service.env                   后台服务环境变量（T3CODE_PORT / T3CODE_HOST …）
  runtime/versions/<ver>/t3     SSH 远端的自包含运行时（远端机器上）
  ssh-launch/<stateKey>/{pid,port,managed,launcher,server.log,run-t3.sh}
```

恢复的内容：**thread 列表、对话 transcript（SQLite）、每个 thread 的终端列表与 scrollback（文件）、cwd/worktreePath（来自 thread/worktree）**。不恢复：活着的 shell 进程（除非 server 没死）。

### 3.4 Thread（agent 会话）在 server 重启后的恢复（已验证）

- 启动时 `ProviderRuntimeRecoveryService.reconcile("startup")`：把失去进程的 run 标记 terminalized、停掉的 session 记为 stopped、关闭 pending 请求；对"无人值守"的未启动 run 最多重发 3 次（L447-500）；若项目设置 `continueThreadsAfterServerUpdate` 开启，则创建 **restart-continuation run**，走 outbox `provider-runtime.continue`（L1005-1045、L1146-1148），即用 provider 的 `resume: nativeThreadId` 重新开会话并发一条"继续"提示。`docs/internals/07_server-updates.md` L31-37 列出不会自动继续的情形（archived/settled/snoozed/user-stopped/waiting on blocking user action）。
- Claude adapter 声明 `pendingRequestsSurviveRestart: false`（`ClaudeAdapterV2.ts` L664；Codex 同，`CodexAdapterV2.ts` L363）。

### 3.5 远程 SSH 主机（已验证）—— "远程 helper 二进制" 模式（类似 warpify/wavify），**不是** tmux/mosh

文档：`docs/user/remote-access.md` L43-49 "Desktop-managed SSH"：下载 runtime 到远端 `~/.t3/runtime`，"starts or reuses a server, and manages port forwarding automatically"。实现 `packages/ssh/src/tunnel.ts`：

1. **自举脚本 `REMOTE_RUNNER_SCRIPT`（L471-595）**：先看远端 `t3 --version` 是否恰好匹配；否则在 `~/.t3/runtime/versions/<ver>/` 用 noclobber 锁 + 下载 `t3-<ver>-<platform>.tar.gz` + 校验 `SHA256SUMS` + 解包 + 试跑 `--version`；支持平台仅 `darwin-arm64`、`linux-arm64`、`linux-x64`（L538-542）。"Self-contained release archive: no Node, npm, or compiler on the remote"（L498-499）。
2. **拉起 server（`REMOTE_LAUNCH_SCRIPT`，L1035）**：
```sh
nohup env T3CODE_NO_BROWSER=1 "$RUNNER_FILE" serve --host 127.0.0.1 --port "$REMOTE_PORT" --base-dir "$DEFAULT_SERVER_HOME" >>"$LOG_FILE" 2>&1 < /dev/null &
```
   只绑远端 loopback；端口记录在 `~/.t3/ssh-launch/<key>/port`，PID 在 `pid`，`managed` 文件区分 managed/external；`server-runtime.json` 由 server 就绪后写出，用来让"另一个别名/另一台桌面"复用同一个 server。
3. **本地端口转发**：`ssh -L`（`startSshTunnel`，L2029-2032 `httpBaseUrl = http://127.0.0.1:${localPort}/`），支持复用用户的 `ControlMaster`（2FA/Duo 场景，L2053-2066；文档 L48）。
4. **断开语义**：tunnel entry 的 finalizer 杀掉本地 ssh 进程，**若该 server 是本桌面拉起的（launcher id 匹配）则执行 `REMOTE_STOP_SCRIPT` kill 远端 server**（L1097-1127、L2077-2130）；"a server discovered already running must survive client disconnect"（`05_remote.md` L74-75）。→ 即：**用桌面 app 的 SSH 环境时，退出 app = 远端 agent/终端一起死**；想常驻要在远端自己 `t3 service install`（文档 `background-service.md` 说 `t3 service install` 支持远端：`ssh -t your-server '...'`）。
5. 配对：`REMOTE_PAIRING_SCRIPT` 在远端 `auth pairing create`，本地拿到 pairing URL 加入连接目录。
6. **文件传输/SFTP**：没有专门实现；filesystem 读写走 server 的 HTTP filesystem RPC（`packages/contracts/src/filesystem.ts`），远程环境就是走隧道调远端 server 的 HTTP。

### 3.6 客户端渲染与 server 端状态同步（已验证）

- Web：`ghostty_surface_feed_data` 等价的 WASM ABI 封装在 `core.ts`；快照 `history` 直接 feed 进新的 VT 实例，再按 `sequence` 去重后续事件（`Manager.ts` L3694-3730 `isDuplicateAttachSnapshotEvent` / `snapshotFloor`，L3729-3751）。
- iOS（`T3TerminalView.swift` L684-703）：`surfaceConfig.use_custom_io = true`，无 `command`，输出通过 `ghostty_surface_feed_data(surface, ptr, count)`（L829）喂入，输入通过 `ghostty_surface_set_write_callback`（L839）回调到 JS；主题用临时 `.ghostty` 配置文件 + `ghostty_surface_update_config` 原地换字体/主题（L724-745，"a new surface would replay output and re-answer its queries"）。这两个 API **上游 GhosttyKit 没有**（`Vendor/.../Headers/ghostty.h` L526、L1187-1190 是 fork 头文件）。
- Kitty graphics：**web/Android 的 libghostty-vt 不渲染图片**（grep 无 kitty graphics 实现，仅 Kitty keyboard protocol）；iOS GhosttyKit 原生支持。
- 重连：`client-runtime` 单一 supervisor 负责重试（`09_connection-runtime.md`）。

---

## 4. AI 工具识别与通知机制

### 4.1 识别信号：**协议原生**，不是终端探测（已验证）

T3 的"thread"= 一个 agent 对话，由 server 直接以 SDK 启动 agent：

- Claude：`@anthropic-ai/claude-agent-sdk` 的 `query({ prompt, options })`（`ClaudeAdapterV2.ts` L1886-1896），options 含 `canUseTool`（权限回调）、`resume`/`sessionId`、`includePartialMessages: true`、`mcpServers`、`onStop`、`onElicitation`、`onUserDialog`、`permissionMode`、`allowedTools/disallowedTools`（L2585-2740）。**不经过 PTY**（文件内无 node-pty 引用）。
- Codex：`effect-codex-app-server`（Codex app-server JSON-RPC，`CodexAdapterV2.ts` L100-102）。
- 其他：ACP（`packages/provider-acp`、`provider-acp-registry`）、Cursor/Grok/Kiro/Muse/Pi/fx 各自 SDK（`pnpm-workspace.yaml` packages 列表，`03_providers.md`）。
- "Provider setup"文档 `docs/user/providers-*.md` 是让用户在**server 机器**上 `claude auth login` / `codex login`（README "Sign in to an agent"）。

关键代码（`ClaudeAdapterV2.ts` L2704-2720 节选）：
```ts
const options: ClaudeAgentSdkQueryOptions = {
  model: compiledSelection.apiModelId,
  tools: claudeAgentSdkQueryToolsForSdk(selectedTools),
  permissionMode:
    (launchArgPermissionMode as PermissionMode | null | undefined) ??
    (launchArgSkipPermissions === null || launchArgSkipPermissions === "true"
      ? "bypassPermissions"
      : (input.permissionMode ?? "default")),
  includePartialMessages: true,
  …
  ...(input.canUseTool === undefined ? {} : { canUseTool: input.canUseTool }),
```

### 4.2 状态模型（已验证）

- run 状态：`OrchestrationV2RunStatus = preparing | queued | starting | running | waiting | completed | interrupted | failed | cancelled | rolled_back`（`contracts/orchestrationV2.ts` L773-785）。
- provider session 状态：`starting | ready | running | waiting | stopped | error`（L1166-1172）。
- 需要用户介入：`pendingRuntimeRequest: { id, kind, blocking, userOnly }`（L2481-2489），kind = `ProviderRequestKind | "dynamic_tool_call" | "user_input" | "auth_refresh"`（L1476-1500）。
- 侧栏聚合状态（客户端推导，`apps/web/src/components/Sidebar.logic.ts` L933-945、L984-1018）：
```ts
export type SidebarThreadStatus =
  | "connecting" | "reconnecting" | "offline" | "approval" | "input" | "request"
  | "preparing" | "working" | "waiting" | "failed" | "limited" | "ready";

export function resolveSidebarThreadStatus(thread): SidebarThreadStatus {
  if (thread.hasPendingApprovals || thread.pendingSubagentRequest === "approval") return "approval";
  if (thread.hasPendingUserInput || thread.pendingSubagentRequest === "user_input") return "input";
  if ((thread.pendingGuestMessageCount ?? 0) > 0) return "request";
  const connectionStatus = resolveThreadConnectionStatus(thread);
  if (connectionStatus !== null) return connectionStatus;
  if (thread.runtime?.status === "running" && thread.blockedOnThreadWait === true) return "waiting";
  if (thread.runtime?.status === "preparing") return "preparing";
  if (thread.runtime !== null && ["queued","starting","running","waiting"].includes(thread.runtime.status)) return "working";
  if (thread.runtime?.status === "idle") return "waiting";
  if (thread.runtime?.status === "failed") return thread.runtime.lastErrorClass === "usage_limit" ? "limited" : "failed";
  return "ready";
}
```

### 4.3 终端里"正在跑什么"的感知：进程树轮询（已验证）——这是与 treemux 需求最接近的部分

- 每 ~1 s（失败指数退避至 60 s，`Manager.ts` L114-115、L804-814）对整台机器做一次进程表快照并共享给所有终端（L1956-1996）：
  - POSIX：`ps -eo pid=,ppid=,comm=`（L933-970），`/proc/<pid>/stat` 或 `ps -o tpgid= -p` 取前台进程组（L2000-2021）。
  - Windows：PowerShell `Get-CimInstance Win32_Process -Property ProcessId,ParentProcessId,Name`（L972-1012）。
  - 快路径：native `resource-monitor`（Rust）提供 processTable（`options.processTable`，L1975-1986；`resourceTelemetry/NativeTelemetryClient.ts` L1024+）。
- 推导（`deriveSubprocessInspectResult` L865-913）：从 shell PID 出发找子进程；`exec cmd` 替换 shell 的情况按 `INTERACTIVE_SHELL_NAMES`（bash/zsh/fish/sh/dash/ksh/mksh/tcsh/csh/nu，L852-863）排除；忽略 prompt 主题 fork 出来的无子进程同名 shell helper；结果 `{ hasRunningSubprocess, childCommand, processIds }`。
- 标签：`terminalWireLabel` = 有子进程时用 `childCommandLabel`（进程名 basename，≤128 字符），否则 `Terminal N`（L401-431；`packages/shared/src/terminalLabels.ts`、`terminalLabelsCopy.ts`）。**只是进程名，没有 Claude/Codex/opencode 的专门映射或图标。**
- 下发：`activity` 事件 + `TerminalSummary`（`contracts/terminal.ts` L440-460、L364-377），客户端 `selectRunningSubprocessTerminalIds`（`client-runtime/src/state/terminalSession.ts` L74-80）。
- UI：侧栏行一个青色脉冲 TerminalIcon，tooltip "Terminal process running"（`ThreadStatusIndicators.tsx` L789-800、L813-858）；移动端状态文案 "Task running"/"Ready"（`terminalMenu.ts` L45-66）；终端 tab 标题显示子进程名（`PersistentThreadTerminals.tsx` L101、L316）。
- 用途还包括：`closeIdle`（线程 settle 时关掉没有子进程的终端，L4218-4280）、端口发现把 `T3CODE_THREAD_ID` 写进终端 env（`createTerminalSpawnEnv` L1776；`PortScanner.ts` L80）。

关键代码（`Manager.ts` L865-913 节选）：
```ts
function deriveSubprocessInspectResult(snapshot, terminalPid, shell, platform, foregroundProcessGroup?) {
  const commandName = (pid) => normalizeChildCommandName(snapshot.commandById.get(pid) ?? "", platform);
  const shellName = commandName(terminalPid);
  // `exec <command>` replaces the shell, leaving the command itself as the root.
  const rootIsCommand = platform !== "win32" && shell !== null && shellName !== null
      && shellName !== normalizeChildCommandName(shell, platform)
      && !INTERACTIVE_SHELL_NAMES.has(shellName.replace(/^-/, ""));
  // Async prompt themes fork childless shell helpers that are not user commands; …
  const childPid = rootIsCommand ? terminalPid
      : (snapshot.childrenByParent.get(terminalPid) ?? []).find((pid) =>
          shellName === null || commandName(pid) !== shellName
          || (snapshot.childrenByParent.get(pid)?.length ?? 0) > 0
          || (foregroundProcessGroup !== undefined && foregroundProcessGroup !== terminalPid));
  if (childPid === undefined) return { hasRunningSubprocess: false, childCommand: null, processIds: [] };
  …
  return { hasRunningSubprocess: true, childCommand: normalized ? truncateTerminalWireLabel(normalized) : null, processIds: [...] };
}
```

### 4.4 通知（已验证）

- 触发：`ThreadNotificationCoordinator.tsx`（web，桌面 renderer 复用）观察所有环境的 thread shell 变化，产出 **系统通知 + 应用内 toast + 两种提示音 + 徽标**（L59-62 注释）。标题按状态：`Thread completed` / `Approval needed` / `Input needed` / `Guest request` / `Usage limit reached` / `Thread failed`（L150-163）。
- 系统通知：浏览器 `Notification` API，`silent: true`，tag = hash(environment:thread)（`threadNotifications.ts` L28-37），前台且聚焦时改走 toast，点击跳到 thread（L165-230）。
- 声音：`notification-completion.mp3` / `notification-input.mp3` 经 WebAudio 播放，设置项 `notificationMode: off | notifications | sound | notifications-and-sound`（L5-22、L116-136）。
- 徽标：web 画 favicon；桌面经 `desktopBridge.setNotificationBadge` → Electron `app.setBadgeCount`（macOS Dock）/ Windows `setOverlayIcon`（`apps/desktop/src/ipc/methods/notificationBadge.ts` L30-37）。
- 手机推送/Live Activity/Widget：需 T3 Connect + host 开 "Publish agent activity"（`docs/user/mobile-notifications.md`），由 server 的 activity 发布经 relay 推送（本次未深入 relay 代码）。
- 窗口标题：显示当前 thread 标题，屏幕阅读器模式下附带 thread 状态（`apps/web/src/appInit.tsx` L144-200）。

### 4.5 Per-tool 图标（已验证）

- 定义在每个 provider 的 client 包里，SVG path 内联，带 light/dark fill：`packages/provider-opencode/src/client.ts` L6-19；Codex/Claude 在 `apps/web/src/components/chat/ProviderInstanceIcon.tsx` L29-53（`OpenAI`、`ClaudeAI` 等来自 `Icons.tsx`）；注册表 `packages/client-runtime/src/providerClients.ts` L31-66（Codex、Claude、Cursor、Grok、fx、OpenCode、Antigravity、Kiro、Muse、Pi、ACP registry）。
- 用在 thread 行/模型选择器/composer，**与终端 tab 无关**。
- 另有 `packages/contracts/src/agentSessions.ts`（L5 `claudeAgent | codex | pi`）：这是**导入 ~/.claude、~/.codex 里的历史会话**（`claude-history-worker.ts`），不是实时检测。

---

## 5. Shell integration 细节（已验证：**没有**）

- 全仓库 grep `OSC 133/633/7/1337`、`shell integration`、`.shell-integration` 脚本：**无任何命中**（仅 `infra/task-cache/README.md` 无关文本）。没有注入脚本、没有消费 prompt标记、不解析窗口标题来识别 agent。
- 终端 env（`createTerminalSpawnEnv`，`Manager.ts` L1743-1793）：继承 server 全部环境，剔除 `T3CODE_*`、`VITE_*`、`PORT`、`ELECTRON_*`、`TMUX/TMUX_PANE/STY/WINDOW/ZELLIJ*`（L134-146，注释：这些变量指向启动 server 的 multiplexer pane，会误导工具）；设置 `TERM_PROGRAM=t3code`、`TERM_PROGRAM_VERSION`、`COLORTERM=truecolor`、`T3CODE_THREAD_ID`；fish 自动加 `no-query-term`（避免 fish 4.1+ 等 DA1 回复 10 s，L1781-1792；文档 `terminal.md` L30-32）。
- shell 选择：`T3CODE_TERMINAL_SHELL` 或 `$SHELL`/`pwsh.exe`（L565-570；`terminal.md` L7），macOS 用 login shell（注释 L639 "Login shells load ~/.bash_profile"）。
- 输入侧：Kitty keyboard protocol（web `core.ts` L627/L1069）、bracketed paste 分相（`terminal.write` 的 `bracketedPaste/plainWrite: start|continue|end|abort`，`contracts/terminal.ts` L279-294）、二进制写入、`expectedPid` 条件写。

---

## 6. 对 treemux（Swift + libghostty，PTY 归 GUI 进程）的可借鉴点 / 不可照搬点

### 可借鉴（有明确代码/文档证据）

1. **进程树感知的终端标签/状态**（§4.3）：`ps -eo pid=,ppid=,comm=` + 前台进程组判定的启发式（`exec` 替换 shell、`INTERACTIVE_SHELL_NAMES`、prompt 主题 helper 过滤、失败退避）可以直接移植到 Swift（`proc_listchildpids`/`sysctl kinfo_proc` 更便宜，不需要 spawn `ps`）。这是 treemux 实现"Claude Code / Codex 图标"的最小可行信号源——t3 本身没有做 per-tool 映射，treemux 可在 `childCommand` 之上加 basename→icon 表（`claude`、`codex`、`opencode`、`gemini`、`cursor-agent`、`aider`…）。
2. **PTY 归独立进程 + 字节重放快照**（§3.1）：`TerminalSessionSnapshot{history, historySequenceState, cols, rows, pid, cwd}` 和客户端"按 sequence 去重"的 attach 协议很干净；`BoundedTerminalHistory`（行数+字节双上限，UTF-8/转义边界截断）与 `neutralizeInheritedHistory`/`sanitizeTerminalHistoryChunk`（重放前剥 DA/DSR/DECRQM/XTVERSION/OSC 调色板查询，退出 alt screen，重置 mouse/bracketed-paste/kitty 键盘模式）是 **libghostty 重放时同样会遇到的问题**，可几乎原样翻译成 Swift。treemux 若做 server/_helper 持有 PTY，这就是 re-attach 的参考实现。
3. **多 viewer 共享网格 + 查询应答归属**（§3.2）：`answersQueries` 单一应答者 + 尺寸通过 activity 事件广播，解决"同一个 PTY 多个窗口/设备查看"的问题。
4. **GhosttyKit "custom I/O" 用法**（§3.5）：iOS 端 `use_custom_io` + `ghostty_surface_feed_data` + `ghostty_surface_set_write_callback` 正是 treemux 若把 PTY 移到 XPC helper 后仍想用 GhosttyKit 渲染所需的 API；注意它来自 fork（`Yash-Singh1/ghostty` 分支 `t3code/custom-io-ordered-feed`），需评估自行 patch 上游。
5. **后台服务化**（§2.2）：`t3 service install` 的 LaunchAgent plist（KeepAlive/ProcessType Interactive/ExitTimeOut 90）与"桌面 app 要么自己 spawn 子 server、要么连接已存在的 server"的 ownership 判定（SQLite 锁 + `server-runtime.json`），以及 **"单 home 单 owner"** 的 UX 代价（桌面 app 遇到服务占用直接报错）——treemux 可设计成更友好的"自动附着到已有 helper"。
6. **Agent 状态 → 通知的分层**（§4.2-4.4）：`SidebarThreadStatus` 聚合规则（approval > input > request > working > waiting > failed/limited > ready）、通知 tag 去重、前台走 toast/后台走系统通知、两种提示音、Dock badge，这些 UI 策略可借鉴。
7. **server 重启后的 agent 续跑**（§3.4）：`continueThreadsAfterServerUpdate` + 最多重试 3 次 + 阻塞中请求不自动继续的规则。

### 不可直接照搬 / 根本差异

1. **架构前提不同**：t3 的"持久化"来自 server/CLI 产品形态（手机、浏览器都是客户端），agent 由 SDK 驱动而非在 PTY 里。treemux 是"用户自己开 shell 跑 claude"，所以要自己解决 **检测（进程树或 shell integration）和 状态推断（t3 靠 `canUseTool`/app-server 事件，treemux 拿不到）**。t3 没有可抄的"从终端输出判断 agent 是否等待审批"的代码。
2. **没有 tmux/zellij/mosh**：t3 不做复用器嵌接；也没有远程 PTY 与本地渲染间的"screen model 同步"——就是原始字节流 + 客户端重放，带宽靠窗口/合批控制。
3. **远程 SSH 自举依赖 Node 单文件可执行 tarball（~70 MB，L71）**；treemux 若做 Swift helper 需要自己的分发/签名/公证方案，且 t3 的平台覆盖只有 darwin-arm64/linux-x64/linux-arm64（无 Intel mac、无 musl）。
4. **远程 server 生命周期绑定桌面端**（§3.5 第 4 点）：退出桌面 app 会 kill 远端 server——与 treemux 想要的"关掉 app 会话仍在"相反；常驻需用户在远端装 service。
5. **Node/Electron 生态**：Effect RPC、node-pty、WASM libghostty-vt 等都与 Swift 栈无关；只有协议设计/启发式/重放清理逻辑值得移植。
6. **libghostty-vt WASM 不含 Kitty graphics**；web 端无图片协议。

---

## 7. 未解决问题清单（源码中未找到答案 / 未深入）

1. **移动推送的实际链路**（server "Publish agent activity" → relay → APNs/FCM）未读代码，只读了 `docs/user/mobile-notifications.md`。
2. **T3 Connect relay 的 tunnel 分配/`cloudflared` 启动细节**（`infra/relay`、`apps/server/src/cloud/CloudLink.ts`）未深入；treemux 若不需要中继可忽略。
3. **`resource-monitor`（Rust）processTable 的采样开销与字段**（`native/resource-monitor/src`）未读；只确认 server 优先用它、失败回退 `ps`。
4. **`BoundedTerminalHistory` 的完整裁剪算法**（`Manager.ts` L1034-1250）只读了接口与注释，未逐行核对 UTF-16/UTF-8/代理对处理。
5. **桌面 app 是否在 macOS "窗口全关但 app 未退出"时对终端/agent 有任何后台节流**：未查 Electron powerMonitor 之外的逻辑。
6. **`continueThreadsAfterServerUpdate` 的用户可见文案与默认值**：在 `packages/shared/src/projectSettings.ts` 未逐行确认默认值。
7. **同一台机器同时运行"桌面 app + 后台服务"的推荐配置**：文档只说用不同 `T3CODE_HOME` 再配对，没有更顺滑的方案。
8. 未运行任何 t3 代码、未在真机验证进程树启发式在 fish/nu/tmux 内嵌 shell 下的误判率。

---

## 附：关键文件索引

- 架构/远程/更新/连接：`docs/internals/01_architecture.md`、`05_remote.md`、`07_server-updates.md`、`09_connection-runtime.md`
- 用户文档：`docs/user/terminal.md`、`background-service.md`、`remote-access.md`、`mobile-notifications.md`、`outside-agents.md`
- 终端：`apps/server/src/terminal/{Manager.ts,OutputProtocol.ts,NodePtyAdapter.ts}`、`packages/contracts/src/terminal.ts`、`packages/client-runtime/src/state/{terminal.ts,terminalSession.ts}`
- 渲染：`apps/web/src/terminal/ghostty/*`、`apps/web/scripts/build-libghostty-wasm.sh`、`apps/mobile/modules/t3-terminal/{README.md,THIRD_PARTY_NOTICES.md,ios/T3TerminalView.swift}`、`native/libghostty-vt/VERSION`
- 进程/服务：`apps/desktop/src/backend/{DesktopBackendConfiguration.ts,DesktopBackendManager.ts,DesktopHomeOwner.ts}`、`apps/desktop/src/app/{DesktopApp.ts,DesktopLifecycle.ts}`、`apps/server/src/cloud/bootService.ts`、`apps/server/src/serviceLauncher.ts`、`apps/server/src/config.ts`
- SSH：`packages/ssh/src/tunnel.ts`、`apps/desktop/src/ssh/DesktopSshEnvironment.ts`
- Agent/状态/通知：`apps/server/src/orchestration-v2/{ProviderRuntimeRecoveryService.ts,Adapters/ClaudeAdapterV2.ts,Adapters/CodexAdapterV2.ts}`、`packages/contracts/src/orchestrationV2.ts`、`apps/web/src/components/{Sidebar.logic.ts,ThreadNotificationCoordinator.tsx,ThreadStatusIndicators.tsx,PersistentThreadTerminals.tsx,chat/ProviderInstanceIcon.tsx}`、`apps/web/src/threadNotifications.ts`、`apps/desktop/src/ipc/methods/notificationBadge.ts`、`packages/client-runtime/src/providerClients.ts`
