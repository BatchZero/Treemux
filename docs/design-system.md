# Treemux 设计语言与 UI 开发规范（`Quiet Precision`）

> **适用范围**：Treemux macOS 客户端全部 SwiftUI / AppKit 视图、弹窗、设置页与终端外壳  
> **状态**：权威现行规范（Single Source of Truth），所有新增界面与 UI 改动均须严格遵循  
> **基准提交**：`1d5a76b`（2026-12-04）

---

## 1. 设计哲学：`Quiet Precision`（静谧精密 · 原生器物感）

Treemux 是一款基于原生 SwiftUI + AppKit + `libghostty` 的多工作区终端与开发工作台。全局设计语言定义为 **`Quiet Precision`**，遵循五条核心原则：

1. **导航浮层顺应 macOS 原生，内容舞台坚守精密克制**
   - 窗口工具栏（Unified Titlebar / Toolbar）与系统菜单遵循 Apple HIG（macOS 15–26 Liquid Glass / Vibrancy 导航层范式），不手工覆写系统玻璃胶囊。
   - 主工作区（终端、文件树、代码编辑器、设置表单、业务弹窗）严禁滥用高透明模糊；层次依靠**清晰明度阶梯 + 1px 发丝内描边 + 1px 顶部受光高光（Top Specular Highlight）+ 极克制阴影**营造精密器物触感。
2. **终端与 App 外壳同源一体**
   - 每一套主题同时驱动全应用 UI Chrome 与 Ghostty 终端配色（含语法高亮），杜绝“外壳一套色、终端黑盒子”的割裂感。
3. **一个层级一种语法，全应用组件零分裂**
   - 禁止在同一应用中混用自绘组件、系统默认 `Form(.grouped)` / `.bordered` 控件与裸 `.plain` 文本按钮。
   - 终端工作区与文件浏览器共享同一套 **Unified `r12` Stage Frame（统一浮卡舞台）**，切换 Tab 时容器边界绝不跳变。
4. **高频操作零粘滞，空间切换有因果，后台零耗电**
   - 终端输入、光标、分屏焦点切换、命令面板方向键上下移动必须 **0ms 瞬时响应**。
   - 高频空间切换（Tab 滑块、分段器、文件树折叠箭头、通知条进出）使用短促、无拖影的弹簧/缓动曲线；Agent 状态提供克制分级的活性微动效，并在窗口失焦或开启 Reduce Motion 时自动暂停。
5. **所有视觉值必须走 Token，并受自动化检查与单测守门**
   - 颜色走 `ThemeManager`，间距走 `Spacing`，圆角走 `Radius`，字体走 `DesignFonts`，动效走 `Motion`，控件走 `TreemuxButtonStyle` / `IconButtonStyle` / `.treemuxField()` / `TreemuxControls.swift`。

---

## 2. 色彩与主题架构（Color & Theme Architecture）

核心源码：
- Token 结构与校验：`Treemux/Domain/Theme.swift`
- 内置精选主题表：`Treemux/Domain/BuiltInThemes.swift`
- 运行时分发与访问器：`Treemux/UI/Theme/ThemeManager.swift`
- 主题偏好持久化：`Treemux/Domain/AppSettings.swift`

### 2.1 内置精选主题包（`ThemePreset` × `AppearanceMode`）

Treemux 内置 4 套经过 WCAG 全量验算的双态主题（共 8 个 `Theme` 实例），每套均同时提供浅色与深色皮肤，由用户选择的 `AppearanceMode`（`.light` / `.dark` / `.system`）与 `ThemePreset` 共同解析：

| `ThemePreset` | 浅色皮肤 | 深色皮肤 | 气质定位 |
|---|---|---|---|
| `.studio`（默认） | `Studio Light` (`treemux-light`) | `Obsidian Dark` (`treemux-dark`) | 清雅中性石墨与深邃钴蓝 |
| `.sand` | `Warm Sand Light` (`treemux-sand-light`) | `Warm Sand Dark` (`treemux-sand-dark`) | 护眼暖纸与温暖深棕（赤陶点缀） |
| `.nordic` | `Nordic Mist Light` (`treemux-nordic-light`) | `Nordic Mist Dark` (`treemux-nordic-dark`) | 静谧北欧冷雾与极夜冰蓝 |
| `.midnight` | `Midnight Light` (`treemux-midnight-light`) | `Midnight OLED` (`treemux-midnight-dark`) | 纯黑 OLED 极致对比与靛紫 |

