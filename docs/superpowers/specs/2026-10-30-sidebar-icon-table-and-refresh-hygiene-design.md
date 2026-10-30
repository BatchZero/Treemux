# 侧栏流畅度：图标表 + 刷新去噪 — 设计文档

- **日期**: 2026-10-30
- **状态**: 已获用户批准（阶段 1 + 阶段 2；阶段 3 暂不做）
- **分支**: `perf/sidebar-icon-table`

## 1. 问题

项目变多后，侧栏滚动、拖动排序明显卡顿。用户本机数据：35 个工作区（`~` + 8 个本地仓库 + 26 个远程，分 4 个 SSH 分组，其中 lingfeng 组 22 个）；HALO-Drag / CPSTwin.jl 各 7 个 worktree，TaskRunner 5 个。

## 2. 实测根因

测量方法：独立 `swiftc -O -wmo` 基准，直接编译仓库里的 `SidebarIconCatalog.swift` / `SidebarIcon.swift`，种子取自用户真实 `workspace-state.json`（沙箱禁止对运行中的 app 采样，点击/松手的冻结时长为推算值）。

| 路径 | Release 耗时 |
|---|---|
| `randomRepository(preferredSeed:avoiding: [])` 单次（对 4,800 个候选做带字符串运算的打分） | 1.0 ms |
| `sidebarIcon(for:)` 缓存未命中，单行（重算其余 33 个仓库的基础图标 + 1 次打分） | 32 ms |
| 34 个工作区行全部未命中 | 1.1 s |
| `sidebarIcon(for:in:)` 单个 worktree 行（从不缓存；每行重算同级全部 worktree） | 3 个 4.6 ms / 5 个 11 ms / 7 个 12.7 ms |

放大因素：

1. 图标在行的 SwiftUI `body` 里现算（`SidebarNodeRow.swift`），悬停状态变化、滚入视野都会重跑。
2. `saveWorkspaceState()` 同步清空 `sidebarIconCache`，而每次点击（`selectWorkspace`）都会调用它。
3. `sidebarIcon` 里的显式追踪读 `_ = workspaces; _ = workspaceMetadataGeneration`（P1b 迁移 15bc1de 引入）让每次世代递增都重绘全部可见行；`refreshWorkspace` 无条件递增，26 个远程仓库每 30 s 及任意窗口获得焦点时各刷新一次。
4. 点击 worktree 会改 `activeWorktreePath`，它在 coordinator 指纹里 → 整表 `reloadData()`，此时缓存刚被清空。

已排除：拖动时 pasteboard 读取（0.2 µs/次）、reload 后 expandItem 引发保存循环（实测不会重发 didExpand）、等值 rootView 重赋值（SwiftUI 会跳过 body）。

## 3. 目标与非目标

**目标**
- 工作区图标的生成结果与现有算法**逐位一致**（同一 `workspaces` 顺序下）。
- 滚动、悬停、点击、拖动排序、后台刷新时，行 `body` 不再做图标生成。
- 远程刷新没有可见变化时，不触发侧栏重绘、不触发整表重载。
- 运行会话的活动圆点、"current" 徽标保持及时更新。

**非目标**
- 不改图标视觉/算法规则（含"排序后 lingfeng 组少数图标会变"这一既有行为：114/462 种组内移动会改变最多 3 个图标）。
- 不做阶段 3（Equatable 行模型、`moveItem` 替代 `reloadData()`）。
- 不改 git 刷新频率、SSH 机制。

## 4. 方案

### 4.1 阶段 1：图标表

**A. 快速打分器** `Treemux/Domain/SidebarIconScorer.swift`（新文件，`nonisolated enum`）
- 启动时把 60 个符号、40 个调色板、2 种填充映射为整数索引，预计算每个候选的 `stableHash("symbol|palette|fill")`。
- 每次调用：O(existing) 统计频次/最近 3 个 → 按轴计算分项 → 单遍扫描 4,800 个候选，按 (score 最大, `mix64(seed ^ candidateHash)` 最小) 选优。
- 与旧实现的等价性：同一打分规则与同一 tie-break（旧实现 `sorted` 后取 first ⇔ 取 rank 最小）；不在目录里的符号（如用户自定义 `star.fill`）只计入调色板频次，与旧实现一致。
- 原型实测：3,092 个用例 0 差异，单次 27 µs（79×）。
- `SidebarItemIcon.randomRepository(preferredSeed:avoiding:)` 改为调用它；旧实现保留为 `referenceRandomRepository(preferredSeed:avoiding:)`（internal），只供等价性测试作参照。

**B. 工作区图标批量构建**（`WorkspaceStore`）
- 新增私有 `workspaceIconTable: [UUID: SidebarItemIcon]?`，缓存失效点仍是 `saveWorkspaceState()`（同步清空，遵守 P3 约束）。
- 首次读取时一次性构建：先算每个仓库的基础图标（`workspaceIcon ?? 基础生成`，每个只算一次），再对每个无覆盖的仓库用"其余仓库基础图标（按 `workspaces` 顺序）"打分。34 个共约 1.6 ms。
- `sidebarIcon(for:)` 改为查表；未命中（表构建后新增的工作区）回退单个计算并写入表。

