# Treemux 视觉升级设计规格与实施计划（Light 默认 / Dark 可选）

| 项 | 值 |
|---|---|
| 日期 | 2026-12-01 |
| 作者 | 设计会议主笔（design lead） |
| 状态 | 定稿 v1，可直接进入实施 |
| 输入 | 6 份专家简报（color / terminal / layout / component / motion / platform）+ 6 份互评 |
| 参照 | Rex 0.1.0 Merino Light/Dark（`/tmp/rex-merino.json`）、GitHub Primer primitives（`/tmp/primer-*-flat.json`）、Apple HIG、本机 macOS 27.2.1 实测 |
| 代码基线 | `/Users/yanu/Documents/code/Terminal/treemux`，部署目标 macOS 15.0，Ghostty 1.4.0（`docs/build_ghostty.md:14`） |

本文所有对比度均为 WCAG 2.x 相对亮度公式现算（`L = 0.2126R+0.7152G+0.0722B`，阈值 0.03928），与专家数值逐一复核过；与专家数值不一致处以本文为准。代码行号均已在本机核对。

---

## 0. 决策摘要（TL;DR）

| # | 决策 | 结论 |
|---|---|---|
| 1 | 配色基线 | **Rex Merino 最小适配**：5 个表面、2 级边框、双蓝 accent、叠加层模型、终端 ANSI 原值照搬；只改 2 个文字色（+4/255 达 WCAG）、hover alpha 4.1%→5%、焦点环实线、cursorText = 背景 |
| 2 | 主题架构 | 删 YAML/ThemeLoader/Yams；`BuiltInThemes.light / .dark` 两个 Swift 字面量；`AppSettings.appearance` 升级为 `AppearanceMode { light, dark, system }`，新装默认 `.light`，**所有老用户升级后落地 `.light`** |
| 3 | 侧边栏选中 | **raised 实心面（#fafbfc / #1e2023）+ 1pt 柔和阴影，无描边，文字不变色**（layout 对 Rex 的像素实测）；hover = 文字色 5% 叠加；选中态搬进 SwiftUI 层 |
| 4 | 主 Tab 语法 | **透明底 + 选中文字 semibold + 2pt `accent` 下划线**（Chrome/Linear/Primer UnderlineNav 语法）；子 Tab / 文件树 = `selected` 8% 淡填充；不再有"卡片 + 下划线"双隐喻 |
| 5 | 终端 | bg `#ffffff` / `#0d1117`；cursor ≡ `accentSolid`（`#0969da` / `#2f81f7`）；selection 反色式；**`minimum-contrast = 3.0` 两态**；`palette-generate = true` 两态，`palette-harmonious` 仅浅色 |
| 6 | 形状 | 对齐 macOS 系统刻度：高度 16/20/24/28/36、圆角 4/6/8/12/16、间距 4pt 网格、字号 ≥ 10pt；胶囊只给 hero CTA |
| 7 | 动效 | 新增 `Motion` token：hover 进 120 / 出 80ms easeOut；位移 spring 0.25；大面积 240ms；Reduce Motion 改等时长 crossfade；状态徽章不脉冲（2026-05 决策不变） |
| 8 | Liquid Glass | 只属于导航层：工具栏交系统（三组、不 tint、不加 ButtonStyle）；`refreshFullScreenTitlebar` 在 macOS 26+ 直接 return；内容层不用 glass；命令面板不透明 `raised` |
| 9 | 外观设置 | 三张预览卡 Light / Dark / Auto（即时预览 + Cancel 回滚），保留 Save-Cancel 草稿模型；v1 支持"跟随系统" |
| 10 | 范围 | Phase A（本版必做）：主题架构 + 两套 token + 设置页 + 按钮/Tab/侧边栏/pane 形状与 hover 动效 + 字体/间距/圆角 token。Phase B：Tab 栏常显并合并 pane header、侧边栏单行化、pane 画布模型、Sheets 系统色迁移。Phase C：Rex 式三级树 IA、主题切换遮罩、设置即时生效 |

---

## 1. 设计原则

1. **两套皮肤、一个结构。** Light 与 Dark 使用同一个 `ThemeUIColors` 结构、同一组 token 名、同一组叠加 alpha（3%/5%/8%/12%）、同一组尺寸 token；只有 hex 不同。这样它们必然是"同一个产品的两种皮肤"，并用单元测试把对比度不变量钉死（§2.9）。
2. **Rex Merino 为基线，只在有数值依据处偏离。** 表面、边框、双蓝 accent、叠加层模型、终端 ANSI 全部取 Rex 值。偏离共 5 处，每处都有对比度或可读性依据：`textSecondary`、`textMuted` 微调（Rex 原值在 sidebar/raised 上 4.49/4.50 不达 4.5）、hover alpha 4.1%→5%（Rex 原值在 sidebar 上只有 1.08:1）、焦点环实线（Rex 18% 光环只有 1.29:1）、`cursorText` = 背景（Rex 的 #b6d8ff 对 cursor 仅 3.52）。
3. **形状落在 macOS 系统刻度上。** 控件高度只允许 16/20/24/28/36（component 实测 NSButton 与 SwiftUI `.bordered/.borderedProminent/.glass` 完全一致）；圆角只允许 4/6/8/12/16/pill（Radix `--radius-1..6` 同构）；间距落在 4pt 网格；字号下限 10pt（HIG macOS "Minimum size 10 pt"）。Pill 38 / Utility 32 / 选中条 r10+1.25pt 描边 / Spacing.md=17 全部废除。
4. **一个层级一种语法。** 侧边栏 = 面（raised 卡片），主 Tab = 线（2pt accent 下划线），子 Tab / 文件树 / 列表行 = 淡填充（`selected` 8%），按钮 = 圆角矩形（胶囊只给 hero CTA）。禁止同屏出现两种"选中"隐喻。
5. **accent 经济性。** 蓝只出现在：primary 按钮填充、主 Tab 下划线、键盘焦点环、未读铃铛、链接/文件夹图标。所有"选中"一律中性色，让蓝色始终意味着"可交互 / 当前动作"，而不是"当前位置"。
6. **动效只做反馈与连续性。** hover/press 淡入淡出（120/80ms）、Tab 下划线位移（spring 0.25）、大面积出现（240ms）。不做装饰动画；状态徽章/活动点不脉冲（`AgentStatusBadge.swift:12` 2026-05 决策）；终端文本、滚动、系统 sheet/menu/popover/toolbar 不重复动画。
7. **颜色只走 token，系统容器允许系统色。** 主题表面上一律 `theme.*`；工具栏（系统玻璃）、`Form .grouped` 背景、NSMenu、alert、tooltip 保留系统绘制。主题 token 背景上禁止 `.tertiary`；`textMuted`（3.1–3.8:1）只用于图标、占位符、禁用态，不用于任何要读的文字。

---

## 2. 色彩系统

### 2.1 与 Rex Merino 的关系总述

| 维度 | 处理 |
|---|---|
| 表面（window/sidebar/raised/pane/terminal） | **原值**。Rex 自调的蓝调灰（R−B = −3…−6），与 accent 同族（Radix "natural pairing"）。当前 Treemux 的暖纸底（#F9F7F3 / #F3F0E8）全部废弃 |
| 边框 hairline / borderStrong | **原值** |
| accent 双蓝（文字 `#0667d8` / 填充 `#0969da`；深色 `#3485fa` / `#2f81f7`） | **原值**。两态同色相（实算 H 212–216°），与终端 ansi[4]、cursor 同族 |
| hover / selected / control 叠加层 | **模型原值，alpha 调整**：Rex 1.9/4.1/7.9 → 3/5/8，并新增 pressed 12%（§2.3） |
| textSecondary / textMuted | **微调**：#696d71→#666a6f、#878a8e→#83878b；深色 #82878c→#868b90、#666a6f→#6b6f74（每通道 ≤6/255，肉眼不可辨） |
| 语义容器色 | **原值**（Rex 去饱和版，浅色 L*≈93–94、深色 L*≈12–14；不用 Primer 的 #fff8c5 亮黄） |
| 焦点环 | **改实线** `accent` 原值；Rex 的 18%/20.6% 光环不进 token（YAGNI） |
| 侧边栏选中 | **raised 面填充**（layout 2026-12-01 对 Rex 活跃窗口 screencapture 实测：选中行 #fafbfc = `--super-raised`，四周 1–2px 柔和阴影，无描边、无 accent） |
| 终端 | 见 §3：bg/fg/ANSI/cursor 原值；cursorText、selection 按 §3.3 |

### 2.2 UI token 总表

存储格式：不透明色 `#RRGGBB`，叠加层 `#RRGGBBAA`（`Color+Hex.swift:29-33` 已支持 8 位）。AppKit 侧一律 `NSColor(srgbRed:green:blue:alpha:)` 构造（`TextEditorView.swift:348-357` 已记录 dynamic/P3 colorspace 在 `withAlphaComponent` 上的坑）。

| Token（camelCase） | 浅色 | 深色 | 用途 | 与 Rex 的关系 |
|---|---|---|---|---|
| `window` | `#f6f7f9` | `#0c0e11` | 画布：NavigationSplitView detail 背景、窗口 backgroundColor、Tab 栏轨道、标题栏 | 原值 `--super-bg` |
| `sidebar` | `#eceef2` | `#131519` | 侧边栏底色（含设置页 `List(.sidebar)`） | 原值 `--super-sidebar`（L* 94.05 / 6.73，比画布 ∓3.3 / ±2.8） |
| `raised` | `#fafbfc` | `#1e2023` | 浮起表面：命令面板、popover、secondary 按钮填充、**侧边栏选中面** | 原值 `--super-raised` |
| `pane` | `#f8f9fb` | `#0f1319` | pane 头部、文件浏览器 chrome、编辑器背景 | 原值 `--super-pane`；`paneHeader`/`tabBar` 并入 |
| `hairline` | `#e7e9eb` | `#2e3135` | 结构性分隔线、pane 卡片 1px 描边、禁用按钮描边 | 原值 `--super-border`（访问器 `dividerColor` 保留为别名） |
| `borderStrong` | `#d1d2d5` | `#424549` | 交互组件边框：secondary 按钮、输入框、浮起卡片外框 | 原值 `--super-border-strong` |
| `control` | `#1F232808` | `#E6EDF308` | 3% 叠加：badge-count/kbd 底、分隔把手底、次级控件底 | Rex `--super-control` 1.9%/2.1% → 3% |
| `hover` | `#1F23280D` | `#E6EDF30D` | 5% 叠加：所有行/Tab/图标按钮 hover | Rex 4.1%/4.2% → 5% |
| `selected` | `#1F232814` | `#E6EDF314` | 8% 叠加：子 Tab chip、文件树行、开关"选中态" | Rex 7.9%/7.3% → 8% |
| `pressed` | `#1F23281F` | `#E6EDF31F` | 12% 叠加：secondary/ghost/iconOnly 按下 | 新增 |
| `textPrimary` | `#1f2328` | `#e6edf3` | 正文、选中行文字、图标默认色 | 原值 |
| `textSecondary` | `#666a6f` | `#868b90` | 次级文字：分支名、cwd、eyebrow、代码注释、Tab 默认文字 | Rex #696d71 / #82878c，sidebar 4.49→4.69、raised 4.50→4.75 |
| `textMuted` | `#83878b` | `#6b6f74` | 仅图标、占位符、禁用态、装饰点 | Rex #878a8e / #666a6f，sidebar 2.99→3.12、raised 3.00→3.23 |
| `accent` | `#0667d8` | `#3485fa` | 文字/图标/链接/指示条/焦点环 | 原值（比 Primer #0969da 更暗，sidebar 4.59 vs 4.47） |
| `accentSolid` | `#0969da` | `#2f81f7` | 实心填充：primary 按钮、终端 cursor | 原值 `--super-accent-solid` |
| `onAccent` | `#ffffff` | `#0d1117` | accentSolid 上的文字 | 原值（深色态亮蓝上深字 5.05；白字只有 3.75） |
| `accentContainer` | `#e6effc` | `#142134` | tmux 徽章、命令面板选中行、编辑器选区 | 原值 `--super-accent-container` |
| `onAccentContainer` | `#0667d8` | `#3485fa` | accentContainer 上的文字/图标 | 原值（对比 4.60 / 4.54） |
| `focusRing` | `#0667d8` | `#3485fa` | 自绘可聚焦控件的键盘焦点环、分屏聚焦 pane 边框 | Rex 18% 光环 → 实线 |
| `success` | `#116329` | `#3fb950` | 成功状态文字/点 | 原值 |
| `successContainer` | `#e5ede6` | `#16281f` | "current" 徽章底 | 原值 |
| `warning` | `#9d5c00` | `#d29922` | 警告文字/点 | 原值（Rex 把 Primer 的深棕 #4d2d00 提亮到 L* 0.31，是正确修正） |
| `warningContainer` | `#f5ede5` | `#272420` | 警告徽章底 | 原值 |
| `danger` | `#cf222e` | `#ff7b72` | 错误文字、destructive 按钮文字 | 原值 |
| `dangerContainer` | `#ffe9e7` | `#2e2125` | destructive hover 底、错误徽章底 | 原值 |

Alpha 字节：3% = `0x08`，5% = `0x0D`，8% = `0x14`，12% = `0x1F`。两态 alpha 字节完全相同。

### 2.3 叠加层规则

- **叠加而非固定 hex**：一个 token 服务所有表面（sidebar #eceef2、pane、raised、系统材质），hover→selected 过渡可被 SwiftUI 对 opacity 线性插值。实算（文字色叠在各表面上）：

| 叠加 | 浅色 sidebar | 浅色 window | 浅色 raised | 浅色 pane | 深色 sidebar | 深色 window | 深色 raised | 深色 pane |
|---|---|---|---|---|---|---|---|---|
| control 3% | #e6e8ec (1.056) | #eff0f2 (1.064) | #f3f4f5 (1.063) | #f1f2f4 (1.063) | #1a1c20 (1.071) | #131518 (1.057) | #24262a (1.077) | #161a20 (1.067) |
| hover 5% | #e2e4e8 (1.096) | #ebecee (1.103) | #eff0f1 (1.101) | #edeef0 (1.102) | #1e2024 (1.120) | #17191d (1.098) | #282a2e (1.136) | #1a1e24 (1.113) |
| selected 8% | #dcdee2 (1.160) | #e5e6e9 (1.164) | #e9eaeb (1.163) | #e7e8ea (1.164) | #24262a (1.206) | #1d1f23 (1.171) | #2e3033 (1.234) | #20242a (1.195) |
| pressed 12% | #d3d5d9 (1.265) | #dcdde0 (1.267) | #dfe1e2 (1.266) | #dedfe1 (1.266) | #2d2f34 (1.364) | #27292c (1.325) | #36393c (1.405) | #292e34 (1.361) |

  四个表面上对比一致（±0.02），两模式视觉等价。