此外，用户可在「设置 → 外观」中调节：
- **`SidebarSurfaceStyle`**：`.tinted`（柔和着色区分导航栏与主画布）或 `.matchCanvas`（侧边栏底色与 `window` 画布无缝融合）。
- **`dimInactivePanes`**：开启后在多分屏模式下轻柔降低非聚焦窗格的视觉权重（`0.88` 透明度与次级标题色），焦点清晰而不刺眼。

### 2.2 六层表面阶梯（Surface Elevation Ladder）

任何界面开发必须严格按层级选择表面 Token，**禁止跳层或自行叠加任意黑/白透明度制造灰块**：

| 层级 | Token (`ThemeUIColors`) | `ThemeManager` 访问器 | Studio Light | Obsidian Dark | 适用场景 |
|---|---|---|---|---|---|
| 0 | `window` | `theme.windowBackground` | `#F3F5F8` | `#0A0C10` | 主窗口画布底板、浮卡外围衬底、设置页与 Sheet 底板 |
| 1 | `sidebar` | `theme.sidebarBackground` | `#EAECEF` | `#101319` | 主侧边栏、设置页左侧导航栏（受 `sidebarSurfaceStyle` 控制） |
| 2 | `terminal.background` | `theme.terminalBackgroundColor` | `#FFFFFF` | `#0D1016` | Ghostty 终端与代码编辑区画布 |
| 3 | `pane` | `theme.paneBackground` | `#F7F8FA` | `#131720` | 窗格顶栏、文件树面板、子 Tab 栏、Sheet/Settings 底栏 |
| 4 | `raised` | `theme.raisedColor` | `#FFFFFF` | `#1C212B` | 侧边栏选中卡、激活 Tab 滑块、Secondary 按钮、输入框、Settings 卡片 |
| 5 | `elevated` | `theme.elevatedColor` | `#FFFFFF` | `#232936` | Command Palette、Popover、全局 Toast 浮层 |

### 2.3 结构、光泽、叠加层与语义 Token 速查表

| 分类 | Token | `ThemeManager` 访问器 | 用途与硬约束 |
|---|---|---|---|
| **边框** | `hairline` | `theme.hairlineColor` | 1pt 结构分隔线、统一舞台与设置卡片外描边 |
| | `borderStrong` | `theme.borderStrongColor` | Secondary 按钮、输入框、Command Palette / Toast 外描边 |
| **物理光泽与遮罩** | `innerHighlight` | `theme.innerHighlightColor` | `#RRGGBBAA`；搭配 `TopSpecularHighlight` 绘制 1px 顶部受光高光 |
| | `scrim` | `theme.scrimColor` | `#RRGGBBAA`；Command Palette 等模态背景压暗遮罩（严禁硬编码 `Color.black.opacity(...)`） |
| | `dropTarget` | `theme.dropTargetColor` | `#RRGGBBAA`；分屏重排与文件拖拽上传目标区高亮 |
| **交互叠加层** | `control` | `theme.controlColor` | 锁定 `0x08` (3%)：键帽、角标、Segmented 轨道、未悬停底栏按钮 |
| | `hover` | `theme.hoverColor` | 锁定 `0x0D` (5%)：所有列表行、Tab、Ghost/Icon 按钮悬停底 |
| | `selected` | `theme.selectedColor` | 锁定 `0x14` (8%)：文件树选中行、激活态 Icon 按钮、远程目录选中行 |
| | `pressed` | `theme.pressedColor` | 锁定 `0x1F` (12%)：按下态瞬时叠加 |
| **文字阶梯** | `textPrimary` | `theme.textPrimary` | 主标题、正文、选中项标签（全表面对比度 $\ge 4.5:1$） |
| | `textSecondary` | `theme.textSecondary` | 副标题、路径、分支名、未选中 Tab、设置说明（全表面对比度 $\ge 4.5:1$） |
| | `textMuted` | `theme.textMuted` | **仅用于图标、占位符、禁用标签**（$\ge 3.0:1$）；**严禁用于可读正文或说明文字** |
| **品牌主色** | `accent` | `theme.accentColor` | 链接、激活图标、焦点强调、Working 状态点 |
| | `accentSolid` | `theme.accentSolidColor` | Primary / Hero 按钮实心底色 |
| | `onAccent` | `theme.onAccentColor` | `accentSolid` 上的文字与图标，**明暗两态一律纯白 `#FFFFFF`**（禁止深色亮蓝配黑字） |
| | `accentContainer` / `onAccentContainer` | `theme.accentContainerColor` / `theme.onAccentContainerColor` | 命令面板选中行、tmux 胶囊、录制中快捷键槽、信息 Banner |
| | `focusRing` | `theme.focusRingColor` | 自定义控件键盘焦点环、分屏活跃窗格柔和描边 |
| **语义状态对** | `success` / `successContainer` | `theme.successColor` / `theme.successContainerColor` | `Done` 完成、运行健康、`current` Worktree 徽章 |
| | `warning` / `warningContainer` | `theme.warningColor` / `theme.warningContainerColor` | **`Needs Attention / Blocked`**（琥珀金，与 Error 彻底语义分离，消除报错焦虑） |
| | `danger` / `dangerContainer` | `theme.dangerColor` / `theme.dangerContainerColor` | 真正错误（`Error`）、破坏性操作（`destructive`） |