**C. worktree 图标按工作区缓存**
- 新增私有 `worktreeIconTables: [UUID: (key: WorktreeIconKey, icons: [String: SidebarItemIcon])]`。
- `WorktreeIconKey` = 工作区 `repositoryRoot`/`name` + 每个 worktree 的 (path, branch) + `worktreeIconOverrides`；key 不变直接返回，变了才重建。key 自带校验，不依赖额外失效点。
- **顺序修正**：`generatedWorktreeIcons` 的"已分配图标"列表改为按排序后的 id 顺序累积（原来是 `Array(dict.values)`，顺序每次启动随机，导致 5 个以上 worktree 的仓库每次启动图标都可能变）。修正后跨启动稳定；这些仓库的 worktree 图标会变一次。

**D. 去掉 `sidebarIcon` 的显式追踪读**
- 删除 `sidebarIcon(for:)` / `sidebarIcon(for:in:)` 里的 `_ = workspaces; _ = workspaceMetadataGeneration`。侧栏刷新的权威路径是 coordinator 的指纹 + 重新 apply（`SidebarNodeRow` 注释已写明）；行内读到的 `workspace.workspaceIcon` / `worktreeIconOverrides` / `worktrees` 仍会被 Observation 自动追踪，图标改动照样即时生效。
- `remoteWorkspaceGroups` 的追踪读保留（它服务的是 `updateNSView`，不是行）。

### 4.2 阶段 2：刷新去噪

**E. `refreshWorkspace` 只写变化的值**
- `currentBranch`、`worktrees`（`WorktreeModel` 增加 `Equatable`）、`repositoryStatus`（增加 `Equatable`）只在不等时赋值。
- 只有 `currentBranch` 或 `worktrees` 变化时才 `workspaceMetadataGeneration += 1`；`workspaceStructureDidChange?()` 同理（它内部已按签名去重，这里只是省一次签名计算）。
- watcher 重建保持不变（worktree 路径集合可能变化）。

**F. 运行会话的显式信号**
- `WorkspaceModel` 新增被观察的 `private(set) var sessionActivityRevision: Int`；`tabControllers` 增删（创建控制器、`closeTab`、`cleanupRemovedWorktrees`、`terminateAllSessions`）时递增。
- `WorkspaceOutlineSidebar.updateNSView` 显式读取所有侧栏工作区的 `sessionActivityRevision`；`SidebarCoordinator.apply` 在数据未变时，如果某个可见行的活动指示变化，只刷新可见行（已有 `refreshVisibleRows`，且等值行 SwiftUI 会跳过 body）。
- 背景：现在活动圆点"能更新"是因为别的原因（世代递增等）触发了 apply；E 让世代递增变少后必须补上这条信号。

**G. "current" 徽标与指纹**
- `activeWorktreePath` 从 `dataFingerprint` 移除；行改为接收 `isCurrentWorktree: Bool` 值参数（coordinator 计算）。
- `apply` 每次都会走 `synchronizeSelection` → `refreshVisibleRows`，所以徽标随选择同步刷新；`activeWorktreePath` 是 `@ObservationIgnored`，不能靠观察。
- 点击 worktree 不再整表 `reloadData()`。

## 5. 约束（必须遵守）

- `saveWorkspaceState()` 开头的缓存清理保持同步，是唯一失效点；不要把清理挪进防抖。
- 侧栏 `NSHostingView` 子树禁止任何 `@EnvironmentObject` / `.environment` 注入（闪退 678fda8）；新参数一律值传递。
- 所有用户可见字符串走 `LocalizedStringKey` 并补 `zh-Hans`（本次预计无新增字符串）。
- 颜色走主题 token（本次不新增颜色）。
- 新增 `.swift` 文件后运行 `xcodegen generate` 前，先把 `project.yml` 的 `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` 同步为 pbxproj 当前值（0.0.29 / 29），否则版本会回退。

## 6. 测试

- **等价性**：快速打分器 vs `referenceRandomRepository`，覆盖真实风格种子、空串/空白、语义关键词、中文、随机种子 × 随机 avoid 列表（含目录外符号），要求 0 差异。
- **批量表**：`sidebarIcon(for:)` 结果 == 旧公式（逐个计算）的结果；覆盖本地/远程/带覆盖的兄弟仓库。
- **worktree 缓存**：同一输入多次调用结果相同；改 branch / 增删 worktree / 设覆盖后结果更新；结果与输入字典的插入顺序无关。
- **刷新去噪**：对同一快照重复 merge 不递增世代、不重写 `worktrees`；branch 变化时递增。
- **活动信号**：创建会话控制器 / 关闭 tab 时 `sessionActivityRevision` 递增。
- **指纹**：仅 `activeWorktreePath` 变化时指纹不变。
- 现有缓存失效测试（`WorkspaceStoreIconCacheTests`）全部继续通过。
- 最后用户在调试构建里做 GUI 冒烟：滚动、悬停、拖动排序、点击 worktree、开关终端看活动圆点、切主题、改图标。

## 7. 风险

- 去掉追踪读后，若某处图标输入在 `saveWorkspaceState()` 之外被修改，表可能短暂陈旧。现有约定（`WorkspaceStore.workspaces` 注释）已要求这些输入的修改都走 `saveWorkspaceState()`；worktree 表自带 key 校验不受影响。
- worktree 图标在修正顺序后会变一次（一次性、可接受，换来跨启动稳定）。