- **SwiftUI 实现**：始终渲染背景 shape，动画作用在 `.opacity` 上，不在 fill color 上（插值严格线性，GPU 成本最低）。`hoverLayer.opacity = (isHovered && !isSelected) ? 1 : 0`；`selectedLayer` 独立。
- **替换清单**：`textPrimary.opacity(0.05/0.06/0.08)`（`WorkspaceTabBarView.swift:266-267`、`FileSubTabBarView.swift:192`、`FileTreePanelView.swift:497-499`）与 `sidebarSelection.opacity(0.3)`（`SidebarNodeRow.swift:137/204`，合成后仅 1.04）全部改 `theme.hover / theme.selected`。
- **不新增** `sidebarHover` 等表面专属 token；**不新增** `scrollbar / scrollbarHover`（系统 overlay scroller 不读主题，无消费者）。

### 2.4 对比度校验表（实算）

顺序：window / sidebar / raised / pane / terminal。

| | Rex 原值 | **Treemux 定稿** |
|---|---|---|
| Light textPrimary #1f2328 | 14.74 / 13.60 / 15.25 / 15.00 / 15.80 | 同 |
| Light textSecondary | #696d71：4.87 / **4.49 ✗** / 5.03 / 4.95 / 5.22 | #666a6f：5.08 / **4.69** / 5.26 / 5.17 / 5.45 |
| Light textMuted | #878a8e：3.23 / **2.99 ✗** / 3.35 / 3.29 / 3.47 | #83878b：3.38 / **3.12** / 3.49 / 3.43 / 3.62（仅图标/禁用） |
| Light accent | 4.97 / 4.59 / 5.15 / 5.06 / 5.33 | 同（若用 Primer #0969da：sidebar 4.47 ✗，故保留 Rex 值） |
| Light onAccent on accentSolid | 5.19 | 同（当前 Treemux #EA2804 + 白字只有 4.37 ✗） |
| Light accent on accentContainer | 4.60 | 同 |
| Light success / warning / danger on window | 6.90 / 4.94 / 5.00 | 同（当前 Light success #2B9A66 = 3.32 ✗、warning #B5670A = 4.00 ✗） |
| Light 同上 on 各自 container | 6.19 / 4.57 / 4.61 | 同 |
| Dark textPrimary #e6edf3 | 16.36 / 15.47 / 13.82 / 15.76 / 16.02 | 同 |
| Dark textSecondary | #82878c：5.33 / 5.04 / **4.50** / 5.14 / 5.22 | #868b90：5.62 / 5.32 / **4.75** / 5.42 / 5.51 |
| Dark textMuted | #666a6f：3.55 / 3.36 / **3.00** / 3.42 / 3.48 | #6b6f74：3.82 / 3.61 / **3.23** / 3.68 / 3.74 |
| Dark accent | 5.41 / 5.12 / 4.57 / 5.22 / 5.30 | 同 |
| Dark onAccent #0d1117 on #2f81f7 | 5.05 | 同（白字 3.75 ✗，所以深色态必须用深字） |
| Dark accent on accentContainer | 4.54 | 同 |
| Dark success / warning / danger on window | 7.61 / 7.66 / 7.66 | 同；on container 6.09 / 6.12 / 6.12 |
| focusRing vs pane / terminal | Rex 光环 1.29 ✗ | 实线：Light 5.06 / 5.33；Dark 5.22 / 5.30 |
| 表面间 | — | Light：raised/sidebar 1.121、pane/window 1.018、terminal/window 1.072、hairline/terminal 1.217、hairline/pane 1.155、borderStrong/window 1.41；Dark：raised/sidebar 1.119、raised/window 1.184、terminal/window 1.021、hairline/terminal 1.448、borderStrong/window 2.01 |

**文字层级规则**：任何要读的文字 ≥ 4.5 → 只能用 `textPrimary` / `textSecondary` / `accent` / 语义色；`textMuted`（3.1–3.8）禁止用于 cwd、eyebrow、代码注释、footer 说明。

### 2.5 ThemeUIColors 新旧字段映射

| 旧字段 | 现状使用处 | v2 处理 | 新值 Light / Dark |
|---|---|---|---|
| accent | 文字/图标/指示条/实心按钮/光标 混用 | **保留**，语义收窄为"文字与图标 accent" | #0667d8 / #3485fa |
| accentOnDark | 0 处 | **删除** | — |
| onAccent | | 保留 | #ffffff / #0d1117 |
| window | | 保留 | #f6f7f9 / #0c0e11 |
| sidebar | | 保留 | #eceef2 / #131519 |
| pane | | 保留 | #f8f9fb / #0f1319 |
| paneHeader | 4 处（终端头 ×3、编辑器行高亮 `TextEditorView.swift:295`） | **并入 pane**；编辑器行高亮改 `control` | → pane |
| tabBar | 2 处 | **并入 pane**（Tab 栏轨道实际透明，露出 window） | → pane |
| statusBar | 0 处 | **删除** | — |
| selection | 侧边栏选中 + Tab 选中 混用 | **删除**（侧边栏改 raised 面，Tab 改下划线，子 Tab/file tree 用 `selected`） | — |
| selectionStroke | 2 处（AppKit 1.25pt 描边） | **删除** | — |
| hairline | `dividerColor` 40 处 | 保留 | #e7e9eb / #2e3135 |
| textPrimary / textSecondary / textMuted | | 保留 | 见 §2.2 |
| success / warning / danger | | 保留 | 见 §2.2 |
| — | | **新增** raised, borderStrong, control, hover, selected, pressed, accentSolid, accentContainer, onAccentContainer, focusRing, successContainer, warningContainer, dangerContainer | 见 §2.2 |
| `Codable` | YAML 解码 | **删除**（`Theme` / `ThemeUIColors` / `ThemeTerminalColors` 均去 Codable；`validate()` 保留并覆盖新字段） | — |
| `Theme.author` | 自定义主题元数据 | **删除** | — |

不新增 `*-solid / *-on-solid`（无 success/warning 实心按钮）、`info`（与 accent 同源，无消费者）、`accentBorder`（无消费者）、`selection/selectionForeground`（无消费者）、`scrollbar*`、`focusRingOuter`。

### 2.6 ThemeManager 访问器映射

| 旧访问器 | 新实现 |
|---|---|
| `sidebarBackground` | `Color(hex: ui.sidebar)` |
| `sidebarForeground` | `textPrimary` |
| `sidebarSelection` | **删除**；侧边栏选中用 `raisedColor`，hover 用 `hoverColor` |
| `tabBarBackground` / `paneHeaderBackground` | `paneBackground`（别名过渡，调用点逐个迁到 `paneBackground`） |
| `dividerColor` | `hairlineColor`（别名保留） |
| `accentColor` / `onAccentColor` | 不变 |
| `statusBarBackground` | 删除 |
| `textPrimary/Secondary/Muted`、`success/warning/dangerColor` | 不变 |
| `shellAccent`（`ThemeManager.swift:145`，0 调用点） | 删除 |
| `sidebarSelectionFillNS` / `sidebarSelectionStrokeNS` | 删除（`SidebarRowView` 退化为空壳） |
| `windowAppearance` | `system` → `nil`；否则 `.aqua` / `.darkAqua` |
| — | **新增** `raisedColor, borderStrongColor, controlColor, hoverColor, selectedColor, pressedColor, accentSolidColor, accentContainerColor, onAccentContainerColor, focusRingColor, successContainerColor, warningContainerColor, dangerContainerColor` |

### 2.7 系统语义色迁移（64 处 `.secondary/.tertiary/.primary`）

全量替换（component 的"同进同退"原则：若只换一半，同一 Sheet 里会出现"两种灰"）。分布：SettingsSheet 23、RemoteDirectoryBrowser 12、SSHServerEditSheet 6、OpenProjectSheet 4、EmptyTabStateView 3、BinaryInfoView 3、SidebarIconCustomizationSheet 2、FileViewerPanelView 2、FileTreePanelView 2、WorkspaceTabBarView / TerminalPaneView / AgentStatusBadge / SSHRawConfigSheet / TextEditorView / LargeFileConfirmView / FileSubTabBarView 各 1。

| 系统色 | 替换为 | 规则 |
|---|---|---|
| `.primary` | 保留 | black@85% / white@85%，与 textPrimary ΔL* ≈ 0–2 |
| `.secondary`（aqua black@50% → Rex 画布上 #7b7c7c 3.91 ✗） | 文字 → `theme.textSecondary`；图标 → `theme.textSecondary` | |
| `.tertiary`（1.87 / 2.18 ✗） | 文字 → `theme.textSecondary`；图标/占位 → `theme.textMuted` | 主题表面上禁止 `.tertiary` |
| `Color.secondary`（`SettingsSheet.swift:488` 未选中单选） | `theme.textMuted`（图标） | Phase A |
| `.red`（`SettingsSheet.swift:541`） | `theme.dangerColor` | Phase A |
| `.orange`（`SettingsSheet.swift:549`） | `theme.warningColor` | Phase A |
| `.green/.orange/.accentColor`（`SidebarInfoBadge.swift:22-32`） | `successColor / warningColor / accentColor` + 对应 `*Container` | Phase A |
| `NSColor.systemPink/Blue/Teal/Orange/Red`（`TextEditorView.swift:305-313`） | `CodeHighlightTheme.resolvedHex(ansi:ui:)` 同一张表 | Phase A |

例外（允许系统色）：工具栏玻璃胶囊、`Form .grouped` 背景（系统材质 white / #1e1e1e ≈ raised）、NSMenu、alert、tooltip、`.help`。`Form .grouped` 背景本次不接管；设置页 `List(.sidebar)` 用 `.scrollContentBackground(.hidden)` + `.background(theme.sidebarBackground)` 接管（Phase A）。

### 2.8 accent 换蓝后的影响清单

| 位置 | 处理 | Phase |
|---|---|---|
| 主 Tab 下划线（`WorkspaceTabBarView.swift:268`、`FileSubTabBarView.swift:194`） | 主 Tab 改 2pt `accent`；子 Tab 去下划线改 `selected` chip | A |
| `SidebarRowView.swift:15-19` 描边 + `sidebarSelectionStrokeNS` | 删除；选中改 raised 面 | A |
| tmux 徽章（`TerminalPaneView.swift:176`） | `accentContainer` 实心 + `onAccentContainer` 文字，r4 高 16 | A |
| 命令面板选中行（`CommandPaletteView.swift:256`） | `accentContainer` + 图标 `accent` | A |
| 编辑器选区（`TextEditorView.swift:296`） | `accentContainer` 实心 | A |
| `fileIconTint(.folder)` = accent | 文件夹图标变蓝（Finder 惯例）；选中行是 raised 面，无需切色 | A |
| `TabActivityDot(.working)` / dirty dot / `AgentStatusGlyph` workingRing | 变蓝；**不脉冲** | A |
| `MainWindowView.swift:83` gear 激活态 | 删除激活态 tint（设置是模态 sheet） | A |
| `PillButtonStyle` | → `TreemuxButtonStyle(kind: .hero)`，填充 `accentSolid` | A |
| `UtilityButtonStyle activeTint` | → `kind: .secondary` 描边 + `textPrimary` 文字；无激活态 tint | A |
| `TabGroupEyebrow` | `textSecondary`，10pt semibold SF 大写 tracking 0.4；Phase B 去文字只留 kind 图标 | A / B |
| `CodeHighlightTheme.resolvedHex` | 自动变 GitHub 风格；`comment` 改 `ui.textSecondary` | A |
| 终端 cursor / selection | 见 §3.3 | A |

### 2.9 单元测试不变量（写入 `TreemuxTests/BuiltInThemesTests.swift`）

对 `BuiltInThemes.all` 每个 Theme 断言：

1. `validate()` 通过；`terminal.ansi.count == 16`；`id` 为 `"treemux-light"` / `"treemux-dark"`。
2. 叠加 token 为 8 位 hex，且两态 alpha 字节相同：control `0x08`、hover `0x0D`、selected `0x14`、pressed `0x1F`。
3. `textSecondary` 在 window/sidebar/raised/pane/terminal 5 个背景上 ≥ 4.5；`textMuted` ≥ 3.0。
4. `onAccent` on `accentSolid` ≥ 4.5；`accent` 在 5 个背景上 ≥ 4.5；`accent` on `accentContainer` ≥ 4.5。
5. `success/warning/danger` 在 window 与各自 container 上 ≥ 4.5。
6. `raised` vs `sidebar` ≥ 1.10；`hairline` vs terminal ≥ 1.20；`hover` vs sidebar ≥ 1.08；`selected` vs sidebar ≥ 1.15。
7. 终端：浅色 16 色在 background 上 ≥ 3.0 且 0–7 ≥ 4.5；深色除 ansi[0] 外 ≥ 4.0；cursor on background ≥ 4.5；selectionText on selection ≥ 10。

---

## 3. 终端配色

### 3.1 ThemeTerminalColors 两套完整表

**treemux-light（背景 #ffffff）**

| 字段 | 值 | 对比度 |
|---|---|---|
| foreground | `#1f2328` | 15.80 |
| background | `#ffffff` | — |
| cursor | `#0969da` | 5.19（≡ accentSolid ≡ ansi[4]） |
| cursorText | `#ffffff` | 5.19（对 cursor） |
| selection | `#1f2328` | 15.80（对 selectionText） |
| selectionText | `#ffffff` | — |

**treemux-dark（背景 #0d1117）**

| 字段 | 值 | 对比度 |
|---|---|---|
| foreground | `#e6edf3` | 16.02 |
| background | `#0d1117` | — |
| cursor | `#2f81f7` | 5.05（≡ accentSolid；Rex 原值） |
| cursorText | `#0d1117` | 5.05（对 cursor） |
| selection | `#e6edf3` | 16.02 |
| selectionText | `#0d1117` | — |

### 3.2 ANSI 16 色与对比度

| idx | 名称 | 浅色 hex | 对 #ffffff | 深色 hex | 对 #0d1117 |
|---|---|---|---|---|---|
| 0 | black | `#24292f` | 14.65 | `#484f58` | 2.28 |
| 1 | red | `#cf222e` | 5.36 | `#ff7b72` | 7.51 |
| 2 | green | `#116329` | 7.39 | `#3fb950` | 7.45 |
| 3 | yellow | `#9d5c00` | 5.30 | `#d29922` | 7.50 |
| 4 | blue | `#0969da` | 5.19 | `#58a6ff` | 7.49 |
| 5 | magenta | `#8250df` | 5.05 | `#bc8cff` | 7.51 |
| 6 | cyan | `#1b7c83` | 4.93 | `#39c5cf` | 9.07 |
| 7 | white | `#6e7781` | 4.55 | `#b1bac4` | 9.63 |
| 8 | bright black | `#57606a` | 6.39 | `#6e7681` | 4.12 |
| 9 | bright red | `#a40e26` | 7.87 | `#ffa198` | 9.74 |
| 10 | bright green | `#1a7f37` | 5.08 | `#56d364` | 9.82 |
| 11 | bright yellow | `#c47a00` | 3.43 | `#e3b341` | 9.72 |
| 12 | bright blue | `#218bff` | 3.39 | `#79c0ff` | 9.73 |
| 13 | bright magenta | `#a475f9` | 3.24 | `#d2a8ff` | 9.72 |
| 14 | bright cyan | `#3192aa` | 3.61 | `#56d4dd` | 10.69 |
| 15 | bright white | `#8c959f` | 3.04 | `#ffffff` | 18.92 |