### 2.4 不可违反的 WCAG 对比度不变量

任何新增或修改主题，都必须通过 `Theme.validate()` 与 `TreemuxTests/BuiltInThemesTests.swift` 全部校验：
- `textPrimary`、`textSecondary`、`accent` 在全部 6 个表面上对比度 $\ge 4.5:1$；
- `textMuted` 在全部 6 个表面上对比度 $\ge 3.0:1$；
- `onAccent` 在 `accentSolid` 上对比度 $\ge 4.5:1$；
- `accent` / `onAccentContainer` 在 `accentContainer` 上对比度 $\ge 4.5:1$；
- `success` / `warning` / `danger` 在 `window` 及各自 `*Container` 上对比度 $\ge 4.5:1$；
- 激活 Tab 滑块与轨道对比度 $\ge 1.15:1$；`hairline` 与终端背景对比度 $\ge 1.20:1$；
- `terminal.cursor` 与 `terminal.background` 对比度 $\ge 4.5:1$；`selectionText` 与 `selection` 对比度 $\ge 10:1$。

### 2.5 侧边栏 40 色图标色板规范

`Treemux/Domain/SidebarIcon.swift` 提供 40 套命名色板，必须通过 `palette.descriptor(for: appearance)` 解析：
- **Dark 模式**：深润着色底 + 亮色图标 + 低透明度同色边框（`0.28`）。
- **Light 模式**：自动派生清透柔彩底（Pastel Tint）+ 同色系深图标 + 柔和描边（`0.55`），避免浅色侧边栏出现沉重深色色块。
- **AppKit 嵌入红线**：`SidebarItemIconView`、`SidebarNodeRow`、`SidebarInfoBadge` 运行在 `NSOutlineView` 的 `NSHostingView` 中，**严禁在内部使用 `@Environment(ThemeManager.self)`**，必须由调用方以普通值参数传入 `theme` 或 `appearance: theme.activeTheme.appearance`。

---

## 3. 几何、间距、圆角与阴影（Geometry, Spacing & Elevation）

核心源码：`Treemux/UI/Theme/DesignSystem.swift`

### 3.1 4pt 空间网格（`Spacing`）

所有 `.padding(...)` 与 `HStack`/`VStack` 间距必须落在 `Spacing` Token 上（仅 1–2pt 微调允许字面量，`check-design-tokens.py` 自动检查）：

| Token | 数值 | 典型场景 |
|---|---|---|
| `Spacing.p2` | `2pt` | 列表行间微隙、轨道内嵌边距、标题与副标题微距 |
| `Spacing.p4` | `4pt` | 图标与文字紧凑间距、工作区顶部距 Tab 栏留白、角标水平内边距 |
| `Spacing.p8` | `8pt` | 标准元素间距、浮卡左右与底部外边距、控件水平内边距、卡片内列表边距 |
| `Spacing.p12` | `12pt` | 表单行垂直内边距、卡片网格间距、Sheet 底栏垂直内边距 |
| `Spacing.p16` | `16pt` | 区块卡片间距、Settings 行水平内边距、Toast 距窗口边缘距离 |
| `Spacing.p20` | `20pt` | Sheet 容器水平/顶部边距 |
| `Spacing.p24` | `24pt` | Settings 详情区左右边距 |
| `Spacing.p32` / `p48` / `p64` | `32 / 48 / 64pt` | 空状态留白、Command Palette 顶部悬停距 |

### 3.2 连续曲率与同心圆角（`Radius`）

