# Treemux 与 Rex 后台运行及 Server 架构差距说明

> 本文档记录 Treemux 在完成 **P0 / P1 后台与守护进程加固** 以及 **P2-1 / P2-2 / P2-4 Server 架构升级** 之后，与 [Rex](https://www.superlogical.com/rex/docs) 在后台工作、软件退出、Server 保活、终端多路复用及生态能力方面的当前基线与剩余演进项。

---

## 1. 当前已对齐基线（含 P0 / P1 与 P2-1 / P2-2 / P2-4 已补齐能力）

以下能力 Treemux 现已基本对标 Rex 的体验与可靠性标准：

- **关窗驻留与菜单栏后台模式**：关闭所有窗口不退出进程，默认 `menuBarOnly` 自动隐藏 Dock 图标（`.accessory`）并保留顶部菜单栏图标；菜单栏图标在有后台 Agent 阻塞/报错/完成或 Server 不可用时显示语义圆点与 tooltip，并展示本地与已连接的 **Remote Servers** 状态与快捷重连/断开操作。
- **退出语义与更新保护**：`⌘Q` 无弹窗默认 detach 保留终端进程（在 Server 布局作为单一事实源时已与 `restoreLastSession` 解耦），并在无活跃会话时通过 `STOP { ifIdle: true }` 立即停服；`⌥⌘Q` 显式「退出并终止全部会话」；关闭 pane 保留 60 秒 Undo Close 缓冲；Sparkle 更新重启与用户主动退出区分处理，避免自动更新误杀会话。
- **本地 Server 托管（`Treemux Server.app` + `launchd`）**：将 `treemux-helper` 打包至独立 staged `Treemux Server.app`（含 `LSUIElement=true` 与完整 TCC 权限声明），优先通过会话级 `launchd` LaunchAgent（`launchctl bootstrap gui/<uid>`）托管，默认携带 `--restore` 启动并脱离 `Treemux.app` 进程树。
- **Server 端完整 VT 状态机与磁盘屏幕快照（P2-1）**：
  - `treemux-helper server` 内嵌纯 Swift 无头 `VTEmulator`（跨 macOS 与静态 Linux musl），实时维护主屏 / 备用屏网格、宽字符与 SGR 真彩色属性、scrollback、滚动区、调色板及全部 DEC / 鼠标 / Bracketed Paste / Kitty 键盘协议状态。
  - 无客户端附着时由 Server 直接应答 `DA1/DA2`、`DSR/CPR`、`DECRQM`、`XTVERSION`、`OSC 10/11/12/4`、`CSI 14/16/18t`、`Kitty ?u` 与 `DECRQSS` 等终端查询，避免离线启动的 TUI 等待超时。
  - 客户端重连时直接从 `VTEmulator.serializeReplay()` 输出无损 ANSI 状态重建流，消除大输出环形缓冲截断边界与模式失步；同时提供 `capture` / `send` RPC。
  - 磁盘持久化采用 `snapshot.db`（macOS SQLite WAL / Linux 原子索引）+ 每终端紧凑二进制 `.snap` 快照，支持 `--restore` 在 Server 重启或系统重启后保留完整屏幕历史与 scrollback。
  - 关窗驻留时 GUI 自动卸载所有受 daemon 托管 pane 的本地 `libghostty` surface 与 `treemux-helper attach` 子进程（后台 0 个 `attach` 进程与 Metal surface），重新开窗或切到对应 Tab 时自动从 Server VT 状态机按需瞬间还原。
- **Server 端布局单一事实源与离线通知（P2-2）**：
  - 窗口 / Workspace / Worktree / Tab / 分屏树布局由 Server 端 `LayoutStore`（`<stateDir>/server/layout.json`）统一维护，通过 `layoutGet` / `layoutMutate` / `layoutState` 帧实现乐观锁 revision 校验与多客户端实时广播同步；GUI 端通过 `LayoutBridge` 双向无损同步。
  - GUI 退出后（无 GUI 控制客户端在线）由 `Treemux Server.app` 通过 `ServerNotifier` 直接投递 macOS 系统通知；GUI 运行期间未打开的懒加载 Tab 同样实时触发系统通知。
- **单主机单隧道、GUI `askpass` 与跨机工具链（P2-4）**：
  - `RemoteTunnelManager` 为每台安装了 Treemux Server 的远端主机仅维护 **1 条** `ssh -N -T -L <localSock>:<remoteSock>` Unix socket 转发隧道，所有 pane 终端、控制 RPC、远端会话列表与事件流共享该通道；GUI 退出时关闭本地隧道进程，本地不留后台 SSH 进程，远端会话由远端 Server 独立保活（保留旧 `ssh-relay` / `tmux` / plain SSH 降级兼容）。
  - 内置 `treemux-helper __internal askpass` 与 GUI 侧 `SSHAskpassBroker`（`0600` 同 UID Unix socket + 随机 session token），在无 TTY 场景下自动识别并弹窗完成 SSH 密码、私钥 Passphrase、2FA 验证码与首次 Host Key 确认。
  - `treemux-helper server install` 支持 **Linux**（自动部署 `treemux-server.socket` + `treemux-server.service` 实现 `systemd` Socket Activation，Server 原生支持 `LISTEN_FDS` / `LISTEN_PID`）与 **macOS** 远端主机（自动部署用户级 LaunchAgent），并统一复用 OpenSSH `ControlMaster`。
  - `treemux-helper` 全命令支持 `--host <ssh-target>` 统一远端路由，并提供走 Server 协议复用单主机隧道的 `forward`（TCP/Unix 端口转发）、`open`（远端终端直调本地 Mac 浏览器/应用打开 URL 或文件）与 `cp`（64 KiB 分块 + SHA-256 校验原子跨机传文件）。

---

## 2. 尚未实现的剩余 P2 演进项（与 Rex 对比）

以下 2 类能力留作后续路线图按需评估：

### P2-3：一等公民 `treemux` CLI 与 AI Agent 互控闭环

- **当前状态**：底层能力已就绪（`treemux-helper` 已具备 `capture` / `send` / `layout` / `forward` / `open` / `cp` 与 `--host` 远端路由），但尚未将 `treemux` 软链/安装到用户 `PATH`、未提供 `--autostart` 自动拉起与完整的 `window new` / `split` / `move` / `swap` / `-C CLIENT do ...` 一等 CLI 体验。
- **后续方向**：在设置中增加一键安装 `treemux` CLI 到 `/usr/local/bin`（或 `~/.local/bin`），补齐面向 AI Coding Agent 的高层布局编排子命令与交互式帮助文档。

---

### P2-5：可编程扩展、组网访问与全局资源配额

- **可编程配置与插件**：Rex 支持 `init.lua` 配置、自定义键位模式、`rex.on` 事件钩子与可执行 block 插件；Treemux 当前为静态 JSON 配置 + 原生 SwiftUI 设置页。
- **网络接入模式**：Rex 支持内嵌 Tailscale（`--tailscale` / `tailnet-serve`）以及 WebSocket 跨端/浏览器接入；Treemux 仅支持本地 Unix socket 与 SSH 单主机隧道传输。
- **全局资源上限**：Rex Server 提供 `--max-sessions / --max-blocks / --max-windows / --max-panes` 硬上限防止脚本或 Agent 失控耗尽系统资源；Treemux daemon 目前仅有单连接写缓冲（8 MiB）、单会话重放日志（默认 16 MiB）和离线事件队列（100 条）上限。