**浅色 bright 行决策：采用 Rex 原值。** 理由：(a) 用户要"和 Rex 一样"，fidelity 优先；(b) Ghostty 1.2.0 起 `bold-is-bright` 已废弃（文档核实），`ls` 的目录/符号链接渲染为 bold normal blue/cyan（5.19 / 4.93），bright 行不再是 `ls` 主路径；(c) 最低 3.04 ≥ 3.0，与 `minimum-contrast = 3.0` 兼容，默认背景上 0 个颜色会被替换。压暗表（`#a06f00 #1f6feb #9559ee #258598 #818b98`，最低 3.45）作为**备选**保留，触发条件见 §10。深色 = GitHub Dark 原值，一格不改（除 black 外全部 ≥ 4.12，六个主色统一 7.45–7.51）。

### 3.3 cursor / cursorText / selection

- **cursor ≡ accentSolid**：浅 `#0969da`、深 `#2f81f7`（Rex 原值，5.19 / 5.05）。规则简单、可测试，且与 primary 按钮同色。默认 `cursor-style = bar`（`AppSettings.swift:159`），shell integration 在提示符处强制 bar，2pt 竖线在 5:1 下清晰。terminal 专家的深色 `#58a6ff`（7.49）是可接受的替代，但会破坏 "cursor ≡ accentSolid" 规则，不采用。
- **cursorText = 终端背景**（`#ffffff` / `#0d1117`）：block 光标 = "反白一格"，对 cursor 5.19 / 5.05。Rex 的 #b6d8ff / #eff8ff 对 cursor 仅 3.52 / 3.49，不采用。bar 下 cursorText 不生效。
- **selection 反色式**（Rex / Ghostty 默认）：浅 `#1f2328` 底 `#ffffff` 字（15.80）、深 `#e6edf3` 底 `#0d1117` 字（16.02）。Ghostty 1.4.0 设了 `selection-background/foreground` 后无条件替换被选 cell 的底/字（含反白 cell），不依赖 `minimum-contrast`，零代码改动。这是终端里最显眼的变化，发版说明需预告。tint 式（`#cee1f8` / `#264f78` + `selection-foreground = cell-foreground`）为备选，需 `GhosttyTerminalConfig.swift:27-31` 加透传。

### 3.4 minimum-contrast 与 palette 决策

- **`minimum-contrast = 3.0`，两态统一**（`GhosttyTerminalConfig.swift:47`，原 1.4）。Ghostty 的实现是把低于阈值的文字**替换为纯 #fff/#000**（`shaders.metal` L105–123），不是插值；1.4 只处理"几乎看不见"（< 1.4），留下 white-on-green 1.63、br-white 压彩底 1.6–2.5、彩字压 br-black 面板 1.82 等 TUI 常见的"看得见读不了"。文档原文："a value of 3 or higher is a good value"。前提满足：浅色调色板默认底上最低 3.04、深色仅 ansi[0] 2.28（"黑字压深底"本就该翻白）。副作用：浅色下 tmux 状态栏 black-on-green（2.74）会翻白（5.4）——可读性提升但改变主题意图，发版说明注明，保留一行回滚到 2.5 的能力。`GhosttyTerminalConfig.swift:37-46` 注释改写为"复合底色兜底"（旧注释的 ansi15==fg 问题在 Rex 调色板下已不存在）。
- **`palette-generate = true` 两态**：从 16 色派生 16–255，解决 xterm 256 色在白底的隐形项（226 #ffff00 1.07、231 #ffffff 1.00、灰阶 250–255 1.16–1.90），否则 `minimum-contrast 3.0` 会把它们全翻成纯黑。
- **`palette-harmonious = true` 仅浅色**：文档定义是"反转派生顺序使其在明暗底都可用"；深色派生顺序本就是 xterm 原生方向，反转只会破坏 legacy 程序假设。Rex 在两态都开（`/tmp/rex-merino.json` 两套 source 均 true），此处有意偏离，置信度 medium，验收用 lazygit / fzf / bat / lsd / k9s 实测后定稿。

### 3.5 代码高亮派生策略

- **不新增 syntax token**：ANSI 16 色是唯一事实来源，同时驱动终端、tree-sitter（`CodeHighlightTheme.resolvedHex`）、CodeEdit、Markdown。
- `CodeHighlightTheme.swift:19` `"comment": ui.textMuted` → `ui.textSecondary`（textMuted 在 pane 上 3.43，注释是正文）。其余派生不变（keyword/operator→a5、string→a2、number→a3、function→a4、type→a6），浅色对比 5.05 / 7.39 / 5.30 / 5.19 / 4.93，深色 7.45–9.07。
- `TextEditorView.swift:289-335` `TreemuxEditorTheme.from(uiColors:)` 增加 `ansi:` 参数，内部走 `CodeHighlightTheme.resolvedHex(ansi:ui:)` 填 `keywords/commands/types/values/numbers/strings/characters`，删除 `NSColor.system*`（白底 2.20–4.02 全不达标）；行高亮（L295）改 `control`；选区（L296）改 `accentContainer`；`markdown()` 变体 keywords/variables 用 `accent` 保留。

### 3.6 Ghostty 配置行（`GhosttyTerminalConfig.lines(for:cursorStyle:appearance:)`）

```
background / foreground / cursor-color / cursor-text
selection-background / selection-foreground
palette = 0..15
minimum-contrast = 3.0
palette-generate = true
palette-harmonious = true        # 仅 appearance == light
cursor-style = <AppSettings.terminal.cursorStyle>
```

`lines(for:)` 增加 `appearance: ThemeAppearance` 参数；`TreemuxGhosttyRuntime.swift:103` 调用处已有 `Theme`，直接传入。首个 surface 创建时用 `runtime.currentTerminalBackground`（= `terminal.background`）预置 layer 底色（`TreemuxGhosttyController.swift:1361-1364` 已有回放路径），避免 pane #f8f9fb → 终端 #ffffff 的一瞬色差。

---

## 4. 布局与排版

### 4.1 区域尺寸表（两模式通用）

| 区域 | 现状 | **定稿（pt）** | Phase |
|---|---|---|---|
| 侧边栏宽 min / ideal / max | 180 / 276 / 400（`MainWindowView.swift:19`） | **208 / 240 / 400** | A |
| section 行高 | 24（+4 intercell） | **28**（含 top 8；文字 11 semibold textSecondary，Title Case 不大写） | B |
| workspace 行高 | 36 双行（+4 intercell） | **32 单行**：名 13 semibold 左、分支名 11 mono textSecondary 右（宽 < 220 时隐藏），`folder.badge.plus` 20×20 仅 hover 显示在分支名右侧（不替换） | B |
| worktree 行高 | 28（+4） | **28**；缩进 16/级（`indentationPerLevel` 12→16） | B |
| intercellSpacing | 4（`SidebarContainerView.swift:33`） | **0** | B |
| 行内 inset / 图标 / 间距 | 2 / 22·16 / 8 | leading **8**（选中面 inset）+ 8 → 图标 x=16；workspace 瓦片 **22**（Rex 实测）r6 continuous；worktree 圆 **16**；图标→文字 **8** | A（inset）/ B |
| 选中面 | inset(5,1) r10 + 1.25pt 描边 | **inset(8, 2) r8 continuous，raised 填充 + 阴影，无描边** | A |
| 侧边栏底栏 | Divider + 34 | **44**，28 高 hover 行按钮（inset 8、r8、左对齐），去 Divider | B |
| Tab 栏 | 38，仅 `tabs.count > 1` | **36 常显**；单 pane 时 Tab 承载 header 全部元素（Zed 模型） | B |
| Tab | 高 ~26 / r6 / 间距 1 / 等分 64–240 | 高 **28** / **r8 continuous** / 间距 **2** / 内容自适应 **96–220**（溢出等比收缩后横向滚动） | A（几何）/ B（宽度） |
| Tab 下划线 | 2px accent 条 | **2pt `accent`**，宽 = Tab − 16，底边 inset 4，Capsule 端点 | A |
| 关闭按钮 / "+" | 16（8pt bold）/ 28×28 | 16 框 hit **20**、**10pt semibold** xmark；hover 或选中时显示；"+" 28×28 图标 12 medium `textSecondary` | A |
| 分组 eyebrow | 9pt mono 大写 accent kerning .8 | A：10pt semibold SF 大写 tracking 0.4 `textSecondary`；B：去文字 → kind 图标 + 16 组间距 + 1×16 发丝线 | A / B |
| pane 卡片 | r8 + 1px + `.padding(2)` | **r12 continuous + 1px `hairline`**；画布四周 inset **8**（顶部可 4）；pane 间沟槽 **8** | A（r12）/ B（画布） |
| 分隔条 | 厚 6，永久 44×4 把手 | 厚 **8**（B：命中 16 = 沟槽 8 + 两侧各 4 重叠）；**默认不绘制**；hover 中央 2×28 圆角把手（textSecondary 60%）；拖拽中 2pt `accent` 线 | A（厚 8 + hover 把手）/ B（命中 16） |
| pane header | ~24–26，h8 v4，标题 11 SF，cwd 10 `.secondary` | **28**，padding h**10** v4，底 1pt `hairline`；状态点 6 → tool 图标 12 → 标题 **12 mono medium** → Spacer → cwd **11 mono textSecondary**（截断保留末 2 级）→ tmux 徽章 → 重连/关闭 16 图标 hit 20 | A |
| tmux 徽章 | 10pt + accent@0.12 胶囊 | **badge-label**：11 mono `onAccentContainer` on `accentContainer`，r4，高 16，h-pad 6 | A |
| 工具栏 | 1 组 5 项 + 5 处 tint | `unifiedCompact` + 透明标题栏不变；**三组**：`[sidebar.leading]`(.navigation) · `[split 1x2][split 2x1][plus.rectangle]`(.primaryAction) · `[bell][gearshape]`(.secondaryAction)；`ToolbarSpacer(.fixed, placement: .primaryAction)` 在 `#available(macOS 26)` 内；不设尺寸、不加文字、不 tint | A |
| 设置 Sheet | 640×460 固定，侧栏 180，底栏 80 | 默认 **720×520**，最小 640×460（`.frame(minWidth: 640, idealWidth: 720, maxWidth: 900, minHeight: 460, idealHeight: 520, maxHeight: 800)`）；侧栏 **220**；头部标题 **17 semibold** tracking −0.1、副标题 12 textSecondary、padding 上 20 下 12 左右 24、去底部 hairline；底栏 **56**（14 + 28 + 14）水平 20，`[Cancel][Save]` 间距 8，按钮 28 高 r6 | A |
| 命令面板 | 520 / r12 / ultraThinMaterial / 遮罩 0.35 / 行 ~28 / max 360 / 顶 60 | 宽 **560** / **r16** / 不透明 `raised` + 1px `borderStrong` + 阴影（textPrimary 12%，radius 12，y 4）/ 遮罩 **0.2** / 搜索框高 **48**（12/24/12）15 regular SF / 行 **36**（单行）·**40**（双行）r8 / 图标 16 在 20 框 / 标题 13、副标题 11 textSecondary、快捷键 11 mono kbd / maxHeight **420** / 顶部 **64** | A（容器、字体、选中色、transition）/ B（行高、搜索框） |
| Agent popover | 340 / 行 ~34 | 宽 340；头部 padding 16/12，13 semibold + 计数 11；行 minHeight **40** padding 12×8 r8 hover；图标 14 / 状态 11；maxHeight 400 | B |
| 空状态 | 48 thin 图标、`.title3`、Pill 38 | 图标 **40 regular** textMuted；标题 **15 semibold**；说明 13 textSecondary；hero 按钮 **36** 胶囊 padding 20×10；提示 11 textSecondary；间距 12/16/12 | A |
| 外观预览卡 | — | **120×76**，间距 16，r8 continuous + 1px `borderStrong`；选中环 2pt `accent`（padding 2 → 同心 r10） | A |

**垂直账**（分屏 0 时到终端第一行）：现状单 Tab ≈ 65（38+24+2+1）、双 Tab ≈ 103；Phase B 后单 pane 83（38+36+8+1），分屏 111；顶部沟槽取 4 可到 79。Rex 实测 44。

### 4.2 Spacing scale 迁移表

现状 `Spacing.md = 17` 在 app 代码 0 引用（仅 `DesignSystemTests.swift:14` 断言）；`xl/xxl/section` 也仅测试引用；实际在用 {4, 8, 12, 24}，缺 16/20 导致 15/17/18 字面量满天飞。

| 新 token（按值命名） | 值 | 用途 | 旧名映射 |
|---|---|---|---|
| `Spacing.p2` | 2 | Tab 上下 inset、发丝级 | — |
| `Spacing.p4` | 4 | 行内微间距、徽章内边距、选中面垂直 inset | `xxs`(4) |
| `Spacing.p8` | 8 | 默认行内间距、栏左右 inset、pane 沟槽、选中面水平 inset | `xs`(8) |
| `Spacing.p12` | 12 | 列表行内边距、popover 内边距 | `sm`(12) |
| `Spacing.p16` | 16 | 卡片/面板内边距、分组间距 | —（原字面量 15/17/18 归此或 p20） |
| `Spacing.p20` | 20 | 设置头部/底栏水平 inset、pane header 水平 inset | — |
| `Spacing.p24` | 24 | section 级内边距 | `lg`(24) |
| `Spacing.p32` / `p48` / `p64` | 32 / 48 / 64 | 空状态、对话框外边距 | `xl` / `xxl` / — |
| 删除 | — | — | `md`(17)、`section`(80) |

迁移：新增 `pN`，旧名 `xxs/xs/sm/lg/xl/xxl` 暂作别名（`static let xs = p8`），机械替换调用点后删别名；`DesignSystemTests.swift:14` 同一 commit 改为断言新表。

### 4.3 Radius 迁移表

| 新 token | 值 | 用途 | 旧名 |
|---|---|---|---|
| `Radius.xs` | 4 | badge-count、kbd、拖放预览内角、tmux 徽章 | — |
| `Radius.sm` | 6 | 按钮（24pt 系统按钮实测 ≈5，取网格值）、侧边栏瓦片、子 Tab chip、底栏 hover 行 | 旧 `xs`(5) → **sm** |
| `Radius.md` | 8 | 主 Tab hover 面、侧边栏选中面、文件树行、命令面板行（16 − 8 同心）、pane 内角 | 旧 `sm`(8) → **md** |
| `Radius.lg` | 12 | pane 卡片（Rex 实测外角 ≈11–12）、设置预览卡 | 旧 `md`(11) → **lg** |
| `Radius.xl` | 16 | 命令面板、popover 容器 | 旧 `lg`(18) → **xl** |
| `Radius.pill` | 9999 | hero 按钮、badge-label | 不变 |