1. **全量强制 `.continuous`**：任何圆角矩形必须写成 `RoundedRectangle(cornerRadius: Radius.xxx, style: .continuous)`，禁止缺省 `style:`（默认 `.circular` 与 macOS 超椭圆不匹配）。
2. **同心圆角法则**：嵌套容器的内圆角遵循公式：
   $$r_{\text{inner}} = \max(4,\; r_{\text{outer}} - \text{inset})$$
   例如：主 Tab 轨道 `Radius.md` (8pt) 内嵌 `Spacing.p2` (2pt) → Tab 滑块为 `Radius.sm` (6pt)；主工作区浮卡 `Radius.lg` (12pt) 内嵌 `Spacing.p4` (4pt) → 拖拽预览框为 `Radius.md` (8pt)。
3. **圆角阶梯**：

| Token | 数值 | 唯一适用场景 |
|---|---|---|
| `Radius.xs` | `4pt` | 键帽 `<Kbd>`、数量角标、紧凑按钮 (`compact`)、小号图标按钮 (`iconSmall`) |
| `Radius.sm` | `6pt` | 标准按钮 (`regular`/`large`)、中/大号图标按钮、文本输入框、侧边栏图标瓦片、文件子 Tab、远程目录行、主 Tab 滑块 |
| `Radius.md` | `8pt` | 主 Tab 轨道、Segmented 外壳、侧边栏选中卡、文件树行、命令面板行、空状态 Hero 按钮、Toast、内联圆角 Banner |
| `Radius.lg` | `12pt` | **统一工作区浮卡舞台（终端 & 文件浏览器）**、Settings 分组卡片、空状态图标托盘、Popover |
| `Radius.xl` | `16pt` | Command Palette 主卡片 |
| `Radius.pill` | `9999pt` | **仅限纯状态点、状态胶囊（`current` / `tmux`）、计数胶囊**；严禁用于大号方形操作按钮 |

### 3.3 阴影与顶部受光高光（`Shadow` & `TopSpecularHighlight`）

- **描边一律用 `.strokeBorder(..., lineWidth:)`**（内描边），禁止 `.stroke` 外溢导致 0.5pt 模糊或被裁剪。
- **物理微光泽**：所有 `primary` / `secondary` / `hero` 按钮、激活 Tab 滑块、Segmented 滑块、Settings 分组卡片、Command Palette、Toast、侧边栏选中卡统一叠加 `TopSpecularHighlight(cornerRadius:highlightColor:)`（1px 从顶向中渐变透明的受光边缘）。
- **阴影策略（`Shadow.resolvedColor(isDark:)`）**：
  - `Shadow.selection` / `Shadow.control`：浅色模式提供柔和环境微影，深色模式极轻或透明（靠明度阶梯 + 描边 + 顶部高光分离）。
  - `Shadow.popover`：用于 Command Palette、Toast 等高层浮窗，**深色模式必须保留深邃轮廓影（`#0000006B`, radius 18, y 8）**，确保浮层 cleanly 脱离暗色画布。

---

## 4. 排印系统（Typography — `DesignFonts`）

核心源码：`Treemux/UI/Theme/DesignFonts.swift`

Treemux 采用清晰的**双层字体分工**：
- **Chrome 层（SF Pro）**：用于菜单、弹窗标题、设置标签、按钮文案、说明文字、空状态。
- **Data 层（SF Mono）**：用于终端标题、Tab 名称、文件树文件名、路径、Git 分支、快捷键键帽、计数角标。

| 层级 | 常用 Role | 尺寸与字重 | 使用场景 |
|---|---|---|---|
| Chrome | `pageTitle` (+ `pageTitleTracking`) | `17pt semibold` (`-0.1`) | Sheet 与 Settings 顶部主标题 |
| | `emptyTitle` | `15pt semibold` | 空状态主标题 |
| | `searchField` | `15pt regular` | Command Palette 搜索输入 |
| | `sectionTitle` | `13pt semibold` | 侧边栏 Workspace 名、Popover 标题 |
| | `body` | `13pt regular` | 表单主标签、按钮文字、弹窗正文 |
| | `callout` | `12pt regular` | 副标题、设置页描述、内联 Banner、紧凑按钮 |
| | `caption` / `chromeStrong` | `11pt regular` / `semibold` | 分组标题、表单辅助说明、侧边栏 Section 头 |
| | `footnote` / `badgeLabel` | `10pt regular` / `medium` | 三级提示、状态胶囊文字（macOS 最小字号下限 `10pt`） |
| Data | `dataTitle` | `13pt mono medium` | 分屏终端窗格标题 |
| | `dataBody` | `13pt mono regular` | 舒适密度文件树、原始配置编辑器 |
| | `dataRow` / `dataRowMedium` / `dataRowSelected` | `12pt mono regular/medium/semibold` | 主 Tab 与文件子 Tab 标题、紧凑文件树行 |
| | `dataMeta` / `dataCaption` | `11pt mono medium/regular` | Git 分支、路径、快捷键、Worktree 行 |
| | `dataMicro` | `10pt mono semibold` | 分屏数角标、Popover 计数、键帽 |
| Glyph | `DesignFonts.glyph(_:weight:)` | 按需 | 所有 SF Symbols 图标尺寸 |

