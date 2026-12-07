# Treemux 与 Rex 后台运行及 Server 架构差距说明

> 本文档记录 Treemux 在完成 **P0 / P1 后台与守护进程加固** 之后，与 [Rex](https://www.superlogical.com/rex/docs) 在后台工作、软件退出、Server 保活、终端多路复用及生态能力方面的当前基线与尚未实施的 **P2 架构级差距**，供后续迭代评估与取舍。

---

## 1. 当前已对齐基线（含本次 P0 / P1 已补齐能力）

以下能力 Treemux 现已基本对标 Rex 的体验与可靠性标准：

- **关窗驻留与菜单栏后台模式**：关闭所有窗口不退出进程，默认 `menuBarOnly` 自动隐藏 Dock 图标（`.accessory`）并保留顶部菜单栏图标；菜单栏图标在有后台 Agent 阻塞/报错/完成或 Server 不可用时显示语义圆点与 tooltip，不再在隐藏 Dock 时丢失提醒。
- **退出语义与更新保护**：`⌘Q` 无弹窗默认 detach 保留终端进程，并在无活跃会话时通过 `STOP { ifIdle: true }` 立即停服；`⌥⌘Q` 显式「退出并终止全部会话」；关闭 pane 保留 60 秒 Undo Close 缓冲；Sparkle 更新重启与用户主动退出区分处理，避免自动更新误杀会话。
- **本地 Server 托管（`Treemux Server.app` + `launchd`）**：将 `treemux-helper` 打包至独立 staged `Treemux Server.app`（含 `LSUIElement=true` 与完整 TCC 权限声明），优先通过会话级 `launchd` LaunchAgent（`launchctl bootstrap gui/<uid>`）托管，脱离 `Treemux.app` 进程树并防止清理 state 目录后产生多实例残留（`launchctl` 不可用时自动降级 `posix_spawn(SETSID)`）。
- **断连自愈与系统事件**：GUI 控制信道断线后自动指数退避重连；监听 `NSWorkspace.didWakeNotification` 与 `NWPathMonitor`，在休眠唤醒 / 切网时通过 `WAKE` 帧立即探测或短接重连远端 SSH relay；关窗且有活跃会话时持有 `ProcessInfo` 后台活动断言（允许正常系统休眠），避免 App Nap 节流通知与状态轮询。
- **版本升级与日志运维**：检测到旧版 daemon 且零活跃会话时自动通过 `STOP { ifIdle: true }` 无痛升级；支持 `--idle-minutes 0` 禁用空闲退出（远端 Linux `systemd` 单元默认启用，避免空闲 10 分钟后脱管）；`server.log` / `attach.log` / `relay-*.log` 具备上限轮转、`SIGHUP` 重开日志与过期 `relay-*.log` 自动清理。
- **远端连接复用与 Agent 同步**：`RemoteRelay` 默认启用 OpenSSH `ControlMaster` 连接复用，并将 GUI 当前 `SSH_AUTH_SOCK` 实时同步到 daemon 与 relay 进程；对未安装 Server 的主机保留自动降级 `tmux -L treemux` / plain SSH 的零侵入兼容能力。

---

## 2. 尚未实现的 P2 架构级差距（与 Rex 对比）

以下 5 类差异属于**重架构投入**，本期暂不实施，留作后续路线图评估：

### P2-1：Server 端完整 VT 状态机与磁盘屏幕快照

| 维度 | Treemux 现状 | Rex 架构 |
| :--- | :--- | :--- |
| **终端状态维护** | `treemux-helper server` 无 VT 仿真器，依靠内存 `RingByteBuffer`（默认 16 MiB）+ `ReplayFilter` 过滤重放 | Server 内置完整 VT 终端仿真器，直接维护屏幕网格、属性与终端模式状态 |
| **跨 Server 重启 / 机器重启恢复** | `sessions.json` 仅持久化元数据与 OSC 7577 / 检测规则 `resume` 指令；Server 重启后**终端屏幕历史清空** | `snapshot.db`（SQLite WAL）+ 每终端 `.snap` 快照落盘；`--restore` 可在 Server 重启或系统重启后还原完整屏幕与布局 |
| **离线终端查询应答** | 无客户端附着时仅回复 `OSC 7501 ?` 探针，不回复 `DA1/DA2`、`DSR`、`OSC 10/11` 等查询，部分 TUI 离线启动可能等待超时 | Server 自身直接应答所有终端查询序列 |
| **大输出截断边界** | 输出超过环形缓冲且无 checkpoint 时，重放从残缺字节开始，光标/鼠标/keyboard 模式可能失步 | 重连直接同步精确的当前屏幕状态，不存在截断漂移 |
| **本地进程开销** | 每个 pane 需经 `libghostty (PTY #1) → /usr/bin/login → treemux-helper attach → socket → daemon (PTY #2)` 双层 PTY 桥接；关窗驻留时 GUI 仍保活整套 surface 与 `attach` 进程 | GUI 客户端直连 `server.sock` 消费终端状态流，无每 pane 双层 PTY 与 `attach` 中转进程 |

> **实施前提**：需在 `treemux-helper` 中嵌入无头 VT 引擎（如 `libghostty-vt` 或独立 Rust/Swift VT 内核），并改造 GUI `TerminalHostView` 脱离 `attach` PTY 桥接，改为直接消费 daemon 渲染状态。

---

### P2-2：窗口 / Tab / 分屏布局上移至 Server 成为单一事实源

- **Treemux 现状**：Workspace、Tab、分屏树布局完全归 GUI 侧 `WorkspaceStore` 的本地 JSON 持有；daemon 只负责单个 PTY 会话。因此：
  - `⌘Q` 是否保留会话必须与「启动时恢复上次会话（`restoreLastSession`）」耦合；启动时需执行 `terminateLeakedSessions` 清理未被本地 UI 快照引用的残留会话。
  - GUI 退出后，虽然终端进程存活，但无法产生 macOS 系统通知（事件仅在 daemon `pendingEvents` 队列暂存最多 100 条，待下次 GUI 重连后回放）。
  - 无法做到多个客户端（例如两个窗口、CLI 或另一台设备）实时查看并同步操作同一套窗口与分屏布局。
- **Rex 架构**：`session / window / pane / block` 资源树全部由 Server 维护，GUI 只是可随时断开/重连的无状态视图客户端，CLI 与多设备客户端天然共享同一份实时状态。

---

### P2-3：一等公民 `treemux` CLI 与 AI Agent 互控闭环

- **Treemux 现状**：`treemux-helper` 仅作为内部辅助程序放在 `Treemux.app/Contents/Helpers/`，未安装到用户 `PATH`，仅支持底层会话指令（`server / attach / list / kill / stop / ping / spawn / events / wait`）。
- **Rex 能力**：提供面向开发者与 AI Agent 的一等 CLI（默认 `--autostart` 自动拉起缺失本地 Server）：
  - **终端读写互控**：`rex capture` 读取任意 pane 屏幕与 scrollback、`rex send` / `rex send-key` 注入输入。
  - **布局与客户端操控**：`rex window new`、`rex split`、`rex focus`、`rex zoom`、`rex move`、`rex swap`、`rex -C CLIENT do ...`。
  - **统一远端路由**：`rex hosts` + `-S <host>` 让所有命令对本地与远端主机保持一致语法。

---

### P2-4：单主机单隧道、GUI `askpass` 交互认证与跨机工具链

- **单主机单隧道 vs 每 pane 独立 relay**：
  - Treemux 本期已通过 OpenSSH `ControlMaster` 复用底层 TCP 与认证会话，但每个远端 pane 仍在本地 daemon 中维护一个独立 `ssh -T ... attach --relay` 子进程，且缺少远端 Server 级的统一控制信道（例如无法从本地直接列出远端所有未附着会话，菜单栏也只反映本地 Server 状态）；GUI 退出后本地 daemon 仍需维持后台 SSH 进程。
  - Rex 通过 `rex __internal ssh-tunnel` 为每台远端主机仅维护 **1 条** `ssh -N -T -L` Unix socket 转发隧道，所有会话、事件与文件传输共享该通道；GUI 退出后本地不留后台 SSH 进程，远端由远端 Server 独立保活。
- **SSH 交互认证（`askpass`）**：Rex 内置 `rex __internal askpass`，遇到需要密码、私钥 passphrase、2FA 或首次 host key 确认时可通过 GUI 弹窗完成认证；Treemux 的 `RemoteRelay` 与 `ServerInstall` 运行在无 TTY 的 `ssh -T` 下，目前依赖免密密钥或 `ssh-agent`。
- **多平台远端 Server 与 systemd Socket Activation**：
  - Treemux 远端 `server install` 目前仅支持 Linux（`x86_64` / `aarch64`），使用 `Type=simple` 常驻单元。
  - Rex 支持 Linux（个人 `rex.socket` socket activation / 共享 `rex.service` / PAM `login-server`）、FreeBSD、Windows Service 与 macOS 远端主机。
- **跨机高频工具**：Rex 原生提供 `rex forward`（端口/Unix socket 转发）、`rex open`（在远端终端直接调起本地 Mac 浏览器或编辑器打开 URL/文件）和 `rex cp`（走 Server 协议跨机原子传文件）。

---

### P2-5：可编程扩展、组网访问与全局资源配额

- **可编程配置与插件**：Rex 支持 `init.lua` 配置、自定义键位模式、`rex.on` 事件钩子与可执行 block 插件；Treemux 当前为静态 JSON 配置 + 原生 SwiftUI 设置页。
- **网络接入模式**：Rex 支持内嵌 Tailscale（`--tailscale` / `tailnet-serve`）以及 WebSocket 跨端/浏览器接入；Treemux 仅支持本地 Unix socket 与 SSH 传输。
- **全局资源上限**：Rex Server 提供 `--max-sessions / --max-blocks / --max-windows / --max-panes` 硬上限防止脚本或 Agent 失控耗尽系统资源；Treemux daemon 目前仅有单连接写缓冲（8 MiB）、单会话重放日志（默认 16 MiB）和离线事件队列（100 条）上限。

---

## 3. 演进取舍建议

结合 Treemux「原生 macOS 多工作区终端 + 文件浏览器工作台」的定位，P2 各项建议按如下优先级评估：

1. **优先考虑（与 Treemux 工作台定位高度契合）**：
   - **单主机单隧道（SSH Socket 转发） + GUI `askpass`**：把远端管理升级为真正的远端 Server 控制面，菜单栏可展示远端 Server 状态，同时解决需 passphrase/2FA 主机的体验痛点。
   - **对外开放 `treemux` CLI（`capture` / `send` / 布局控制）**：极大增强 AI Coding Agent 在 Treemux 内的自我编排能力。
2. **中长期评估（改动面大，需架构专项）**：
   - **Server 端 VT 状态机 + 磁盘屏幕快照**：彻底消除双层 PTY、大输出截断失步与重启清屏问题。
3. **可明确不做或延后（偏离核心定位）**：
   - 浏览器 WebSocket 客户端、Tailscale 内嵌节点、Linux 多用户 PAM `login-server`、Lua 脚本引擎等重平台化能力。