注意旧 `xs ≠ 新 xs`：迁移时必须按上表右侧映射，不能按名字替换。同心规则：内圆角 = 外圆角 − inset（pane r12 − 4 = 拖放预览 r8；命令面板 r16 − 8 = 行 r8）。`DesignSystemTests.swift:21-28` 同步。

### 4.4 DesignFonts type scale

字体族：chrome = SF Pro；data layer = monospaced。字重只用 regular / medium / semibold；`.bold` 全部清除。字号下限 10pt。

| 角色 | 字体 | 字号 / 字重 / 行高 / tracking | 用在哪 |
|---|---|---|---|
| `pageTitle` | SF | 17 / semibold / 22 / −0.1 | 设置页标题、Sheet 标题（替换 `dialogTitle` 20/−0.4：20pt 的 HIG tracking 是 −0.20，−0.45 是 34pt 的值） |
| `emptyTitle` | SF | 15 / semibold / 20 | 空状态标题（HIG Title 3） |
| `sectionTitle` | SF | 13 / semibold / 16 | section 标题、侧边栏 workspace 名、popover 标题（保留） |
| `body` | SF | 13 / regular / 16 | 默认 chrome、按钮文字、设置行标签（原 `chromeBody` 别名） |
| `callout` | SF | 12 / regular / 15 | 副标题、设置 footer、Sheet 说明 |
| `caption` | SF | 11 / regular / 14 | 侧边栏 section header（semibold）、pane cwd（mono 见下）、徽章、快捷键提示 |
| `footnote` | SF | 10 / regular / 13 | 三级说明；禁止用于可交互文字 |
| `searchField` | SF | 15 / regular / 20 | 命令面板搜索框 |
| `dataTitle` | mono | 13 / medium / 16 | pane header 标题（Phase B） |
| `dataRow` | mono | 12 / regular→medium(选中) / 15 | Tab 标题、文件名 |
| `dataMeta` | mono | 11 / medium / 14 | 分支名、cwd、tmux 徽章、"current" 徽章、快捷键 glyph |
| `dataMicro` | mono | 10 / semibold / 13 | pane-count |
| `emptyGlyph` | SF | 40 / regular | 空状态图标 |

`chrome(size:)` / `dataLayer(size:)` 标 `@available(*, deprecated)`，让编译器逐个报点。~79 处 `.font(.system(size:` 映射：8、9 → `dataMicro`（同时核对是否该升级）；10 → `footnote` / `dataMeta`；11 → `caption` / `dataMeta`；12 → `callout` / `dataRow`；13 → `body` / `dataTitle`；14 → `body`（palette 搜索框 → `searchField` 15）；15 → `emptyTitle`；24/28/36/48 图标 → `emptyGlyph`。分布：FileTreePanelView 15、RemoteDirectoryBrowser 12、SettingsSheet 12、TerminalPaneView 9、WorkspaceTabBarView 6、CommandPaletteView 6、其余 7 文件 1–3 处。

### 4.5 Lint 规则（新增 `scripts/check-design-tokens.py`，仿 `check-i18n.py`）

对 `Treemux/` 下报错：`.font(.system(size:`、`cornerRadius: <数字>`（非 `Radius.*`）、`.padding(<数字>)`（白名单：徽章 `.padding(1)`、`.padding(2)` 类微 inset）、`Color(hex`（白名单 `Treemux/UI/Theme/`、`Treemux/Domain/BuiltInThemes.swift`、`#Preview`）、`.foregroundStyle(.tertiary)`、`.bold)`。首版只 lint `.font(.system(size:` 与 `cornerRadius: 数字`，其余 Phase B 打开。

---

## 5. 组件形状矩阵

### 5.1 按钮层级（`Treemux/UI/Components/ButtonStyles.swift` 重写）

实现：`TreemuxButtonStyle: ButtonStyle` 的 `makeBody` 返回 `TreemuxButtonBody: View`，在 View 内读 `@Environment(ThemeManager.self)`（platform 实验证实可行；同文件 L17/L45 已用 `@Environment(\.isEnabled)`，L6 注释需修正）。扩展：`.buttonStyle(.primary)` / `.secondary` / `.ghost` / `.destructive` / `.hero`；`IconButtonStyle(size: .s/.m/.l)`。

| 层级 | 形状 / 圆角 | 高度 | h-pad | 字级 | 填充 / 描边 | hover | pressed | disabled |
|---|---|---|---|---|---|---|---|---|
| primary | r6 continuous | 24（底栏 28） | 10（28 高时 12） | 13 medium `onAccent` | `accentSolid`，无描边 | + `onAccent` 8%（浅 #1d75dd，标签 4.53）/ + `textPrimary` 10%（深 #418cf7，标签 5.69） | + `textPrimary` 12% / 14%（#0c61c5 / #4990f6，标签 5.95），无缩放 | 填充 40% on window（#97beed / #1a3c6d） |
| hero | 胶囊 | 36 | 20 | 13 medium `onAccent` | 同上 | 同上 | 同上 + scale 0.97（按下 easeOut 0.10，松开 spring 0.25/0.2） | 同上 |
| secondary | r6 | 24（底栏 28） | 10 | 13 regular `textPrimary` | `raised`，1pt `borderStrong`（1.46 / 1.69） | + `hover` 5% | + `pressed` 12% | 填充透明，1pt `hairline`，字 `textMuted` |
| ghost | r6 | 24 | 8 | 13 regular `textPrimary` | 透明 | + `hover` | + `pressed` | 字 `textMuted` |
| destructive | r6 | 24 | 10 | 13 regular `danger` | 透明 | `dangerContainer` | `dangerContainer` + `pressed` | `danger` 40% |
| iconOnly S / M / L | 圆 20 / r6 24 / r6 28 | — | — | 图标 12 medium / 13 / 14 `textSecondary` | 透明 | `hover` | `pressed` + 图标 `accent` | 图标 `textMuted` |
| toolbar | 系统 | — | — | — | 不自定义（macOS 26 玻璃胶囊） | 系统 | 系统 | 系统 |

所有状态过渡 `Motion.hover`（120ms easeOut）。24pt 按钮按下**不缩放**（系统 NSButton 按下只变底色；0.95 缩放在 24pt 上只有 1.2pt 位移却触发布局重绘）。调用点：23 处 `UtilityButtonStyle(tint:activeTint:border:[fill:onFill:])`（SettingsSheet / OpenProjectSheet / RemoteDirectoryBrowser / SidebarIconCustomizationSheet / SSHServerEditSheet / SSHRawConfigSheet / BatchUnsavedChangesSheet）→ `.buttonStyle(.secondary)` / `.primary`；`EmptyTabStateView.swift:26` `PillButtonStyle` → `.hero`。

### 5.2 Tab

| | 主 Tab（`WorkspaceTabBarView`） | 子 Tab（`FileSubTabBarView`） |
|---|---|---|
| 栏高 | 36（Phase B 常显；Phase A 保持条件显示但高度 36） | 32 |
| Tab 几何 | 高 28、r8 continuous、间距 2、栏左右 inset 8 | chip 高 22、r6、间距 2 |
| 宽度 | Phase A 保持 `uniformWidth`；Phase B 内容自适应 96–220 | 内容自适应 |
| 普通 | 透明，文字 12 mono medium `textSecondary`，kind 图标 11 medium `textMuted` | 12 mono regular `textSecondary` |
| hover | `hover` 5% 面 r8，文字 `textPrimary`，关闭按钮淡入 | `hover` |
| 选中 | 文字 12 mono **semibold** `textPrimary` + **2pt `accent` 下划线**（宽 = Tab − 16，底 inset 4，Capsule 端点）；关闭按钮常显 | `selected` 8% 填充 r6，文字 medium `textPrimary`，**无下划线** |
| 关闭按钮 | 16 框 / hit 20 / 10pt semibold xmark `textSecondary`；`.opacity(isHovered || isSelected ? 1 : 0)` + `.allowsHitTesting(同值)` | 14 框 / hit 18 / 10pt semibold |
| pane-count | badge-count（14 高 r4，`control` 底，10 semibold mono `textSecondary`） | — |
| 拖拽换位 | `Motion.move`(0.25/0.3) | 同 |
| 指示条动画（Phase B） | 单一浮层条：`onGeometryChange` 记录选中 Tab `frame(in: .named(tabBar))`，`.animation(Motion.move, value: midX)`；Reduce Motion 改 opacity crossfade | 同 |

不做 segmented（HIG 定义为互斥视图切换，且与工具栏玻璃胶囊打架）。

### 5.3 侧边栏行（`SidebarNodeRow.swift` + `SidebarRowView.swift` + `SidebarContainerView.swift`）

- **选中**：SwiftUI 层画 `RoundedRectangle(r8 continuous).fill(theme.raisedColor)` inset(8, 2) + `.shadow(color: Color(hex: "#1F232814"), radius: 2, y: 1)`（深色不加阴影），无描边；文字/图标颜色不变（`textPrimary` / `textSecondary`）。对 sidebar 1.121 / 1.119。`SidebarContainerView.swift:27` `selectionHighlightStyle = .none`；`SidebarRowView.drawSelection` 删除（类退化为空壳 `NSTableRowView` 子类，`isEmphasized` 覆盖一并删）；`SidebarCoordinator.swift:76-77/907-908` 不再设置 `selectionFillColor/StrokeColor`；`focusRingType = .none` 保持（选中即键盘焦点）。
- **hover**：`hover` 5% 叠加面（同几何），`hoverLayer.opacity = isHovered && !isSelected ? 1 : 0`，进 120 / 出 80ms easeOut；`folder.badge.plus` 图标同动画淡入。**选中 + hover 不变色**（浅色下 5% 叠加压在 raised 上会抵消"浮起"，实算 #eff0f1 对 sidebar 仅 1.018）。
- 文字：workspace 名 13 semibold `textPrimary`；分支名 11 mono `textSecondary`（Phase B 单行化）；worktree 11 medium `textPrimary`；"current" 徽章 badge-label success。
- 阴影裁切风险：`SidebarCellView.swift:19-24` NSHostingView 四边贴满 cell，阴影向外扩 ~3pt 落在 8pt 水平 inset 内；垂直方向溢出 1pt 进入相邻行的 2pt inset 区。验收时若出现裁切/叠影，退回"raised 面无阴影"。
- 禁止环境注入的约束不变：`ThemeManager` 仍作为普通值参数传入 `SidebarNodeRow`，颜色在 body 内从 `theme` 读取（@Observable 已自动追踪）。

### 5.4 徽章（统一 4 规格，语义 container 色对）

| 规格 | 高度 | 圆角 | 字号 | 填充 / 文字 |
|---|---|---|---|---|
| badge-count（pane 数量） | 14 | r4 | 10 semibold mono | `control` / `textSecondary` |
| badge-label（tmux、"current"） | 16 | 胶囊 | 10 medium（tmux 用 11 mono） | `accentContainer` / `onAccentContainer`（4.60 / 4.54）；`successContainer` / `success`（6.19 / 6.09） |
| dot-status（活动/脏标记/bell） | 6（dirty 6） | — | — | 实心语义色 + 1pt 父底色环；**不脉冲** |
| kbd（命令面板快捷键） | 16 | r4 | 10 mono | `control` + 0.5pt `hairline` / `textSecondary` |

替换：`SidebarInfoBadge.swift:22-32` `.green/.orange/.accentColor` → `success/warning/accent` + container；`WorkspaceTabBarView.swift:240-245` `.quaternary` → badge-count；`TerminalPaneView.swift:171-176` accent@0.12 → badge-label accent。

### 5.5 分隔线与边框

- 结构性分隔保持 **1pt**（系统 `Divider()` 实测即 1pt = 2 device px；0.5pt 在 1x 外接屏变半灰），颜色 `hairline`：Tab 栏底线、pane 头底线、设置侧栏 trailing、SplitDivider 静态线（Phase A 过渡期）。
- 交互组件边框用 `borderStrong`：secondary 按钮、输入框、浮起卡片（popover / palette）、外观预览卡。
- `FileTreePanelView.swift:511` 2.5pt 前置色条删除，选中统一为 `selected` 8% 填充 r8（Phase B）。

### 5.6 pane 卡片与分隔条

- 卡片：r12 continuous + 1px `hairline` `strokeBorder`（浅色 hairline/terminal 1.217、pane/window 1.018 → 靠画布与 pane 底色差 + 发丝线；深色 1.448 已够，不加阴影）。`.padding(2)` 删除（Phase B 由父容器统一 inset 8）。
- **聚焦 pane**（分屏 ≥ 2 且持有键盘焦点）：同一条描边换为 **1.5pt `focusRing`**（5.06 / 5.30，满足 WCAG 2.4.11 的 3:1），120ms easeOut；不做第二圈。Rex 有 `activePaneBorder*` 同类机制。
- 分隔条：厚度 8（`SplitNodeView.swift:77` 与 `SplitDivider.swift:43` 同步），默认不绘制；hover 中央 2×28 圆角把手 `textSecondary` 60%（只淡入不缩放）；拖拽中 2pt `accent` 线；Phase B 命中区 16。
- pane header：高 28、padding h10 v4、背景 `pane`、底 1pt `hairline`；重连/关闭 16 图标 hit 20，hover 圆 20 `hover` 叠加。
- 拖放预览（`SplitNodeView.swift:260`）：`accent` 8% + 1.5pt `accent`，r8（= 12 − 4）。

### 5.7 工具栏（`MainWindowView.swift:37-95`）

- 保持 `unifiedCompact` + `titlebarAppearsTransparent`；`.toolbar(removing: .sidebarToggle)` + `ToolbarItem(.navigation)` 自定义侧边栏按钮不变（AGENTS.md 规则）。
- 三组：`.navigation` [sidebar.leading]；`.primaryAction` [split 1x2][split 2x1][plus.rectangle]；`.secondaryAction` [AgentActivityToolbarButton][gearshape]。`ToolbarSpacer(.fixed, placement: .primaryAction)` 包在 `if #available(macOS 26, *)` 内（platform 探针：直接写会在 15 目标 typecheck 失败）。
- 删除 `:55/66/76/82` 四处 `.foregroundStyle(theme.textSecondary)` 与 `:85` gear 的 `store.showSettings ? accent : ...`；仅铃铛有未读时 `.foregroundStyle(theme.accentColor)`。
- 不设图标尺寸、不加文字、不加 ButtonStyle、不包 `withAnimation`；macOS 26+ 玻璃胶囊在 item 增删/启停时做系统 morph，三组固定结构最稳。

### 5.8 命令面板 / popover / 空状态 / 设置