**排印硬规则**：
1. 禁止使用 `.font(.system(size:))` 与 `.bold`（全应用字重仅允许 `regular` / `medium` / `semibold`）。
2. 所有会动态变化的数字（计数徽章、字体偏移、行列号、版本号、传输统计）**必须**加 `.monospacedDigit()`，防止抖动。
3. 列表与导航项左侧的 SF Symbol 必须放入固定槽宽（如 `.frame(width: 16)` 或 `18`），确保纵向文字左边缘严格对齐。

---

## 5. 统一控件原语规范（Components & Controls）

核心源码：
- `Treemux/UI/Components/ButtonStyles.swift`
- `Treemux/UI/Components/FieldStyles.swift`
- `Treemux/UI/Components/TreemuxControls.swift`
- `Treemux/UI/Components/TreemuxEmptyState.swift`

### 5.1 文本按钮家族（`TreemuxButtonStyle`）

严禁在业务视图中裸写 `.buttonStyle(.bordered)`、`.buttonStyle(.borderless)` 或手写背景/悬停状态。统一调用 `.buttonStyle(.treemux(kind, size:))` 或快捷方式（`.primary` / `.secondary` / `.ghost` / `.destructive` / `.destructiveProminent` / `.hero`）：

| `Size` | 高度 | 水平内边距 | 圆角 | 典型场景 |
|---|---|---|---|---|
| `.compact` | `22pt` | `8pt` | `Radius.xs` (4pt) | 内联 Banner 动作、快捷键行 Reset/Disable、传输条动作 |
| `.regular` | `26pt` | `12pt` | `Radius.sm` (6pt) | 表单行按钮（Choose… / New Server / Check for Updates…） |
| `.large` | `30pt` | `16pt` | `Radius.sm` (6pt) | 所有 Sheet 与 Settings 底栏（Cancel / Save / Open） |
| `.hero` | `36pt` | `20pt` | `Radius.md` (8pt) | 空状态主 CTA（采用精致连续圆角矩形，不再使用突兀大胶囊） |

### 5.2 图标按钮家族（`IconButtonStyle`）

全尺寸统一使用**连续圆角矩形（Squircle）**，禁止圆形与方形混用。支持 `isActive: Bool` 表达开关激活态：

| 快捷样式 | 尺寸 | 圆角 | 图标尺寸 | 典型场景 |
|---|---|---|---|---|
| `.iconSmall` | `22×22pt` | `Radius.xs` (4pt) | `11.5pt` | 终端窗格顶栏、表单小动作、删除图标 |
| `.iconMedium` | `26×26pt` | `Radius.sm` (6pt) | `13pt` | 文件树顶栏操作按钮 |
| `.iconLarge` | `28×28pt` | `Radius.sm` (6pt) | `14pt` | 主 Tab 栏新建 `+` 按钮 |

### 5.3 其余必用统一原语

| 组件 | 替代的旧写法 | 核心规范 |
|---|---|---|
| `.treemuxField(height: 28)` | `.textFieldStyle(.roundedBorder)` | `raised` 底 + `Radius.sm` + `borderStrong` 描边 + 聚焦变 `1.5pt focusRing` + 禁用系统焦点光环 |
| `TreemuxSegmentedControl` | `Picker(...).pickerStyle(.segmented)` | 外 `r8` 内 `r6` 同心圆角 + `matchedGeometryEffect` 滑动块 + 顶部高光（支持 `compact: true/false`） |
| `TreemuxInlineBanner` | 手写错误/提示 `HStack` | 统一 `info / warning / danger / success` 语义底色与图标，支持贴边模式与 `rounded: true` 卡片模式 |
| `TreemuxSheetContainer` | 各弹窗手写 Header / Body / Footer | 统一 `window` 底板、`20pt` 水平边距、顶部 `pageTitle`、`pane` 分隔底栏 |
| `TreemuxSettingsSection` & `TreemuxSettingsRow` | **`Form { ... }.formStyle(.grouped)`** | **彻底替代系统暖灰分组表单**；`raised` `r12` 卡片 + `TopSpecularHighlight` + 1px `hairline`；左侧文字强制 `minWidth: 0` 防止撑爆父容器 |
| `TreemuxKeyCap` / `ShortcutKeyCaps` | 手写文本快捷键提示 | `control` 底 + `Radius.xs (.continuous)` + `hairline` 描边 + 等宽小字号 |
| `TreemuxToastCenter.shared.show(_:tone:)` | 静音无反馈或阻塞式 `NSAlert` | 挂载于主窗口右下角（`TreemuxToastOverlay`），高 `34pt` `elevated` 浮条，2.2s 自动柔和淡出 |
| `TreemuxEmptyState` | 系统 `ContentUnavailableView` | `52×52pt r12` 微凸图标托盘 + `emptyTitle` + 限宽 `320pt` 副标题 + `.hero` 主按钮 + 可选快捷键脚栏 |

---

## 6. 动效与微交互体系（Motion System）

核心源码：`Treemux/UI/Theme/DesignSystem.swift`（`enum Motion`）

### 6.1 三层节律原则

| 层级 | 时长与曲线 | 适用场景 | 禁止事项 |
|---|---|---|---|
| **Tier 0：零延迟** | `0ms`（无动画） | 终端输入/滚动、点击或快捷键切分屏焦点、Command Palette 方向键上下移、右键菜单 | 严禁对 Ghostty `NSView` 容器本体施加逐帧 `frame` 弹簧或缩放过渡（会触发高频 `TIOCSWINSZ` 重排与闪烁） |
| **Tier 1：触觉微反馈** | `Motion.press` (`100ms easeOut`)<br>`Motion.hover` (`120ms easeOut`)<br>`Motion.hoverOut` (`80ms easeOut`)<br>`Motion.snappy` (`180ms snappy, bounce 0`) | 按钮按下 `0.98` 缩放、悬停浮现/快速消散、文件树/远程目录 `chevron.right` 旋转 `0° ↔ 90°`、多 Pane 工具图标悬停轻展 | 严禁给 Hover 加弹性回弹；悬停退出必须比进入更快以防拖影 |
| **Tier 2：空间连续性与活性呼吸** | `Motion.indicator` (`spring 0.22, bounce 0.08`)<br>`Motion.reorder` (`spring 0.24, bounce 0.16`)<br>`Motion.smooth` (`220ms smooth`)<br>`Motion.overlayIn/Out` (`220ms / 140ms`)<br>`Motion.breathing` (`1.8s`) / `Motion.attention` (`1.0s`) | 主 Tab / 文件子 Tab / Settings 导航 / Segmented 滑动指示器（`matchedGeometryEffect`）、Banner 与 Toast 入场、Agent 运行/待确认微脉冲 | 严禁高频闪烁或引发 Layout Shift；**所有循环动画必须监听 `controlActiveState` 与 `accessibilityReduceMotion`**，窗口失焦自动暂停以保证 0 后台耗电 |

### 6.2 工程落地铁律

1. **始终渲染状态层，仅动画 `.opacity`**：Hover/Selected/Dragging 层保持挂载在视图树中，只切换 `opacity`（避免条件 `if` 挂载造成闪烁或布局抖动，如 `SplitDivider` 拖拽线与 `TabButton` 关闭 `×`）。
2. **统一通过 `Motion.adaptive(_:reduceMotion:)` 适配无障碍**：开启 Reduce Motion 时，位移与弹簧降级为 `80ms` 轻淡入淡出，按下缩放归 `1.0`，循环呼吸脉冲停止为静态高对比圆点。
3. **侧边栏折叠交由 AppKit**：必须调用 `NSSplitViewController.toggleSidebar(_:)`，不要手写 SwiftUI 宽度动画挤压 Ghostty 终端。

---

## 7. 全应用 11 类界面布局红线（Screen-by-Screen Playbook）

后续扩展或重构任一界面，请先核对本节对应红线：

1. **主窗口与工具栏（`MainWindowView` / `WindowToolbar`）**
   - 保持 `NSWindow(contentViewController: NSHostingController)` + `.toolbar(removing: .sidebarToggle)` + 自定义 `navigation` 折叠按钮。
   - 右下角常驻 `.overlay { TreemuxToastOverlay() }` 承接轻量全局提示。