| 组件 | 规范 |
|---|---|
| 命令面板（`CommandPaletteView.swift`） | 宽 560、r16、不透明 `raised` + 1pt `borderStrong` + 阴影、遮罩 `Color.black.opacity(0.2)`、搜索框 48 高 `searchField`、行 36/40 r8 padding h12、图标 16 在 20 框、标题 13 `textPrimary`、副标题 11 `textSecondary`、快捷键 kbd；选中行 `accentContainer` + 图标 `accent`；maxHeight 420、顶部 64；`.transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))`，进 240ms easeInOut / 出 160ms easeIn，外层 `.animation(value: showCommandPalette)`（`WindowContext.swift:277`） |
| Agent popover（`AgentActivityPopover.swift`） | Phase B：行 minHeight 40、padding 12×8、r8 hover、头部 16/12、图标 14、状态 11、maxHeight 400 |
| 空状态（`EmptyTabStateView.swift`） | 图标 40 regular `textMuted`、标题 `emptyTitle`、说明 13 `textSecondary`、hero 36 胶囊、提示 11 `textSecondary`（kbd 样式 mono）、间距 12/16/12 |
| 设置 Sheet（`SettingsSheet.swift`） | 720×520 / min 640×460、侧栏 220（`.scrollContentBackground(.hidden)` + `sidebarBackground`）、标题 `pageTitle`、副标题 12 `callout textSecondary`、头部 padding 20/12/24、去 hairline、`Form .grouped` 背景保留系统、底栏 56（14+28+14）h20、按钮 28 r6 |
| 右键菜单 | 全部保持系统 NSMenu（22–24pt 行、13pt 字），不自定义 |

### 5.9 图标尺寸

| 位置 | 规格 |
|---|---|
| 侧边栏 workspace 瓦片 | 22，圆角 6（0.25×size）continuous，glyph 12 semibold hierarchical |
| 侧边栏 worktree 圆 | 16，glyph 10 medium |
| 侧边栏行按钮 `folder.badge.plus` | 20 框，图标 12 regular，`textSecondary` |
| 侧边栏活动点 | 6 + 1.5pt 父底环，静态 |
| Tab kind 图标 / 工具 glyph / 关闭 | 11 medium / 11 medium / 10 semibold |
| pane 头图标 | 10 medium，hit 20 |
| 工具栏 | 不设字体 |
| `SidebarIconCatalog` 多彩瓦片 | 保留为侧边栏唯一彩色元素；去掉 1pt `palette.border` 外描边（Phase B） |

### 5.10 滚动条 / 菜单策略

- 滚动条：系统 overlay scroller，不消费主题 token（颜色随系统外观与"显示滚动条"偏好）。
- 菜单 / tooltip / alert / sheet 呈现：系统绘制；Auto 模式下 `NSApp.appearance = nil` 跟随系统。主菜单在"系统浅色 + 应用深色"下的外观由 Phase A 验收项 ⑦ 确认，若为浅色则对 `NSApp.mainMenu.appearance` 跟随 key window 设置。
- 键盘焦点环：系统控件（TextField/Form/NSOutlineView）保留系统环（`keyboardFocusIndicatorColor` = 用户系统强调色，主题改不了），在 DESIGN.md 注明；自绘可聚焦控件（Tab、命令面板行、自定义按钮）用 `.focusEffectDisabled()` + 1.5pt `focusRing` 自画。

---

## 6. 动效系统

### 6.1 Motion token（新增于 `Treemux/UI/Theme/DesignSystem.swift`，与 `Spacing`/`Radius` 同级）

```swift
/// Motion tokens. Durations are fixed; curves are chosen per property class
/// (opacity/color -> hover, position/size -> move, large surfaces -> emphasized).
enum Motion {
    enum Duration { static let fast: Double = 0.12; static let base: Double = 0.18; static let slow: Double = 0.24 }
    static let hover = Animation.easeOut(duration: Duration.fast)          // hover/press/state fades in
    static let hoverOut = Animation.easeOut(duration: 0.08)                // hover fades out (faster, no trailing)
    static let move = Animation.spring(duration: 0.25, bounce: 0.2)        // indicator / selection ring position
    static let reorder = Animation.spring(duration: 0.25, bounce: 0.3)     // drag reorder
    static let emphasized = Animation.easeInOut(duration: Duration.slow)   // command palette, pane insert/remove
    static let exit = Animation.easeIn(duration: 0.16)                     // palette dismiss (Material exit <= 195ms)
    static let press = Animation.easeOut(duration: 0.10)                   // hero press
    static let reduced = Animation.easeInOut(duration: Duration.fast)     // Reduce Motion fallback
}
```

依据：HIG Motion "brief and precise"、避免高频交互动画；Material enter ≤ 225ms / exit ≤ 195ms / > 400ms 过慢；120ms 在 60Hz 为 7 帧、120Hz 为 14 帧。`.smooth` / `.snappy` 预设实测 99% 收敛 684 / 355ms，不用。`Animation` 是 `Sendable`，`static let` 在 Swift 5 模式下可用；`.spring(duration:bounce:)` 为 macOS 14+，目标 15 无需门控。

### 6.2 交互清单

| # | 交互 | 文件 | 属性 | duration | curve | 优先级 | 难度 |
|---|---|---|---|---|---|---|---|
| 1 | 侧边栏行 hover（SwiftUI 层） | `SidebarNodeRow.swift:136-141/203-208` | hoverLayer opacity、行按钮图标 opacity | 120 / 80 | easeOut | P0 | 低 |
| 2 | 侧边栏行选中 | 同上（selectedLayer） | raised 面 opacity | 120 | easeOut | P0 | 低 |
| 3 | 主 Tab hover / 关闭按钮显隐 | `WorkspaceTabBarView.swift:248-270` | hoverLayer opacity、close opacity + hitTesting | 120 / 80 | easeOut | P0 | 低 |
| 4 | 子 Tab hover / 关闭 | `FileSubTabBarView.swift:176-196` | 同上 | 120 / 80 | easeOut | P0 | 低 |
| 5 | pane 头图标 hover | `TerminalPaneView.swift:107-143` | Circle fill opacity、图标色 | 120 | easeOut | P0 | 低 |
| 6 | 文件树行 hover | `FileTreePanelView.swift:499-518` | hoverLayer opacity | 120 / 80 | easeOut | P0 | 低 |
| 7 | 命令面板出现/消失 | `WindowContext.swift:269-285` WindowCommandHost | opacity + scale 0.98 anchor .top；遮罩 opacity | 240 / 160 | easeInOut / easeIn | P0 | 低-中 |
| 8 | 按钮状态 | `ButtonStyles.swift` | 填充叠层 opacity | 120 | easeOut | P0 | 低 |
| 9 | hero 按压缩放 | 同上 | scale 0.97 | 100 / 250 | easeOut / spring 0.25·0.2 | P0 | 低 |
| 10 | SplitDivider 把手 hover | `SplitDivider.swift:20-48` | 把手 opacity 0→1（不缩放） | 120 / 80 | easeOut | P0 | 低 |
| 11 | 聚焦 pane 焦点环 | `TerminalPaneView.swift:71-76` | 描边色 hairline→focusRing | 120 | easeOut | P0 | 低 |
| 12 | Tab 拖拽换位（现有） | `WorkspaceTabBarView.swift:395`、`FileSubTabBarView.swift:127` | position | 250 | spring 0.25/0.3 | P1 | 低 |
| 13 | 主 Tab 下划线滑动 | `WorkspaceTabBarView`（onGeometryChange 浮层条） | position / width | 250 | spring 0.25/0.2 | P1 | 中 |
| 14 | Tab 新增/关闭 | `WorkspaceTabBarView` | 新增 opacity+scale 0.96；关闭 opacity；相邻宽度 spring | 180 / 250 | easeInOut / spring | P1 | 中 |
| 15 | 外观预览卡选中环 | `SettingsSheet` AppearanceSettingsView | matchedGeometryEffect | 250 | spring 0.25/0.2 | P1 | 低 |
| 16 | Agent 活动行 hover | `AgentActivityPopover.swift:122-127` | hoverLayer opacity | 120 | easeOut | P1 | 低 |
| 17 | 分屏 pane 新增/关闭 | `SplitNodeView.swift:84-119` | opacity transition（不做 frame 插值）；frame 仅在非拖拽时 `.animation(Motion.move, value: node)` | 240 / 250 | easeInOut / spring | P2 | 中 |
| 18 | PaneDropPreview | `SplitNodeView` | opacity | 120 | easeOut | P2 | 低 |
| 19 | 状态点出现/消失（非脉冲） | `AgentStatusBadge` / `TabActivityDot` | opacity | 120 | easeOut | P2 | 低 |
| 20 | 主题切换 | — | **不做遮罩**；三条路径同一 runloop tick | 0 | — | P3 | — |

### 6.3 实现规则

- **淡入淡出一律"始终渲染 + opacity"**：hover 背景、关闭按钮、状态点、分隔把手。关闭按钮必须同时 `.allowsHitTesting(isHovered || isSelected)`，否则不可见按钮会截走点击。
- **位移一律"条件渲染 + matchedGeometryEffect"或"单一浮层条"**：主 Tab 下划线用浮层条（横向 ScrollView + 拖拽换位下 matchedGeometry 坐标漂移风险高），外观预览卡选中环用 matchedGeometry（无滚动容器）。
- 拖拽进行中（`draggedPaneID != nil`、`TabDropDelegate` 目标）禁用 frame 动画，避免指针与内容脱节。
- `.id(tabID)` 内容切换不加 transition（Ghostty NSView 重建）。

### 6.4 禁区

| 禁区 | 来源 |
|---|---|
| `AgentStatusBadge` / `TabActivityDot` / `SidebarIconActivityIndicator` 不脉冲、不呼吸、不做 symbolEffect | `AgentStatusBadge.swift:12` 2026-05 决策 |
| 终端文本与 Ghostty cursor blink 不干预 | HIG "avoid motion on frequent interactions" |
| `scrollRowToVisible` / `scrollPosition.scrollTo` 瞬时 | 键盘导航节奏 |
| `.sheet` / `.popover` / `.alert` / `confirmationDialog` / `NSMenu` / `.contextMenu` 不包 `withAnimation` | 系统已有 |
| 工具栏按钮不加 ButtonStyle | 有意用系统玻璃胶囊 |
| 主题切换不做 `cacheDisplay` 快照遮罩 | 截不到 Ghostty CAMetalLayer；终端是用户注视焦点 |

### 6.5 Reduce Motion 策略

读 `@Environment(\.accessibilityReduceMotion)`（AppKit 侧 `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`）：

| 正常 | Reduce Motion |
|---|---|
| hover 淡入 120ms | **保留**（opacity，非位移） |
| Tab 下划线 spring 滑动 | 旧条淡出新条淡入，`.easeInOut(0.12)` |
| hero 按压缩放 0.97 | 取消缩放，改为底色变化 |
| 命令面板 scale 0.98 | 仅 opacity |
| 分屏 pane 新增/关闭 | 无动画 |
| 预览卡选中环 spring | opacity crossfade |

---

## 7. 外观设置 UX

### 7.1 选择器

- `SettingsSection.theme` → 重命名 `.appearance`，title `Appearance`、subtitle `Light or dark interface`、icon `circle.lefthalf.filled`；位置保持在 `.theme` 处（Terminal 之后）。
- `AppearanceSettingsView` 替换 `ThemeSettingsView`（`SettingsSheet.swift:474-566` 整段删除，含 Import / Restore / Delete / Load Errors）。
- **三张预览卡** Light / Dark / Auto，横排，120×76，间距 16，r8 continuous + 1pt `borderStrong`；卡内用**该外观自己的 `BuiltInThemes` token** 画微缩窗口（左侧栏条 28 宽 `sidebar`、右侧终端块 `terminal.background` + 2 行 `textSecondary` 文字线、顶部 Tab 条 `pane`）；Auto 卡左半 Light 右半 Dark。标签 11 `caption textPrimary` 在卡下 8pt。选中：2pt `accent` 环（padding 2 → 同心 r10），`matchedGeometryEffect` + `Motion.move`。
- footer（`callout textSecondary`）：选 Auto 时显示 `Auto follows the macOS appearance in System Settings.`
- 392pt（120×3 + 16×2）在 720 − 220 − 24×2 = 452 的内容列内余 60pt。

### 7.2 生效与 Save / Cancel

- 点击卡片 → `themeManager.setAppearance(mode)`（所有窗口即时预览）+ `draft.appearance = mode`。
- **保留**草稿 / Save-Cancel 模型（整张 Sheet 是统一语义）：Cancel → `themeManager.setAppearance(originalSettings.appearance)`（`SettingsSheet.swift:110-116` 现有回滚逻辑改为按 appearance）；Save → `store.settings.appearance = draft.appearance` 持久化。
- 设置整体即时生效去底栏 → Phase C。

### 7.3 迁移规则（`AppSettings.swift`）

```swift
enum AppearanceMode: String, Codable, CaseIterable, Identifiable { case light, dark, system }
```

| 情况 | 规则 |
|---|---|
| 新装（无 `appearance` 键） | `.light` |
| 现有用户（JSON 含 `appearance: "system"`，一直被忽略；且 `activeThemeID = "treemux-dark"` 是旧默认） | **忽略两者，落地 `.light`**（旧主题已不存在，统一重置到新默认；发版说明注明"外观已重置为浅色，可在设置中切换"）。`activeThemeID` 从 `CodingKeys` 移除，解码时忽略未知键 |
| 已是新格式（`appearance ∈ {light, dark, system}` 且无 `activeThemeID`） | 按 `AppearanceMode(rawValue:)`；非法值 → `.light` |
| 编码 | 不再写 `activeThemeID` |

决策理由：产品决策 2 "默认配色 = 浅色"，而旧版所有用户（含卡皮巴拉）的 settings.json 都是 `activeThemeID = treemux-dark`，无法区分显式选择与默认值；旧浅色主题（暖纸 + 橙红）与新浅色完全不同，"保留旧选择"没有意义。若要尊重旧值，改为 `treemux-dark → .dark` 一行即可（§10）。

`~/.treemux/themes/` 残留目录不删（用户文件），发版说明提一句。

### 7.4 Auto 模式机制（ThemeManager）

- `NSApp.appearance`：`light` → `.aqua`，`dark` → `.darkAqua`，`system` → `nil`。
- per-window `window.appearance` 同样设置（`WindowContext.swift:502`；detached 窗口各自设置，实验证明 `addChildWindow` 子窗口不继承）。
- 每个 `ThemeManager` 在 `system` 模式下订阅 `NSApp.publisher(for: \.effectiveAppearance).removeDuplicates()`，解析 `bestMatch(from: [.aqua, .darkAqua]) == .darkAqua`；仅在 `resolvedAppearance` 真的改变时同步 + post。Apple `NSWindow.appearanceSource` 文档确认框架自身对该属性做 KVO。
- 跨窗口同步：`static var liveInstances: [WeakBox<ThemeManager>]`；`setAppearance(_:)` 先更新所有实例的 `activeTheme`（各自 `activeThemeSubject.send` 驱动自己的 WindowContext），**再** post 一次 `.themeDidChange`（object 为 resolved `Theme`，SidebarCoordinator / Ghostty runtime 零改动），最后设 `NSApp.appearance`。
- `TreemuxGhosttyRuntime.themeDidChange`（`:177`）按 `Theme.id` 短路，避免 N 个窗口 × N 次 post 重写 N 次 config。
- 新建 WindowContext 从 `ThemeManager.currentAppearance`（静态，首次实例从 settings 初始化）取值，避免预览期间新建 detached 窗口读到旧持久化值。