2. **导航侧边栏（`WorkspaceSidebarView` / `SidebarNodeRow` / `SidebarRowView`）**
   - `SectionHeaderRow`（本地 / 远程主机分组名）**必须垂直居中（`alignment: .leading`），禁止额外加 `.padding(.top)`**，否则会与左侧 AppKit 垂直居中的折叠箭头错位。
   - 选中行由 `SidebarRowView` 的 `CALayer` 绘制全宽 `r8` `raised` 卡片（深色模式配 `borderStrong` 描边与顶部 `CAGradientLayer` 受光高光），Worktree 子行左侧绘制 `1pt hairline` 垂直树干引导线。
   - 底部 `Open Project…` 入口由 `1px hairline` 分隔，采用 `30pt r8` 柔和框体并附右侧 `⌘O` 键帽。
3. **主 Tab 栏（`WorkspaceTabBarView`）**
   - 高 `34pt`，左右缩进 `Spacing.p8` 与下方 `r12` 舞台严格齐边；内部使用 `matchedGeometryEffect` 滑动 `r6` 选中卡。
   - 关闭 `×` 动画必须监听组合条件 `showsClose`（`isHovered || isSelected`），不能漏听 `isSelected`。
4. **终端工作区与分屏（`WorkspaceDetailView` / `TerminalPaneView` / `SplitNodeView` / `SplitDivider`）**
   - 浮卡外边距固定 `.padding(.top, Spacing.p4).padding(.horizontal, Spacing.p8).padding(.bottom, Spacing.p8)`，圆角 `Radius.lg`。
   - 多窗格活跃焦点采用温和的 `1.25pt focusRingColor.opacity(0.75)` + 可选非活跃窗格 `0.88` 轻柔衰减，不再使用刺眼粗边框。
   - 所有内嵌提示条（重连失败 / 远程服务器提示）统一走 `TreemuxInlineBanner` + `.compact` 按钮。
5. **文件浏览器与文档预览（`FileBrowserTabContentView` / `FileTreePanelView` / `FileSubTabBarView` / `DocumentViewerView`）**
   - **必须与终端同构**：外层套用与终端完全相同的 `r12` 浮卡舞台、`1px hairline` 描边、`TopSpecularHighlight` 与 `top:4 / h:8 / b:8` 外边距。
   - 文件子 Tab 使用 `matchedGeometryEffect` 滑动选中卡，未保存蓝点 Hover 时平滑切换为关闭 `×`。
   - Markdown / HTML 顶部模式切换使用 `TreemuxSegmentedControl`，Split 双栏使用 `SplitDivider`（禁止回退系统丑陋灰条 `HSplitView`）。
   - 文件树折叠箭头使用单一 `chevron.right` 配合 `.rotationEffect(.degrees(isExpanded ? 90 : 0))` 平滑旋转；拖拽高亮使用 `theme.dropTargetColor`。
6. **命令面板（`CommandPaletteView`）**
   - 遮罩用 `theme.scrimColor`，主体卡片用 `theme.elevatedColor` + `Radius.xl` + `TopSpecularHighlight` + 暗色深轮廓影；底部保留 `32pt` 键盘提示脚栏（`↑↓ / ↵ / esc`）。
   - 方向键移动保持 0ms 瞬时切换；严禁保留无实现的空闭包命令。
7. **Agent 活动中心（`AgentActivityPopover`）**
   - 背景与 `.presentationBackground` 均使用 `theme.elevatedColor`；列表按紧急度分区置顶：**需要关注（Needs Attention）→ 运行中（Working）→ 最近动态（Recent）**。
8. **空状态系统（`TreemuxEmptyState` / `EmptyTabStateView`）**
   - 统一使用 `52×52pt r12` 微凸图标托盘 + 限宽副标题 + `.hero` 圆角矩形 CTA + 可选快捷键提示。
9. **业务 Sheets 家族（`OpenProjectSheet` / `RemoteDirectoryBrowser` / `SSHServerEditSheet` / `SSHRawConfigSheet` / `SidebarIconCustomizationSheet` / `BatchUnsavedChangesSheet` / `FileTransferSummaryView`）**
   - 全部收口到 `TreemuxSheetContainer`；表单内分组用 `raised` + `hairline` 卡片包裹。
   - **树形列表红线（`RemoteDirectoryBrowser`）**：不要使用 `List(.plain)` 套系统 `DisclosureGroup`（会导致 `>` 紧贴卡片左边框且与图标间距失衡）；使用 `ScrollView` + `LazyVStack` + 自绘平滑旋转 `chevron.right` 与统一 `Radius.sm` 整行选中/悬停面。