### 7.5 i18n 增删清单（`Treemux/Localizable.xcstrings`，运行 `python3 scripts/check-i18n.py`，基线 `i18n OK: 536 keys`）

| 新增 key | zh-Hans |
|---|---|
| `Appearance` | 外观 |
| `Light` | 浅色 |
| `Dark` | 深色 |
| `Auto` | 自动 |
| `Light or dark interface` | 浅色或深色界面 |
| `Auto follows the macOS appearance in System Settings.` | 「自动」跟随「系统设置」中的 macOS 外观。 |

| 删除 key（代码已无引用） |
|---|
| `Theme`（若 grep 确认无其他引用）、`Color themes and appearance`、`Themes`、`Theme Load Errors`、`Import Theme…`、`Restore Built-in Themes`、`Delete theme`、`Theme files are stored as YAML in ~/.treemux/themes/`、`Active Theme`、`Place custom theme JSON files in ~/.treemux/themes/` |

`Follow System` 已存在且被 Language 使用，保留不动。

---

## 8. 实施计划

### 8.1 阶段划分

| 阶段 | 范围 | 目标 |
|---|---|---|
| **Phase A（必做，本版）** | A1 Domain → A2 ThemeManager → A3 WindowContext → A4 Ghostty → A5 设置页 → A6 按钮 → A7 侧边栏 → A8 Tab → A9 pane → A10 命令面板 → A11 杂项颜色 → A12 DesignSystem/Fonts → A13 i18n → A14 测试 | 新架构 + 两套皮肤 + 所有 P0 动效 + token 化 |
| **Phase B（加分）** | B1 Tab 栏常显 + 合并 header + 自适应宽 + 下划线滑动 + eyebrow 去文字；B2 侧边栏单行化 / intercell 0 / 底栏；B3 pane 画布模型（inset 8 / 沟槽 8 / 命中 16）+ SplitNodeView transition；B4 Sheets 25 处系统色 + Settings Form 20 处；B5 命令面板行高/搜索框、popover 行 40、SidebarIconCatalog 去外描边、文件树去色条；B6 选中面阴影验收调优 | 空间红利 + 结构一致性 |
| **Phase C（可延后）** | C1 Rex 式三级树 IA（Tab 进侧边栏，横向 Tab 栏移除，首行 83→~47）；C2 主题切换快照遮罩（需验证 ScreenCaptureKit 权限）；C3 设置即时生效去底栏；C4 命令面板 `treemuxGlass` 实验（26+ glassEffect / 15 material）；C5 `fullSizeContentView` 工具栏浮于侧栏实验；C6 自定义 NSScroller 消费 scrollbar token；C7 浅色 bright 行压暗（若实测需要） | 路线图 |

### 8.2 Phase A 逐文件改动（按顺序）

根目录 `/Users/yanu/Documents/code/Terminal/treemux/`。**所有改动在 `main` 之外的新分支 + `.worktrees/<branch>/` 中进行**（AGENTS.md Worktree 规则），建议分支名 `feat/visual-refresh-light-dark`。

| # | 文件（绝对路径） | 改动摘要 | 风险 |
|---|---|---|---|
| A1-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/Domain/AppSettings.swift` | 新增 `AppearanceMode` 枚举；`appearance: AppearanceMode = .light`（L51）；`activeThemeID`（L50）与 `CodingKeys`（L77）/init（L88）中的 legacy 键移除，解码忽略未知键；注释 L38-39 更新 | 低 |
| A1-2 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/Domain/Theme.swift` | `ThemeUIColors` 重写为 §2.2 的 26 个字段（去 `Codable`，删 accentOnDark/paneHeader/tabBar/statusBar/selection/selectionStroke，新增 13 个）；`ThemeTerminalColors` 去 `Codable`，`cursorText/selectionText` 改非可选；`Theme` 去 `Codable`、删 `author`；`validate()` 覆盖新字段并校验 8 位 hex 的 alpha 字节 | 低 |
| A1-3 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/Domain/BuiltInThemes.swift` | 两个 YAML 字符串（L21-84）→ `static let light: Theme` / `static let dark: Theme` Swift 字面量（§2.2 + §3.1/3.2 值）；`static let all`；`static func theme(for: AppearanceMode, system: NSAppearance) -> Theme`；删 `ids/fileNames/yaml(forID:)/ensureInstalled/restore/fallbackDark/_resetEnsuredDirectoriesForTesting` | 低 |
| A1-4 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/Domain/ThemeLoader.swift` | **删除文件**（含 `ThemeFileCache`、`ThemeLoadError`） | 低 |
| A1-5 | `/Users/yanu/Documents/code/Terminal/treemux/project.yml` | 删除 `packages.Yams`（L31-33）与 target 依赖 `- package: Yams`（L11-12）；运行 `xcodegen generate` | 低 |
| A2-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Theme/ThemeManager.swift` | 去 `import Yams`；`init(appearance:systemAppearance:)`；`static var currentAppearance`；`liveInstances` 弱引用表；`setAppearance(_:)` 跨窗口同步 + 单次 post + `NSApp.appearance`；KVO `NSApp.effectiveAppearance`（仅 system 模式生效）；`windowAppearance` 返回 nil（system）；删 `availableThemes/loadErrors/reloadThemes/importTheme/deleteTheme/resetBuiltIns/themesDirectory/themeFileCache/YAMLDecoderShim/shellAccent/sidebarSelectionFillNS/sidebarSelectionStrokeNS/statusBarBackground`；新增 §2.6 访问器；旧 `tabBarBackground/paneHeaderBackground/dividerColor` 作别名 | 中（同步顺序：先同步实例 → 再 post → 最后设 NSApp.appearance；KVO handler 用 `resolvedAppearance` removeDuplicates） |
| A3-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/App/WindowContext.swift` | L329 `ThemeManager(appearance: ThemeManager.currentAppearance, systemAppearance: NSApp.effectiveAppearance)`；`applyThemeAppearance`（L500-504）保持 per-window；`refreshFullScreenTitlebar`（L507-517）开头 `if #available(macOS 26, *) { applyThemeAppearance(to: window); return }`（不再刷 titlebar layer 死色）；L424-427 订阅保持；WindowCommandHost（L269-285）加 `.transition` + `.animation(Motion.emphasized, value: showCommandPalette)` | 中（全屏进出需实测） |
| A4-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/Services/Terminal/Ghostty/GhosttyTerminalConfig.swift` | `lines(for:cursorStyle:appearance:)`；`minimum-contrast = 3.0`（L47）；新增 `palette-generate = true`、`palette-harmonious = true`（仅 light）；重写 L37-46 注释 | 低 |
| A4-2 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/Services/Terminal/Ghostty/TreemuxGhosttyRuntime.swift` | 删 `resolveActiveTerminalColors`（L90-99）；`writeTemporaryGhosttyConfig(for:appearance:)` 从 `BuiltInThemes.theme(for:)` 取；`init`（L45-52）与 `terminalSettingsDidChange`（L167-176）不再读盘；`themeDidChange`（L177-188）按 `Theme.id` 短路；暴露 `currentTerminalBackground: NSColor` | 低 |
| A4-3 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/Services/Terminal/Ghostty/TreemuxGhosttyController.swift` | 首次建 surface（L1355-1369）时若 `surfaceBackgroundColor == nil` 用 runtime 预置值 seed | 低 |
| A5-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Settings/SettingsSheet.swift` | `SettingsSection.theme` → `.appearance`（title/subtitle/icon 按 §7.1）；L82 侧栏 220 + `.scrollContentBackground(.hidden)` + `.background(theme.sidebarBackground)`；L90-91 标题 `DesignFonts.pageTitle`/`.tracking(pageTitleTracking)`；副标题 `callout` + `textSecondary`；L96-97 padding 20/12/24、去 `.hairline(.bottom)`；L107-136 底栏 56（14+28+14）h20，按钮 `.buttonStyle(.secondary)` / `.primary` 28 高；L141 尺寸按 §4.1；L161-162 → `AppearanceSettingsView`；L474-566 `ThemeSettingsView` 整段替换为三卡片视图；L488 `Color.secondary` → `textMuted`、L541 `.red` → `dangerColor`、L549 `.orange` → `warningColor`（随旧视图删除自然消失，新视图内不再出现系统色）；Cancel 回滚改 `setAppearance(original.appearance)`；其余 ~20 处 `.secondary/.tertiary` → token（Phase B 若时间不够可延后，但同一 Sheet 内不得只改一半——与 A11 的 Sheets 批次同进退） | 中（Form 布局尺寸） |
| A6-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Components/ButtonStyles.swift` | 重写为 `TreemuxButtonStyle` + `TreemuxButtonBody`（§5.1），`kind: .primary/.secondary/.ghost/.destructive/.hero`，`size: .regular(24)/.large(28)/.hero(36)`；`IconButtonStyle(size: .s/.m/.l)`；`@Environment(\.accessibilityReduceMotion)`；修正 L6 注释；`PillButtonStyle/UtilityButtonStyle` 删除 | 低 |
| A6-2 | 7 个调用点文件：`Treemux/UI/Settings/SettingsSheet.swift`、`Treemux/UI/Sheets/OpenProjectSheet.swift`、`Treemux/UI/Sheets/RemoteDirectoryBrowser.swift`、`Treemux/UI/Sheets/SidebarIconCustomizationSheet.swift`、`Treemux/UI/Sheets/SSHServerEditSheet.swift`、`Treemux/UI/Sheets/SSHRawConfigSheet.swift`、`Treemux/UI/FileBrowser/BatchUnsavedChangesSheet.swift`、`Treemux/UI/Workspace/EmptyTabStateView.swift` | 23 处 → `.buttonStyle(.secondary)` / `.primary`；`EmptyTabStateView.swift:26` → `.hero`；去掉 `.controlSize(.large)` | 低 |
| A7-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Sidebar/SidebarContainerView.swift` | L27 `selectionHighlightStyle = .none`；（Phase B：L33 `intercellSpacing.height = 0`、L24 `indentationPerLevel = 16`） | 低 |
| A7-2 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Sidebar/SidebarRowView.swift` | 删除 `drawBackground/drawSelection/isEmphasized` 覆写与两个颜色属性（类保留为空壳以免 `SidebarCoordinator` 创建处报错，或直接改用 `NSTableRowView`） | 低 |
| A7-3 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Sidebar/SidebarCoordinator.swift` | L70-90 `themeDidChangeRefresh` 不再设 fill/stroke（仅 `refreshVisibleRows`）；L905-910 同上；L423 `.id(theme.activeTheme.id)` 保持 | 低 |
| A7-4 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Sidebar/SidebarNodeRow.swift` | L136-137 / L203-204 背景改为两层：`selectedLayer`（raised + 阴影，r8，`.padding(.horizontal, 8, .vertical, 2)`）+ `hoverLayer`（`hover`，`isHovered && !isSelected`），`.animation(isHovered ? Motion.hover : Motion.hoverOut, value: isHovered)`、`.animation(Motion.hover, value: isSelected)`；L126/L192 行按钮图标 `.opacity` + 同动画 + `.allowsHitTesting(isHovered)`；"current" 徽章改 badge-label success（`SidebarInfoBadge.swift:22-32` 同步） | 中（NSTableRowView 失焦态、阴影裁切实测） |
| A7-5 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/MainWindowView.swift` | L19 `navigationSplitViewColumnWidth(min: 208, ideal: 240, max: 400)`；L52-88 工具栏按 §5.7 拆三组、`#available(macOS 26)` 包 `ToolbarSpacer`、删 4 处 tint 与 gear 激活态 | 低 |
| A8-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/WorkspaceTabBarView.swift` | L104 栏高 36；Tab：L262-270 背景改 hoverLayer（`hover`，r8）+ 始终渲染下划线（`accent` 2pt，宽 = Tab − 16，底 inset 4，`isSelected` 控制 opacity，`.animation(Motion.move, value: selectedTabID)`）；L233 标题 `dataRow`（选中 semibold）；L95/215 字体 → DesignFonts；L240-245 pane-count → badge-count；L248-258 关闭按钮 16 框 hit 20 / 10 semibold / opacity + hitTesting（hover 或选中时显示）；L45/57 eyebrow `textSecondary` + 10pt semibold SF；L363-366 "+" 图标 12 medium `textSecondary`；L395 → `Motion.reorder`；L96/242 `.secondary/.tertiary` → token | 中 |
| A8-2 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/TabAccentIndicator.swift` | 改为始终渲染 + `isSelected` 控制 opacity 的下划线条（Capsule）；Phase B 改浮层条 | 低 |
| A8-3 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/FileBrowser/FileSubTabBarView.swift` | chip：`selected` 8% 填充 r6 无下划线、hover `hover`、关闭按钮 opacity + hitTesting、字体 → DesignFonts、L127 → `Motion.reorder`、L165/169/194/200 系统色 → token | 中 |
| A9-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/TerminalPaneView.swift` | L71-76 r12 + 1px `hairline` `strokeBorder`，聚焦时 1.5pt `focusRing`（`.animation(Motion.hover, value: isFocused)`）；header 高 28 padding h10 v4，底 1pt `hairline`；L107/131 图标 10 medium hit 20，hover 圆 20 `hover` + opacity 动画；L171-176 tmux 徽章 → badge-label `accentContainer` r4 高 16 11 mono；L180/188 标题 12 mono medium、cwd 11 mono `textSecondary`；L39 `.secondaryText` → token；L221/254/278 分隔线 `hairline` | 中 |
| A9-2 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/SplitDivider.swift` + `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/SplitNodeView.swift` | 厚度 6 → 8（`SplitNodeView.swift:77`、`SplitDivider.swift:43`）；默认不绘制；hover 2×28 把手 opacity 0→1（`Motion.hover/hoverOut`）；拖拽中 2pt `accent`；拖放预览 r8（L260） | 低 |
| A10-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Components/CommandPaletteView.swift` | L34 遮罩 0.2；L86-92 不透明 `raised` + 1pt `borderStrong` + 阴影、r16、宽 560；L84 maxHeight 420、L93 顶部 64；L48 搜索框 48 高 `searchField`；行 r8 padding h12；L256 选中行 `accentContainer` + 图标 `accent`；L231-249 字体 → DesignFonts；kbd 16/r4 | 中 |
| A11-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/EmptyTabStateView.swift` | §4.1 空状态规范（图标 40 regular、`emptyTitle`、13 `textSecondary`、hero 36、间距 12/16/12） | 低 |
| A11-2 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/AgentStatusBadge.swift` | L109 `.secondary` → `textSecondary`；状态点 6 + 1pt 环；**不加任何动画** | 低 |
| A11-3 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/Services/Rendering/CodeHighlightTheme.swift` | L19 `"comment": ui.textSecondary` | 低 |
| A11-4 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/FileBrowser/TextEditorView.swift` | L289-335 `TreemuxEditorTheme.from(uiColors:ansi:)` 走 `CodeHighlightTheme.resolvedHex`，删 `NSColor.system*`；L295 行高亮 `control`；L296 选区 `accentContainer`；L348-357 注释保留 | 中 |
| A11-5 | 主窗口内其余系统色：`Treemux/UI/FileBrowser/FileTreePanelView.swift`(2)、`BinaryInfoView.swift`(3)、`FileViewerPanelView.swift`(2)、`LargeFileConfirmView.swift`(1) | `.secondary/.tertiary` → `textSecondary`（图标可 `textMuted`）；`FileTreePanelView.swift:497-499` hover → `hover` token + `Motion.hover` | 低 |
| A12-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Theme/DesignSystem.swift` | `Spacing.p2…p64` + 旧名别名（§4.2）；`Radius` 新表（§4.3）；新增 `enum Motion`（§6.1）；新增 `enum Shadow { static let selection = (…); static let popover = (…) }` | 低（Radius 旧 xs/sm/md/lg 含义变化，调用点必须按映射表逐一核对） |
| A12-2 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Theme/DesignFonts.swift` | 新增 §4.4 角色；`chrome(size:)`/`dataLayer(size:)` 标 deprecated；`dialogTitle` → `pageTitle` 别名 | 低 |
| A12-3 | ~79 处 `.font(.system(size:` 与 16 处硬编码 `cornerRadius:`（FileTreePanelView 15、RemoteDirectoryBrowser 12、SettingsSheet 12、TerminalPaneView 9、WorkspaceTabBarView 6、CommandPaletteView 6、其余 7 文件） | 按 §4.4 映射表与 §4.3 Radius 表替换 | 低-中（量大但机械） |
| A13-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/Localizable.xcstrings` | §7.5 增删；`python3 scripts/check-i18n.py` | 低 |
| A13-2 | `/Users/yanu/Documents/code/Terminal/treemux/scripts/check-design-tokens.py`（新建） | §4.5 首版 lint | 低 |
| A13-3 | `/Users/yanu/Documents/code/Terminal/treemux/.claude/DESIGN.md` | 追加 "Visual refresh 2026-12" 一节：token 表、系统刻度、Motion、系统控件焦点环不受主题控制说明 | 低 |

### 8.3 Phase B 逐文件（摘要）

| # | 文件 | 改动 |
|---|---|---|
| B1-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/WorkspaceDetailView.swift` | L33 去掉 `tabs.count > 1` 条件，Tab 栏常显 |
| B1-2 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/WorkspaceTabBarView.swift` + `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/TabBarLayout.swift` + `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/TabAccentIndicator.swift` | 单 pane 时 Tab 承载状态点/tool 图标/标题/tmux 徽章/pane-count/cwd（栏尾）；自适应宽 96–220 + 溢出滚动；下划线改 `onGeometryChange` 浮层条；eyebrow 去文字 |
| B1-3 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/TerminalPaneView.swift` | 仅 `paneIDs.count > 1` 时渲染 28pt header；标题 `dataTitle` |
| B2-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Sidebar/SidebarCoordinator.swift`（L913-918）+ `SidebarContainerView.swift`（L24/L33） | 行高 28/32/28、intercell 0、indentation 16 |
| B2-2 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Sidebar/SidebarNodeRow.swift` | workspace 单行：名 13 semibold + 分支名 11 mono 尾部（宽 < 220 隐藏）+ `folder.badge.plus` 20 hover 显示（不替换分支名） |
| B2-3 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Sidebar/WorkspaceSidebarView.swift`（L48-58） | 底栏 44、28 高 hover 行按钮（inset 8 r8 左对齐）、去 Divider |
| B3-1 | `/Users/yanu/Documents/code/Terminal/treemux/Treemux/UI/Workspace/SplitNodeView.swift` + `SplitDivider.swift` + `TerminalPaneView.swift` | 画布四周 inset 8、沟槽 8、`.padding(2)` 删除、分隔条命中 16、pane `.transition(.opacity)` + `Motion.emphasized`、`PaneDropPreview` 120ms |
| B4-1 | `Treemux/UI/Sheets/RemoteDirectoryBrowser.swift`(12)、`SSHServerEditSheet.swift`(6)、`OpenProjectSheet.swift`(4)、`SidebarIconCustomizationSheet.swift`(2)、`SSHRawConfigSheet.swift`(1)、`SettingsSheet.swift` 剩余 Form 内 ~20 处 | 系统色 → token |
| B5-1 | `Treemux/UI/Components/CommandPaletteView.swift`、`Treemux/UI/Components/AgentActivityPopover.swift`、`Treemux/UI/Sidebar/SidebarItemIconView.swift`（SidebarIconCatalog 瓦片）、`Treemux/UI/FileBrowser/FileTreePanelView.swift`（L511 色条） | §4.1/§5.9 对应项 |

### 8.4 测试调整

| 文件 | 动作 |
|---|---|
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/ThemeLoaderTests.swift` | **删除**（含 `testYamsDependencyIsLinked`） |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/BuiltInThemesTests.swift` | 重写：`all.count == 2`、两者 `validate()`、`theme(for:system:)` 映射（light/dark/system×aqua/darkAqua）、id 稳定、§2.9 全部对比度断言（新增 `ContrastMath` 测试助手） |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/ThemeModelTests.swift` | 去 `import Yams`，用 Swift 字面量构造 `Theme` 测 `validate()`（含 8 位 hex alpha 校验、缺字段） |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/ThemeTests.swift` | 默认 → `treemux-light`；`setAppearance(.dark)` 切换；`.themeDidChange` 通知；system 模式注入 `systemAppearance` 可测 |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/ThemeManagerDerivedColorTests.swift`、`ThemeManagerOnAccentTests.swift`、`RenderedMarkdownViewTests.swift`（L1334/1405） | `ThemeManager()` → `ThemeManager(appearance: .light, systemAppearance: …)`；删 `shellAccent` 用例 |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/ObservableBridgeTests.swift`（L47-63） | `reloadThemes()` 用例 → "setAppearance 与 system 翻转各 fire 一次、无 replay"；新增跨窗口同步用例（两个 manager，一个 set，另一个 `activeTheme.id` 跟随） |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/PersistenceTests.swift` | 默认 `.light`；枚举 round-trip；legacy JSON（`activeThemeID` + `appearance: "system"`）→ `.light`；新格式 round-trip |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/WindowManagerTests.swift`（L360/394）、`SidebarDetachFilterTests.swift`（L24）、`SidebarLiveRefreshTests.swift`（L50/126） | `ThemeManager(activeThemeID:)` → `ThemeManager(appearance: .light, systemAppearance:)`；`SidebarLiveRefreshTests` tearDown 注释更新 |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/GhosttyTerminalConfigTests.swift` | 断言 `minimum-contrast = 3.0`、`palette-generate = true`、`palette-harmonious` 仅 light、`cursor-text`/`selection-foreground` 显式写出 |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/DesignSystemTests.swift` | L14 `Spacing.md` 断言删除，改 `pN` 表；L21-28 Radius 改 4/6/8/12/16；新增 `Motion` 断言 |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/DesignFontsTests.swift` | 新角色断言 |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/ButtonStylesTests.swift` | 改为 `TreemuxButtonStyle` kind/size 矩阵断言 |
| `/Users/yanu/Documents/code/Terminal/treemux/TreemuxTests/CodeHighlightThemeTests.swift`、`CodeHighlightThemeThemingTests.swift` | `comment == ui.textSecondary` |

### 8.5 验证步骤

```bash
cd /Users/yanu/Documents/code/Terminal/treemux/.worktrees/feat+visual-refresh-light-dark
xcodegen generate                                   # 去 Yams 后必须重新生成
xcodebuild -project Treemux.xcodeproj -scheme Treemux -configuration Debug -destination 'platform=macOS' build
xcodebuild -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS' test \
  -only-testing:TreemuxTests/BuiltInThemesTests -only-testing:TreemuxTests/ThemeTests \
  -only-testing:TreemuxTests/ThemeModelTests -only-testing:TreemuxTests/PersistenceTests \
  -only-testing:TreemuxTests/ObservableBridgeTests -only-testing:TreemuxTests/GhosttyTerminalConfigTests \
  -only-testing:TreemuxTests/DesignSystemTests -only-testing:TreemuxTests/ButtonStylesTests \
  -only-testing:TreemuxTests/CodeHighlightThemeTests -only-testing:TreemuxTests/WindowManagerTests \
  -only-testing:TreemuxTests/SidebarLiveRefreshTests -only-testing:TreemuxTests/SidebarDetachFilterTests
python3 scripts/check-i18n.py                        # 期望 i18n OK: 532 keys（536 − 10 删 + 6 增，以实际为准）
python3 scripts/check-design-tokens.py               # 期望 0 errors（Phase A 只开 font/cornerRadius 两条规则）
grep -rn "import Yams" Treemux TreemuxTests          # 期望无输出
grep -rn -E "\.foregroundStyle\(\.tertiary\)" Treemux  # 期望无输出
```

编译通过后告知卡皮巴拉运行（编号以实际 DerivedData 目录为准）：
`rm -rf ~/.treemux-debug/ && open ~/Library/Developer/Xcode/DerivedData/Treemux-<编号>/Build/Products/Debug/Treemux.app`

**手动验收清单**

1. 用**旧** settings.json（含 `activeThemeID` 与 `appearance: "system"`）启动 → 落地浅色；重开设置 → 外观页 Light 卡选中。
2. 三卡片切换即时生效（主窗口 + detached 窗口 + 侧边栏行 + Ghostty 背景 + 标题栏），Cancel 回滚，Save 后 `settings.json` 只写 `appearance`。
3. Auto 模式下在系统设置切换深浅：所有窗口、sheet、侧边栏文字、Ghostty 同步，且只触发一次 Ghostty 配置重写（可用 `PerfSignpost` / 日志确认）。
4. 对比度抽查：浅色侧边栏分支名、pane cwd、代码注释在两种外观下可读；无 `.tertiary` 残留。
5. 侧边栏：选中行 raised 面 + 阴影无裁切/叠影（滚动到边缘、相邻行连续选中）；hover 淡入 120 / 淡出 80；无描边。
6. Tab：下划线 2pt 蓝、hover 面淡入、关闭按钮 hover/选中显示且不截走点击；子 Tab chip 无下划线。
7. pane：r12 + 1px 发丝线；分屏时聚焦 pane 1.5pt 蓝环；分隔条默认不可见、hover 出把手、拖拽显示 2pt 蓝线；首个 pane 无底色闪烁。
8. 命令面板：⌘⇧P 淡入 + 轻微缩放，不透明 raised，遮罩 0.2；Esc 淡出 160ms。
9. 工具栏：三组玻璃胶囊（macOS 26+）、无 tint、全屏进出无白条。
10. 终端：浅色 Claude Code 反色框、`ls`、`bat`、`lazygit`、`fzf` 可读；tmux 状态栏 black-on-green 在浅色下翻白（预期，记录）；深色 cursor `#2f81f7` 可见。
11. 系统浅色 + 应用深色：主菜单栏菜单是否为深色（决定是否给 `NSApp.mainMenu.appearance` 赋值）。
12. Reduce Motion 开启：无位移/缩放动画，hover 仍淡入。
13. 设置页：侧栏 220 与主窗口同色、标题 17、底栏 56、按钮 28；"Sidebar Icons" 不截断。

---

## 9. 争议记录（专家分歧与裁决）