10. **设置中心（`SettingsSheet` / `ShortcutRecorderButton`）**
    - **严禁使用 `Form(.grouped)` 与系统 `.windowBackgroundColor`**；全部 9 个 Tab 统一在 `theme.windowBackground` 画布上使用 `TreemuxSettingsSection` + `TreemuxSettingsRow`。
    - 弹窗使用固定稳固尺寸（`780 × 640`），左侧栏、右侧详情区与中间 `ScrollView` 全部施加 `.frame(minWidth: 0, maxWidth: .infinity)` + `.clipped()`，Footer 加 `.zIndex(1)`，确保切换任意 Tab 绝不挤压侧边栏或穿透底栏。
    - 快捷键录制器采用无边框 AppKit 捕获层 + 纯主题化 SwiftUI 键帽槽，禁止露出系统 `.rounded` bezel。
    - 外观页的实时预览项（`appearance`、`themePreset`、`sidebarSurfaceStyle`、`dimInactivePanes`）必须在点击 `Cancel` 时完整回滚。
11. **分离窗口与系统 Alert（`SingleWorkspaceWindowView` / `RemoteGroupWindowView` / `WindowManager`）**
    - 分离窗口的 SwiftUI `List` 侧边栏行必须挂载 `.detachedSidebarRowSurface(isSelected:theme:)`，保证选中与悬停态与主窗口 100% 一致。
    - AppKit `NSAlert` 默认会把第一个按钮设为高亮默认按钮；若需指定其他按钮为默认，必须显式将第一个按钮的 `keyEquivalent = ""`，且所有文案走 `String(localized: ..., bundle: L10n.bundle)`。

---

## 8. 提交前强制守门检查（Guardrails）

任何涉及 UI 或主题的 PR 合并前，必须全部通过以下四项检查：

```bash
# 1. 设计 Token 静态检查（必须 0 issues）
python3 scripts/check-design-tokens.py

# 2. 多语言完整性检查（新增可见文本须同步更新 Treemux/Localizable.xcstrings）
python3 scripts/check-i18n.py

# 3. 主题对比度、按钮体系与持久化单元测试
xcodebuild -project Treemux.xcodeproj -scheme Treemux -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -skipPackagePluginValidation \
  -only-testing:TreemuxTests/BuiltInThemesTests \
  -only-testing:TreemuxTests/ThemeTests \
  -only-testing:TreemuxTests/ThemeManagerOnAccentTests \
  -only-testing:TreemuxTests/ThemeManagerDerivedColorTests \
  -only-testing:TreemuxTests/CodeHighlightThemeThemingTests \
  -only-testing:TreemuxTests/ButtonStylesTests \
  -only-testing:TreemuxTests/PersistenceTests test

# 4. 如新增了 Swift 文件，先执行 xcodegen generate（注意保留被 .gitignore 的 Package.resolved）
```

### 十大绝对禁止反模式（Code Review 红线）
1. 在主题层之外硬编码 `Color(hex:)`、`Color(red:green:blue:)`、`Color.black.opacity(...)` 或 `.foregroundStyle(.tertiary)`。
2. 在页面中混用 `.buttonStyle(.bordered)` / `.borderless` / `.plain` 替代 `TreemuxButtonStyle` / `IconButtonStyle`。
3. 使用 `Form { ... }.formStyle(.grouped)` 引入系统暖灰画布割裂。
4. 使用无 `style: .continuous` 的 `RoundedRectangle` 或绕过 `Radius.*` / `Spacing.*` / `DesignFonts.*` 写魔法数字。
5. 深色模式实心主按钮使用亮色背景配黑色文字（必须深邃主色配纯白 `onAccent`）。
6. 把文件浏览器或新主 Tab 内容区做成无边距平铺，破坏统一 `r12` 浮卡舞台对齐。
7. 在 `SidebarNodeRow` / `SidebarItemIconView` / `SidebarInfoBadge` 内注入 `@Environment(ThemeManager.self)`（AppKit `NSHostingView` 崩溃红线）。
8. 对 Ghostty 终端视图本体施加逐帧 `frame`/缩放动画，或在后台/失焦窗口继续跑循环脉冲动画。
9. 在卡片内嵌套 `List(.plain)` + 系统 `DisclosureGroup` 导致箭头贴边错位，或给 `SectionHeaderRow` 加顶部 padding 破坏与折叠箭头的垂直居中。
10. 新增用户可见字符串却遗漏 `Localizable.xcstrings` 的 `zh-Hans` 翻译，或在 AppKit 侧漏写 `bundle: L10n.bundle`。