| # | 分歧 | 各方立场 | **裁决** | 理由 |
|---|---|---|---|---|
| 1 | 侧边栏选中：accent 实心 vs 中性叠加 vs raised 面 | color 初版 accent 实心（后撤回为 10% 叠加）；component/platform/motion 中性 5–10% 叠加；layout 像素实测 Rex = raised #fafbfc + 阴影 | **raised 面 + 阴影** | 用户要"和 Rex 一样"，layout 有活跃窗口 screencapture 证据；accent 经济性（蓝只给 Tab 下划线/按钮/焦点环/铃铛）；窗口失焦无需处理；`SidebarIconCatalog` 多彩瓦片压在蓝底上会打架。alpha 叠加在浅色是"变暗"、Rex 是"变亮"，方向相反 |
| 2 | hover / selected alpha | Rex 4.1/7.9（layout、platform）；5/8（color）；6/10/12（component） | **hover 5%、selected 8%、control 3%、pressed 12%** | 四方 revisions 后收敛于 5/8；实算 5% 在 sidebar 1.096（可感）、8% 1.160；pressed 12% 只给按钮，侧边栏不叠第三层 |
| 3 | 主 Tab 语法：下划线 vs 面 | layout 初版 raised 面 + 1px border 去下划线；component/color/motion/platform 下划线 | **下划线 2pt `accent`** | 浅色 raised 对 window 仅 1.035、对 pane 1.017，"面"在白纸上不可见；accent 对 pane 5.06 / 5.22 面积无关最强信号；零轨道色；与侧边栏"面"形成父面/子线层级。颜色取 `accent`（4.97/5.41）而非 `accentSolid`（4.84/5.16） |
| 4 | 终端 pane 常驻描边 | component 去描边改间隙 + 聚焦环；layout/terminal/color 保留 1px hairline（Rex 实测沟槽 + 双侧发丝线） | **保留 1px `hairline`** + 8pt 沟槽 + 聚焦 pane 1.5pt `focusRing` 替换 | 终端面对画布 1.07 / 对画布深色 1.02，间隙不构成边界；hairline 1.217 / 1.448 不会"脏"；聚焦环 alpha 35% 只有 1.68 不达 2.4.11，改实线 |
| 5 | `minimum-contrast` 1.4 vs 3.0 | platform 初版 1.4；terminal/color/layout 3.0 | **3.0 两态** | Ghostty 实现是替换为纯黑白；1.4 留下 1.6–2.5 大片不可读；文档推荐 ≥ 3；前提（默认底上全部 ≥ 3.04）满足。保留回滚到 2.5 的一行 |
| 6 | `palette-generate / palette-harmonious` | terminal 初版仅浅色 → 改 generate 两态、harmonious 仅浅色；color 主张两态都开（Rex 如此）；platform 仅浅色 | **generate 两态；harmonious 仅浅色** | 文档：generate 从 16 色派生与明暗无关；harmonious 是"反转顺序适配浅底"，深色原生方向反转只会破坏 legacy 假设。置信度 medium，实测后定稿 |
| 7 | 浅色 ANSI bright 行 | terminal 初版压暗 5 槽 → 改回 Rex 原值；color/layout 接受压暗 | **Rex 原值**，压暗为备选 | fidelity；`bold-is-bright` 已废弃，`ls` 不走 bright；最低 3.04 ≥ 3.0 |
| 8 | cursor / cursorText | color：Rex 原值（cursorText #b6d8ff）；terminal：cursor = ansi[4]（深 #58a6ff）、cursorText = 背景 | **cursor ≡ accentSolid（Rex 原值 #0969da / #2f81f7）；cursorText = 背景** | 规则统一、可测试、与 primary 按钮同色；5.05 对 bar 光标足够；Rex 的 cursorText 3.5 不达标 |
| 9 | 代码注释 / cwd / eyebrow 颜色 | color 初版 textMuted；terminal/layout textSecondary | **textSecondary** | textMuted 3.43 在 pane 上不可读；GitHub 自身注释用 #6e7781（4.55）；`textMuted` 只给图标/占位/禁用 |
| 10 | 命令面板材质 | component 初版 26+ glassEffect / 15 material → 让步不透明 raised；platform 不加 glass；layout 不透明 raised；motion 接受玻璃但反对 `.interactive()` | **不透明 raised + borderStrong + 阴影，两套系统一致** | 浅色白纸上 `.ultraThinMaterial` 对比不可控；避免两套视觉；Apple "Avoid overusing" |
| 11 | 主题切换动画 | motion 初版快照遮罩 240ms → P3；platform/terminal 反对遮罩 | **不做遮罩**，三路径同 tick + 首 surface seed | `cacheDisplay` 截不到 CAMetalLayer，终端是注视焦点；AppKit 原生外观切换本就硬切；Auto 下切换发生在用户打字时 |
| 12 | Tab 指示条动画 | motion matchedGeometryEffect；layout/platform onGeometryChange 浮层条 | **浮层条**（Phase B） | 横向 ScrollView + 拖拽换位下 matchedGeometry 坐标漂移风险；浮层条与下划线语法天然匹配 |
| 13 | 按压缩放 | platform 建议所有按钮 spring；component color-first；motion 初版 0.95 全部 → 仅 hero 0.97 | **24pt 按钮 color-only；hero 0.97** | 系统 NSButton 按下不缩放；1.2pt 位移无感知却触发布局重绘；与 Reduce Motion 路径合一 |
| 14 | 设置 Sheet 尺寸 / 底栏按钮高度 | layout 720×520 底栏 32 高按钮；component 底栏 28 高（系统 large）；platform 24 | **720×520 / min 640×460，底栏 56 = 14+28+14，按钮 28** | 180 侧栏会截断 "Sidebar Icons"，三卡片需 392pt；28 是系统 large 刻度，与 alert 按钮同级 |
| 15 | Radius 表 | component 初版 {4,6,8,12,pill} → 改 {4,6,8,10,14}；layout 初版 {4,6,8,10,14} → 改 {4,6,8,12,16} | **{4, 6, 8, 12, 16, pill}** | Radix 同构；10/14 不在任何刻度上；Rex pane 外角 ≈11–12 → 12 |
| 16 | 侧边栏选中几何 | layout inset(12,1) r6；component/platform inset(8,2) r8 | **inset(8,2) r8 continuous** | 8/2 在 4pt 网格；Rex 实测 r≈8；与 Tab hover 面、文件树行同一圆角 |
| 17 | workspace 行高 | layout 初版 40 双行 → 32 单行；component 32 单行 | **32 单行**（Phase B） | 所有参照（Rex 30 / Finder 32 / Xcode / VS Code / Linear）均单行；分支名常显 + 行按钮 hover 显示（不替换信息） |
| 18 | `NSApp.appearance` | component 初版设为主题外观；layout/platform 恒 nil；platform 修订：forced 时设、Auto 时 nil | **forced 设 `.aqua/.darkAqua`，Auto 为 nil** | Auto 必须为 nil 才能跟随；forced 时设值让 NSMenu/子窗口/detached 一致；顺序：同步 manager → post → 设 NSApp.appearance |
| 19 | 64 处系统语义色 | color 初版三阶段保留 Form 内 ~20 处 → 撤回全换；platform 初版全换 → 改回三阶段；component "同进同退" | **全换** | `.secondary` 在 Form 白底上 3.91、`.tertiary` 1.87 同样不达标；同一 Sheet 两种灰不可接受 |
| 20 | 焦点环 | color 实线 2px 全局；platform 指出系统控件环不可控 | **自绘控件 1.5pt `focusRing`；系统控件保留系统环** | `keyboardFocusIndicatorColor` = 用户系统强调色，主题改不了；DESIGN.md 注明 |
| 21 | scrollbar token | color 新增；platform 无消费者 | **不加** | 系统 overlay scroller 不读主题 |
| 22 | 老用户迁移 | platform 尊重旧值（treemux-dark → .dark）；color 列为决策点 | **全部落地 `.light`** | 旧默认即 dark，无法区分显式选择；旧主题已不存在；产品决策"默认浅色"；一行可改回 |
| 23 | 跟随系统 v1 | color/platform/motion 支持；terminal 不反对 | **v1 支持 Auto**，默认仍 Light | 成本只是 KVO + 跨窗口同步（后者是现存缺陷必须修） |
| 24 | 设置即时生效去底栏 | layout 初版阶段二 → 撤回；platform 保留草稿 | **保留 Save-Cancel**，整体即时生效 → Phase C | 整张 Sheet 统一语义 |
| 25 | `ToolbarSpacer` | layout 直接用；platform 探针 15 目标 typecheck 失败 | **`#available(macOS 26)` 门控** | 部署目标 15 |
| 26 | 浅色侧边栏参照：token #eceef2 vs 实测 #f9f9f9 | layout 实测 Rex 活跃窗口侧边栏 #f9f9f9（比画布亮） | **采用 token #eceef2**，列为未决 | 实测值与终端 #fff 仅 1.053，分区全靠 1pt 分隔线，扁平到几乎无层级；token 值有明确 ΔL* 规则且两态对称；若卡皮巴拉确认喜欢"几乎全白"，只改 `sidebar` 一个 token（§10） |

---

## 10. 未决事项

| # | 事项 | 建议 | 影响 |
|---|---|---|---|
| 1 | **Rex 浅色侧边栏是"灰一档"还是"几乎全白"**：token `--super-sidebar` #eceef2（ΔL* −3.2）vs layout 实测 #f9f9f9（+0.7，靠 1pt #d9dcdc 分隔线分区）。请卡皮巴拉看一眼自己的 Rex 截图确认 | 采用 token #eceef2（两态对称、与画布有明确层级）；若选实测值，改 `sidebar: #f9f9f9` 并把 `List(.sidebar)` 同步，尺寸系统不变 | 1 个 token |
| 2 | 老用户 `activeThemeID = treemux-dark` 是否尊重（→ `.dark`） | 本文：全部落地 `.light`；若卡皮巴拉自己升级后想保留深色，改 `AppSettings.swift` 迁移一行 | 1 行 |
| 3 | 终端选区反色（浅色下整块黑底白字）是否接受 | 接受（Rex/Ghostty 默认）；备选 tint `#cee1f8` / `#264f78` + `selection-foreground = cell-foreground` 需加透传，且 min-contrast 3.0 会把选区里暗字翻黑 | `GhosttyTerminalConfig.swift` 2 行 |
| 4 | `minimum-contrast 3.0` 副作用：浅色下 tmux 状态栏 black-on-green 翻白 | 验收项 10 实测 Claude Code / tmux / lazygit / bat / lsd 后拍板；不可接受退到 2.5 | 1 行 |
| 5 | 浅色 ANSI bright 行是否压暗（`#a06f00 #1f6feb #9559ee #258598 #818b98`，最低 3.45） | 本文取 Rex 原值；若 bat / fzf / starship / neovim 在白底用 8–15 槽作正文可读性差，切压暗表 | `BuiltInThemes.swift` 5 值 |
| 6 | 深色 primary 按钮 / cursor："亮蓝 #2f81f7 + 深字"（Rex，5.05）vs "#1f6feb + 白字"（Primer，4.63） | 本文 Rex；不要 #2f81f7 + 白字（3.75） | 2 个 token |
| 7 | 深色态 `palette-harmonious` 是否跟 Rex 一样开启 | 本文关闭；lazygit / fzf / k9s 实测后定 | 1 行 |
| 8 | 主菜单在"系统浅色 + 应用深色"下是否为浅色 | 验收项 11 截图；若是，对 `NSApp.mainMenu.appearance` 跟随 key window 设置 | `WindowContext.swift` 数行 |
| 9 | 侧边栏选中面阴影在 NSHostingView 行内是否被裁切 / 相邻行叠影 | 验收项 5；若有问题退回"raised 面无阴影"，或改为 selected 10% 叠加 | `SidebarNodeRow.swift` 1 行 |
| 10 | Phase B 的 Tab 栏常显 + 合并单 pane header（最大结构改动）是否与 Phase A 同版发布 | 分版：Phase A 先落地配色与形状，Phase B 单独 PR | 排期 |
| 11 | Rex 式三级树 IA（Tab 进侧边栏、横向 Tab 栏移除）是否纳入路线图 | 记录为 Phase C；本次横向 Tab 栏投资以"够用"为度 | 路线图 |
| 12 | 工具栏 "+" 归 trailing（HIG）还是挪到 leading 紧跟侧边栏开关（Rex 手感） | 本文 trailing（HIG） | 1 处 |
| 13 | `Form .grouped` 背景是否接管为 token（`.scrollContentBackground(.hidden)` + `windowBackground`） | 本次不接管（系统 white/#1e1e1e ≈ raised）；与 Sheets 批次一起评估 | Phase B |
| 14 | 设置 Sheet 是否可拖拽缩放（`.frame(min:ideal:max:)` 在 `.sheet` 中的行为需实测） | 若不可缩放则固定 720×520 | 1 处 |

---

## 11. 修订记录（实施后）

| 日期 | 修订 | 原因 |
|---|---|---|
| 2026-12-02 | **主 Tab 语法改为「中性 raised 胶囊 + 非激活细线」，取消 2pt accent 下划线**：激活 tab = `raised` 填充 r8 + 1px 描边（浅色 `borderStrong`、深色 `hairline`）+ 浅色 `Shadow.selection`；非激活 tab 透明、hover 5% 填充，两个相邻非激活 tab 之间画 1×16pt 细线（浅色 `borderStrong`、深色 `hairline`，hover 任一侧时淡出，不参与布局）；tab 间距 4pt；"+" 紧贴最后一个 tab，溢出滚动时钉在栏尾并加 `window` 渐隐；Tab 栏不再画底线（下方 r12 pane 卡已是边界）。§5.2、§9 #3、§6.2 #13 相应作废 | 实机 2 tab 场景下划线语法失效：两个长 mono 标题仅隔 2pt、激活态只有一条蓝线，用户反馈「都容到一起了」。重新评估后（含外部设计顾问意见）：只在非激活 tab 间画线在 2 tab 时一根线都画不出；卡片 + 蓝线是双重强调且偏 Web 风；raised 胶囊与侧边栏选中面、Tahoe 玻璃胶囊同语言，accent 只剩焦点环 / 主按钮 / 未读铃铛 |
| 2026-12-02 | 终端 surface 增加 `window-padding-x/y = 8` | r12 白卡内首行文字贴着圆角顶边，读作被裁切 |
| 2026-12-02 | 侧边栏 `SidebarCellView` 取消裁切后必须显式关闭 `NSHostingView.focusRingType` | 选中面阴影溢出 1pt 被裁（§10 #9）；不裁切后系统键盘焦点环露出，形成蓝环 |
| 2026-12-02 | `Form .grouped` 画布实测为不透明系统色（浅 #ffffff / 深 #282828），设置页详情列改用 `Color(nsColor: .windowBackgroundColor)`（实测与画布同值），去掉外层 ScrollView 与 4pt 内边距 | 原 `raisedColor` 底在 Form 页面露不出来，深色下头部→内容出现台阶 |
| 2026-12-02 | **第二轮用户评审后的再修订**：(1) 侧边栏选中改为中性 `selected` 8% 填充（r8，inset (8,2)，无阴影），不再用 raised 白卡——在 32pt 行 + 单字符标题上它读作悬空的白药丸；行高改 28/24（workspace 瓦片 20），浅色 `sidebar` 由 #eceef2 提亮到 #f2f4f7（Rex 实测 #f9f9f9）；§2.9 #6 的 `raised vs sidebar ≥ 1.10` 不变量改为「激活 tab 段 vs 轨道 ≥ 1.15」。(2) 主 Tab 栏改为**分段轨道**：整条 r8 轨道（浅色 `selected` 8% / 深色 `hover` 5%，栏高 32、轨道 28、段 24 r6 同心、段距 2pt），激活段浅色用终端背景色 #fff + `Shadow.selection`、深色用 `raised` + `selected` 叠加；非激活段透明 + hover 5%，相邻非激活段间 1×14pt 细线（浅 `borderStrong` / 深 `hairline`，hover 淡出）；"+" 固定在轨道末端（溢出时钉住，无渐隐——半透明轨道上叠加会出现暗带）；单 tab 隐藏 ×，cwd 右对齐填充轨道；去掉分组 eyebrow 图标（与首个 tab 的 kind 图标双绘），仅保留分组间 1×16 发丝线 | 用户：「侧边栏 UI 不好看」「tab UI 依旧不好看」；外部设计顾问独立得出同一结论（Finder/Tahoe 中性填充 + Tahoe Safari 紧凑 Tab 栏 / 分段控件语法） |
| 2026-12-02 | **第三轮用户评审修订**：(1) 侧边栏选中恢复为白色 raised 卡 + 浅色软阴影（用户明确要求「颜色改回去」；8% 灰填充被形容为「灰灰的」），浅色 `sidebar` 恢复 #eceef2；行高保持 28/24。(2) Tab 轨道四周留白统一为 2pt（原左右 8pt）。(3) 激活 tab 恢复为带 1px `borderStrong` 描边的 raised 胶囊（深色 raised + 8% + hairline 描边）；**tab 宽度改为等分**（`TabBarLayout.uniformWidth`：可用宽度 / 数量，夹在 96–240；溢出时同缩到 96 再滚动），内容自适应模型作废——用户要求「不管什么时候 tab 的大小都应该一致」；文件子 tab 同样等分。 | 用户反馈 |
| 2026-12-02 | **第四轮用户评审修订**：(1) 侧边栏选中面/hover 面从 SwiftUI 单元格内容挪到 AppKit 行视图（`SidebarRowView` 的两个 CALayer，位于内容与 disclosure 三角形之下）：整行宽度、四周统一 inset 2pt、r8 continuous、浅色软阴影、hover 5%（Core Animation 120/80ms）；覆盖 `drawSelection`/`drawBackground` 关掉 Tahoe 在 `.none` 之外仍绘制的系统灰胶囊。原因：单元格受 disclosure 列与右侧预留影响左右各缩进 16–25pt，SwiftUI 面永远做不到「左右留白 = 上下留白」。(2) Tab 轨道左右留白改回 8pt 与下方 pane 卡对齐（上一条的 2pt 尝试被用户否决）。 | 用户反馈 |
