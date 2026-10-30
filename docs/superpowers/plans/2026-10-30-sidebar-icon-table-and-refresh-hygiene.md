# 侧栏流畅度（图标表 + 刷新去噪）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让侧栏行的 `body` 不再做图标生成，并让无变化的后台刷新不再重绘/重载侧栏，消除项目多时的滚动、拖动卡顿。

**Architecture:** 打分器改为整数索引的单遍实现（结果逐位一致）；`WorkspaceStore` 用批量构建的工作区图标表 + 带 key 校验的 worktree 图标表取代逐行现算；`refreshWorkspace` 只写变化的值并有条件地递增世代；运行会话改用显式修订号驱动活动圆点；"current" 徽标改为值参数并移出指纹。

**Tech Stack:** Swift 5（SWIFT_VERSION 5）、SwiftUI + AppKit（NSOutlineView + NSHostingView 行）、Observation（`@Observable`）、XCTest、XcodeGen。

设计文档：`docs/superpowers/specs/2026-10-30-sidebar-icon-table-and-refresh-hygiene-design.md`

## Global Constraints

- 工作区图标结果与现有算法逐位一致（同一 `workspaces` 顺序下）；只有 worktree 图标因"顺序修正"一次性变化。
- `WorkspaceStore.saveWorkspaceState()` 开头的缓存清理保持同步，是唯一失效点；只有快照+编码+写盘走防抖。
- 侧栏 `NSHostingView` 子树（`SidebarNodeRow` / `WorkspaceRowContent` / `WorktreeRowContent` / `SidebarItemIconView` / `SidebarIconActivityBadge` / `SidebarInfoBadge`）禁止任何环境注入，新依赖一律值参数。
- 代码注释用英文；不新增用户可见字符串（若新增必须补 `zh-Hans` 到 `Treemux/Localizable.xcstrings`）；不新增硬编码颜色。
- 新增 `.swift` 文件后执行 `xcodegen generate`；执行前先把 `project.yml` 的 `MARKETING_VERSION` 设为 `"0.0.29"`、`CURRENT_PROJECT_VERSION` 设为 `"29"`（与 pbxproj 一致），否则版本会回退。
- 编译/测试命令在用户的终端面板里执行（沙箱内 xcodebuild 无法解析包依赖）：
  - 编译：`xcodebuild build-for-testing -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS' -skipPackagePluginValidation -quiet`
  - 单测：`xcodebuild test-without-building -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS' -only-testing:TreemuxTests/<Class> -quiet`
  - 全量：`xcodebuild test -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS' -skipPackagePluginValidation -quiet`
- 所有提交在分支 `perf/sidebar-icon-table`（worktree `.worktrees/perf+sidebar-icon-table/`）；提交前 `git branch --show-current` 确认。

---

## File Structure

| 文件 | 职责 | 变更 |
|---|---|---|
| `Treemux/Domain/SidebarIconScorer.swift` | 整数索引的快速打分器（纯函数、`nonisolated`） | 新建 |
| `Treemux/Domain/SidebarIconCatalog.swift` | `randomRepository(preferredSeed:avoiding:)` 改调打分器；旧实现改名为参照实现；`generatedWorktreeIcons` 顺序修正 | 修改 |
| `Treemux/App/WorkspaceStore.swift` | 工作区图标表、worktree 图标表、去掉追踪读、`refreshWorkspace` 去噪 | 修改 |
| `Treemux/Domain/WorkspaceModels.swift` | `WorktreeModel`/`RepositoryStatusSnapshot` 加 `Equatable`；`sessionActivityRevision` | 修改 |
| `Treemux/UI/Sidebar/SidebarCoordinator.swift` | 指纹去掉 `activeWorktreePath`；活动指示变化时刷新可见行；传 `isCurrentWorktree` | 修改 |
| `Treemux/UI/Sidebar/SidebarNodeRow.swift` | 新值参数 `isCurrentWorktree` | 修改 |
| `Treemux/UI/Sidebar/WorkspaceOutlineSidebar.swift` | 显式读取 `sessionActivityRevision` | 修改 |
| `Treemux/UI/Detached/RemoteGroupWindowView.swift`、`SingleWorkspaceWindowView.swift` | 适配 `SidebarNodeRow` 新参数 | 修改 |
| `TreemuxTests/SidebarIconScorerTests.swift` | 等价性 + worktree 顺序稳定性 | 新建 |
| `TreemuxTests/WorkspaceStoreIconTableTests.swift` | 图标表 == 旧公式、worktree 表缓存与失效 | 新建 |
| `TreemuxTests/WorkspaceRefreshHygieneTests.swift` | merge 去噪、活动修订号、指纹 | 新建 |

---

### Task 1: 快速打分器（逐位等价）

**Files:**
- Create: `Treemux/Domain/SidebarIconScorer.swift`
- Modify: `Treemux/Domain/SidebarIconCatalog.swift:118-141`
- Test: `TreemuxTests/SidebarIconScorerTests.swift`

**Interfaces:**
- Produces: `enum SidebarIconScorer { static func bestRepositoryIcon(preferredSeed: String, avoiding existingIcons: [SidebarItemIcon]) -> SidebarItemIcon }`
- Produces: `extension SidebarItemIcon { static func referenceRandomRepository(preferredSeed: String, avoiding existingIcons: [SidebarItemIcon]) -> SidebarItemIcon }`（旧实现原样搬迁，仅测试用）
- `randomRepository(preferredSeed:avoiding:)` 签名不变，内部改为 `SidebarIconScorer.bestRepositoryIcon(...)`。

- [ ] **Step 1: 写失败测试** `TreemuxTests/SidebarIconScorerTests.swift`

```swift
//
//  SidebarIconScorerTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class SidebarIconScorerTests: XCTestCase {

    /// Deterministic generator so failures are reproducible.
    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
    }

    private let realisticSeeds = [
        "treemux", "TL-DRss", "Glimpse", "Paper", "上证", "Beijing-YouFu", "phsyn-ali",
        "tools", "code", "袍江模型校准", "TaskRunner", "HALO-Drag", "CPSTwin.jl", "cfd",
        "root", "halo-sim", "cps-sim.jl", "FlowForge", "dcverse-omni", "CFD_Proj",
        "paojiang_data", "Sim-Engine", "TempPredNet", "mtk-homotopy", "CoreEngines",
        "SystemArchitecture", "ts-data-process", "Multi-Agent-RL_Research",
        "youfu_data", "modelica-OMEdit"
    ]

    private let edgeSeeds = [
        "", "   ", "\n", "API-Server", "web-app", "docs", "k8s-infra", "data-pipeline",
        "auth-gateway", "数据", "  Mixed Case  ", "Repo|feature/x|/path/to/wt"
    ]

    private func randomIcon(_ rng: inout SplitMix64) -> SidebarItemIcon {
        // Include symbols outside the repository catalog (user overrides).
        let pool = SidebarIconCatalog.repositorySymbolNames
            + ["star.fill", "terminal.fill", "circle.fill", "square.fill"]
        return SidebarItemIcon(
            symbolName: pool.randomElement(using: &rng)!,
            palette: SidebarIconPalette.allCases.randomElement(using: &rng)!,
            fillStyle: SidebarIconFillStyle.allCases.randomElement(using: &rng)!
        )
    }

    private func assertEquivalent(
        _ seed: String,
        _ avoiding: [SidebarItemIcon],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let reference = SidebarItemIcon.referenceRandomRepository(preferredSeed: seed, avoiding: avoiding)
        let fast = SidebarIconScorer.bestRepositoryIcon(preferredSeed: seed, avoiding: avoiding)
        XCTAssertEqual(fast, reference, "seed=\(seed.debugDescription) avoiding=\(avoiding.count)",
                       file: file, line: line)
    }

    func testMatchesReferenceForRealisticSeedsAndSiblingAvoidLists() {
        let bases = realisticSeeds.map {
            SidebarItemIcon.referenceRandomRepository(preferredSeed: $0, avoiding: [])
        }
        for (index, seed) in realisticSeeds.enumerated() {
            assertEquivalent(seed, [])
            var siblings = bases
            siblings.remove(at: index)
            assertEquivalent(seed, siblings)
        }
    }

    func testMatchesReferenceForEdgeSeeds() {
        var rng = SplitMix64(state: 7)
        for seed in edgeSeeds {
            assertEquivalent(seed, [])
            assertEquivalent(seed, (0..<5).map { _ in randomIcon(&rng) })
        }
    }

    func testMatchesReferenceForRandomSeedsAndAvoidLists() {
        var rng = SplitMix64(state: 42)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz-_ ./|0123456789")
        for _ in 0..<1500 {
            let length = Int.random(in: 0...16, using: &rng)
            let seed = String((0..<length).map { _ in alphabet.randomElement(using: &rng)! })
            let avoiding = (0..<Int.random(in: 0...40, using: &rng)).map { _ in randomIcon(&rng) }
            assertEquivalent(seed, avoiding)
        }
    }

    func testPublicEntryPointUsesFastScorer() {
        let avoiding = [SidebarItemIcon(symbolName: "globe", palette: .sky, fillStyle: .gradient)]
        XCTAssertEqual(
            SidebarItemIcon.randomRepository(preferredSeed: "web-app", avoiding: avoiding),
            SidebarItemIcon.referenceRandomRepository(preferredSeed: "web-app", avoiding: avoiding)
        )
    }
}
```

- [ ] **Step 2: 确认测试编译失败**

Run（终端面板）: 编译命令（见 Global Constraints）。
Expected: FAIL，`cannot find 'SidebarIconScorer' in scope` / `type 'SidebarItemIcon' has no member 'referenceRandomRepository'`。

- [ ] **Step 3: 新建 `Treemux/Domain/SidebarIconScorer.swift`**

```swift
//
//  SidebarIconScorer.swift
//  Treemux
//

import Foundation

/// Allocation-light scorer behind `SidebarItemIcon.randomRepository(preferredSeed:avoiding:)`.
///
/// Produces exactly the same icon as `referenceRandomRepository(preferredSeed:avoiding:)`:
/// same scoring rules (`SidebarIconCatalog.repositoryScore`) and the same tie-break
/// (lowest `seededCandidateRank` among the best-scoring candidates). Strings are
/// mapped to integer indices once, so each call is a single pass over the
/// candidate grid with array lookups instead of per-candidate string work.
nonisolated enum SidebarIconScorer {
    private static let symbolNames = SidebarIconCatalog.repositorySymbolNames
    private static let palettes = SidebarIconPalette.allCases
    private static let fills = SidebarIconFillStyle.allCases
    private static let symbolCount = symbolNames.count
    private static let paletteCount = palettes.count
    private static let fillCount = fills.count

    private static let symbolIndex: [String: Int] = Dictionary(
        uniqueKeysWithValues: symbolNames.enumerated().map { ($1, $0) }
    )
    private static let paletteIndex: [SidebarIconPalette: Int] = Dictionary(
        uniqueKeysWithValues: palettes.enumerated().map { ($1, $0) }
    )
    private static let symbolHashes = symbolNames.map { SidebarIconCatalog.stableHash($0) }
    private static let paletteHashes = palettes.map { SidebarIconCatalog.stableHash($0.rawValue) }

    /// `stableHash("symbol|palette|fill")` per candidate, laid out as
    /// `(symbol * paletteCount + palette) * fillCount + fill` — the same order
    /// as `SidebarIconCatalog.repositoryCandidates`.
    private static let candidateHashes: [UInt64] = {
        var hashes: [UInt64] = []
        hashes.reserveCapacity(symbolCount * paletteCount * fillCount)
        for symbol in symbolNames {
            for palette in palettes {
                for fill in fills {
                    hashes.append(SidebarIconCatalog.stableHash("\(symbol)|\(palette.rawValue)|\(fill.rawValue)"))
                }
            }
        }
        return hashes
    }()

    private struct SemanticCategory {
        let keywords: [String]
        let symbols: [String]
        let palettes: [SidebarIconPalette]
        let fill: SidebarIconFillStyle
    }

    /// Mirrors `SidebarIconCatalog.semanticProfile(for:)`; order matters for merging.
    private static let semanticCategories: [SemanticCategory] = [
        SemanticCategory(
            keywords: ["api", "backend", "server", "service", "worker", "daemon", "rpc", "gateway"],
            symbols: ["server.rack", "cpu.fill", "network", "antenna.radiowaves.left.and.right"],
            palettes: [.navy, .steel, .cyan, .indigo],
            fill: .gradient
        ),
        SemanticCategory(
            keywords: ["web", "site", "ui", "frontend", "client", "app", "landing", "portal"],
            symbols: ["globe", "sparkles", "wand.and.stars", "paintpalette.fill"],
            palettes: [.aqua, .sky, .orchid, .violet],
            fill: .gradient
        ),
        SemanticCategory(
            keywords: ["docs", "doc", "blog", "wiki", "guide", "manual", "notes"],
            symbols: ["doc.text.fill", "doc.richtext.fill", "books.vertical.fill", "archivebox.fill"],
            palettes: [.sand, .amber, .bronze, .gold],
            fill: .solid
        ),
        SemanticCategory(
            keywords: ["infra", "ops", "deploy", "release", "terraform", "k8s", "kubernetes", "devops", "cluster", "platform"],
            symbols: ["wrench.and.screwdriver.fill", "shippingbox.fill", "bolt.shield.fill", "shield.fill"],
            palettes: [.charcoal, .steel, .graphite, .copper],
            fill: .solid
        ),
        SemanticCategory(
            keywords: ["data", "db", "database", "cache", "queue", "search", "index", "storage"],
            symbols: ["externaldrive.fill", "internaldrive.fill", "memorychip.fill", "chart.bar.fill"],
            palettes: [.aqua, .teal, .blue, .navy],
            fill: .gradient
        ),
        SemanticCategory(
            keywords: ["auth", "secure", "security", "secret", "crypto", "vault", "token", "key"],
            symbols: ["shield.fill", "key.fill", "lock.doc.fill", "bolt.shield.fill"],
            palettes: [.ruby, .crimson, .navy, .charcoal],
            fill: .solid
        )
    ]

    private static let fallbackIcon = SidebarItemIcon(symbolName: "arrow.triangle.branch", palette: .blue)

    static func bestRepositoryIcon(
        preferredSeed: String,
        avoiding existingIcons: [SidebarItemIcon]
    ) -> SidebarItemIcon {
        // Usage: frequencies over every existing icon, "recent" = last three.
        var symbolFrequency = [Int](repeating: 0, count: symbolCount)
        var paletteFrequency = [Int](repeating: 0, count: paletteCount)
        var pairFrequency = [Int](repeating: 0, count: symbolCount * paletteCount)
        var recentSymbol = [Bool](repeating: false, count: symbolCount)
        var recentPalette = [Bool](repeating: false, count: paletteCount)
        var recentPair = [Bool](repeating: false, count: symbolCount * paletteCount)
        for icon in existingIcons {
            guard let palette = paletteIndex[icon.palette] else { continue }
            paletteFrequency[palette] += 1
            // Symbols outside the catalog can never match a candidate, so they
            // only contribute to palette frequency (same as the reference).
            if let symbol = symbolIndex[icon.symbolName] {
                symbolFrequency[symbol] += 1
                pairFrequency[symbol * paletteCount + palette] += 1
            }
        }
        for icon in existingIcons.suffix(3) {
            guard let palette = paletteIndex[icon.palette] else { continue }
            recentPalette[palette] = true
            if let symbol = symbolIndex[icon.symbolName] {
                recentSymbol[symbol] = true
                recentPair[symbol * paletteCount + palette] = true
            }
        }

        // Preferences: same derivation as `RepositoryStylePreferences`.
        let normalizedSeed = preferredSeed
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let seed = SidebarIconCatalog.stableHash(normalizedSeed.nilIfEmpty ?? "repository")
        let (primarySymbol, secondarySymbol) = twoLowest(
            symbolHashes, seed: seed, salt: 0x3c79ac492ba7b653
        )
        let (primaryPalette, secondaryPalette) = twoLowest(
            paletteHashes, seed: seed, salt: 0x1c69b3f74ac4ae35
        )
        let preferredFill = SidebarIconCatalog.mix64(seed ^ 0x51ed270b29a1c53d).isMultiple(of: 3)
            ? fills.firstIndex(of: .solid)!
            : fills.firstIndex(of: .gradient)!

        // Semantic profile: keyword categories merged in table order.
        var semanticSymbolBonus = [Int](repeating: 0, count: symbolCount)
        var semanticPaletteBonus = [Int](repeating: 0, count: paletteCount)
        var semanticFill: Int?
        if !normalizedSeed.isEmpty {
            var matchedSymbols: [String] = []
            var matchedPalettes: [SidebarIconPalette] = []
            var matchedFill: SidebarIconFillStyle?
            for category in semanticCategories
            where category.keywords.contains(where: { normalizedSeed.contains($0) }) {
                for symbol in category.symbols where !matchedSymbols.contains(symbol) {
                    matchedSymbols.append(symbol)
                }
                for palette in category.palettes where !matchedPalettes.contains(palette) {
                    matchedPalettes.append(palette)
                }
                matchedFill = matchedFill ?? category.fill
            }
            let symbolBonuses = [42, 28, 16]
            let paletteBonuses = [14, 9, 5]
            for (rank, name) in matchedSymbols.enumerated() {
                if let symbol = symbolIndex[name] {
                    semanticSymbolBonus[symbol] = rank < symbolBonuses.count ? symbolBonuses[rank] : 8
                }
            }
            for (rank, palette) in matchedPalettes.enumerated() {
                if let index = paletteIndex[palette] {
                    semanticPaletteBonus[index] = rank < paletteBonuses.count ? paletteBonuses[rank] : 3
                }
            }
            semanticFill = matchedFill.flatMap { fills.firstIndex(of: $0) }
        }

        // Per-axis terms of `repositoryScore`.
        var symbolTerm = [Int](repeating: 0, count: symbolCount)
        for symbol in 0..<symbolCount {
            var term = -symbolFrequency[symbol] * 4 + semanticSymbolBonus[symbol]
            if recentSymbol[symbol] { term -= 10 }
            if symbol == primarySymbol {
                term += 18
            } else if symbol == secondarySymbol {
                term += 9
            }
            symbolTerm[symbol] = term
        }
        var paletteTerm = [Int](repeating: 0, count: paletteCount)
        for palette in 0..<paletteCount {
            var term = -paletteFrequency[palette] * 3 + semanticPaletteBonus[palette]
            if recentPalette[palette] { term -= 8 }
            if palette == primaryPalette {
                term += 14
            } else if palette == secondaryPalette {
                term += 7
            }
            paletteTerm[palette] = term
        }
        var fillTerm = [Int](repeating: 0, count: fillCount)
        for fill in 0..<fillCount {
            fillTerm[fill] = (fill == semanticFill ? 3 : 0) + (fill == preferredFill ? 4 : 0)
        }

        // Single pass: highest score wins, ties go to the lowest seeded rank.
        var bestIndex = -1
        var bestScore = Int.min
        var bestRank = UInt64.max
        for symbol in 0..<symbolCount {
            for palette in 0..<paletteCount {
                let pair = symbol * paletteCount + palette
                var base = symbolTerm[symbol] + paletteTerm[palette] - pairFrequency[pair] * 12
                if recentPair[pair] { base -= 16 }
                for fill in 0..<fillCount {
                    let score = base + fillTerm[fill]
                    if score < bestScore { continue }
                    let candidate = pair * fillCount + fill
                    let rank = SidebarIconCatalog.mix64(seed ^ candidateHashes[candidate])
                    if score > bestScore || rank < bestRank {
                        bestScore = score
                        bestRank = rank
                        bestIndex = candidate
                    }
                }
            }
        }
        guard bestIndex >= 0 else { return fallbackIcon }
        let pair = bestIndex / fillCount
        return SidebarItemIcon(
            symbolName: symbolNames[pair / paletteCount],
            palette: palettes[pair % paletteCount],
            fillStyle: fills[bestIndex % fillCount]
        )
    }

    /// Indices of the two smallest `mix64(seed ^ hash ^ salt)` keys — the first
    /// two entries of the reference's seeded sort.
    private static func twoLowest(_ hashes: [UInt64], seed: UInt64, salt: UInt64) -> (Int, Int) {
        var best = -1
        var second = -1
        var bestKey = UInt64.max
        var secondKey = UInt64.max
        for index in hashes.indices {
            let key = SidebarIconCatalog.mix64(seed ^ hashes[index] ^ salt)
            if best < 0 || key < bestKey {
                second = best
                secondKey = bestKey
                best = index
                bestKey = key
            } else if second < 0 || key < secondKey {
                second = index
                secondKey = key
            }
        }
        return (best, second < 0 ? best : second)
    }
}
```

- [ ] **Step 4: 修改 `SidebarIconCatalog.swift`**：把现有 `randomRepository(preferredSeed:avoiding:)`（第 118-141 行）整体改名为 `referenceRandomRepository`（内容不变），并新增同名入口：

```swift
    /// Picks the best repository icon for `preferredSeed`, steering away from
    /// `existingIcons`. Backed by `SidebarIconScorer`; identical output to
    /// `referenceRandomRepository(preferredSeed:avoiding:)`.
    static func randomRepository(
        preferredSeed: String,
        avoiding existingIcons: [SidebarItemIcon]
    ) -> SidebarItemIcon {
        SidebarIconScorer.bestRepositoryIcon(preferredSeed: preferredSeed, avoiding: existingIcons)
    }

    /// Original string-based implementation, kept as the oracle for
    /// `SidebarIconScorerTests`. Do not call from production code.
    static func referenceRandomRepository(
        preferredSeed: String,
        avoiding existingIcons: [SidebarItemIcon]
    ) -> SidebarItemIcon {
        // ... existing body of the old randomRepository(preferredSeed:avoiding:), unchanged ...
    }
```

（`...` 处就是原第 122-140 行的函数体，原样保留。）

- [ ] **Step 5: 同步 `project.yml` 版本并重新生成工程**

把 `project.yml` 第 38-39 行改为：

```yaml
    MARKETING_VERSION: "0.0.29"
    CURRENT_PROJECT_VERSION: "29"
```

Run: `xcodegen generate`
Expected: `Created project at .../Treemux.xcodeproj`；`git diff Treemux.xcodeproj/project.pbxproj | grep -E 'MARKETING_VERSION|CURRENT_PROJECT_VERSION'` 无输出（版本不变）。

- [ ] **Step 6: 编译并运行测试**

Run（终端面板）: 编译命令；然后 `-only-testing:TreemuxTests/SidebarIconScorerTests` 与 `-only-testing:TreemuxTests/WorkspaceStoreIconCacheTests`。
Expected: 全部 PASS。

- [ ] **Step 7: 提交**

```bash
git add Treemux/Domain/SidebarIconScorer.swift Treemux/Domain/SidebarIconCatalog.swift TreemuxTests/SidebarIconScorerTests.swift project.yml Treemux.xcodeproj/project.pbxproj
git commit -m "perf(sidebar): integer-indexed icon scorer with identical output"
```

---

### Task 2: worktree 图标顺序修正

**Files:**
- Modify: `Treemux/Domain/SidebarIconCatalog.swift`（`generatedWorktreeIcons`）
- Test: `TreemuxTests/SidebarIconScorerTests.swift`

**Interfaces:**
- `generatedWorktreeIcons(seedSourcesByID:overrides:) -> [String: SidebarItemIcon]` 签名不变；结果只依赖排序后的 id 顺序。

- [ ] **Step 1: 追加失败测试**（加到 `SidebarIconScorerTests`）

```swift
    /// The avoid list must follow the sorted-id assignment order, not
    /// Dictionary iteration order (which changes every launch).
    func testGeneratedWorktreeIconsFollowSortedAssignmentOrder() {
        var seedsByID: [String: String] = [:]
        for index in 0..<7 {
            let path = "/srv/HALO-Drag/.worktrees/feature-\(index)"
            seedsByID[path] = "HALO-Drag|feature/\(index)|\(path)"
        }
        let icons = SidebarItemIcon.generatedWorktreeIcons(seedSourcesByID: seedsByID)

        var expected: [String: SidebarItemIcon] = [:]
        var assigned: [SidebarItemIcon] = []
        for id in seedsByID.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            let icon = SidebarItemIcon.referenceRandomRepository(
                preferredSeed: seedsByID[id]!, avoiding: assigned
            )
            expected[id] = icon
            assigned.append(icon)
        }
        XCTAssertEqual(icons, expected)
    }

    func testGeneratedWorktreeIconsHonorOverridesInAssignmentOrder() {
        let override = SidebarItemIcon(symbolName: "star.fill", palette: .gold, fillStyle: .solid)
        let seedsByID = ["/a": "r|a|/a", "/b": "r|b|/b", "/c": "r|c|/c"]
        let icons = SidebarItemIcon.generatedWorktreeIcons(
            seedSourcesByID: seedsByID, overrides: ["/b": override]
        )
        XCTAssertEqual(icons["/b"], override)
        let first = SidebarItemIcon.referenceRandomRepository(preferredSeed: "r|a|/a", avoiding: [])
        XCTAssertEqual(icons["/a"], first)
        XCTAssertEqual(
            icons["/c"],
            SidebarItemIcon.referenceRandomRepository(preferredSeed: "r|c|/c", avoiding: [first, override])
        )
    }
```

- [ ] **Step 2: 确认失败**

Run（终端面板）: 编译 + `-only-testing:TreemuxTests/SidebarIconScorerTests`。
Expected: `testGeneratedWorktreeIconsFollowSortedAssignmentOrder` 和/或 `...HonorOverrides...` FAIL（字典顺序与分配顺序不一致时）。若恰好通过，把 worktree 数改成 9 再跑一次以确认测试能区分。

- [ ] **Step 3: 修改 `generatedWorktreeIcons`**

```swift
    static func generatedWorktreeIcons(
        seedSourcesByID: [String: String],
        overrides: [String: SidebarItemIcon] = [:]
    ) -> [String: SidebarItemIcon] {
        let orderedIDs = seedSourcesByID.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }

        var iconsByID: [String: SidebarItemIcon] = [:]
        // Avoid list in assignment order. Using `Array(iconsByID.values)` made
        // the "recent three" penalty depend on Dictionary iteration order,
        // which is randomized per process, so icons changed across launches.
        var assignedIcons: [SidebarItemIcon] = []
        for id in orderedIDs {
            let icon: SidebarItemIcon
            if let override = overrides[id] {
                icon = override
            } else {
                icon = randomRepository(
                    preferredSeed: seedSourcesByID[id] ?? id,
                    avoiding: assignedIcons
                )
            }
            iconsByID[id] = icon
            assignedIcons.append(icon)
        }

        return iconsByID
    }
```

- [ ] **Step 4: 测试通过**

Run（终端面板）: 编译 + `-only-testing:TreemuxTests/SidebarIconScorerTests`。
Expected: PASS。

- [ ] **Step 5: 提交**

```bash
git add Treemux/Domain/SidebarIconCatalog.swift TreemuxTests/SidebarIconScorerTests.swift
git commit -m "fix(sidebar): stable worktree icon order across launches"
```

---

### Task 3: 工作区图标表 + worktree 图标表 + 去掉追踪读

**Files:**
- Modify: `Treemux/App/WorkspaceStore.swift`（`sidebarIconCache` 声明附近、`saveWorkspaceState()`、`sidebarIcon(for:)`、`generatedRepositoryIcon(for:)`、`sidebarIcon(for:in:)`）
- Test: `TreemuxTests/WorkspaceStoreIconTableTests.swift`

**Interfaces:**
- Consumes: Task 1 `randomRepository(preferredSeed:avoiding:)`（快）、Task 2 `generatedWorktreeIcons`。
- Produces: `sidebarIcon(for:)`、`sidebarIcon(for:in:)` 签名不变，查表实现；`sidebarIconCache` 被 `workspaceIconTable` 取代。

- [ ] **Step 1: 写失败测试** `TreemuxTests/WorkspaceStoreIconTableTests.swift`

```swift
//
//  WorkspaceStoreIconTableTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

@MainActor
final class WorkspaceStoreIconTableTests: XCTestCase {

    private func clearState() throws {
        let dir = treemuxStateDirectoryURL()
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    override func setUp() async throws { try clearState() }
    override func tearDown() async throws { try clearState() }

    private func writeState(_ records: [WorkspaceRecord]) throws {
        let dir = treemuxStateDirectoryURL()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let state = PersistedWorkspaceState(version: 1, selectedWorkspaceID: nil, workspaces: records)
        try JSONEncoder().encode(state).write(to: dir.appendingPathComponent("workspace-state.json"))
    }

    private func repo(_ name: String, path: String? = nil, ssh: SSHTarget? = nil,
                      icon: SidebarItemIcon? = nil) -> WorkspaceRecord {
        WorkspaceRecord(
            id: UUID(), kind: .repository, name: name,
            repositoryPath: path, isPinned: false, isArchived: false,
            sshTarget: ssh, worktreeStates: [], worktreeOrder: nil,
            workspaceIcon: icon, worktreeIconOverrides: nil
        )
    }

    private func ssh(_ host: String, _ remotePath: String) -> SSHTarget {
        SSHTarget(host: host, port: 22, user: "root", identityFile: nil,
                  displayName: host, remotePath: remotePath)
    }

    /// The pre-table formula, computed independently with the reference scorer.
    private func expectedIcon(for workspace: WorkspaceModel, in store: WorkspaceStore) -> SidebarItemIcon {
        if let override = workspace.workspaceIcon { return override }
        func seed(_ ws: WorkspaceModel) -> String {
            if let remote = ws.sshTarget?.remotePath, !remote.isEmpty {
                return (remote as NSString).lastPathComponent
            }
            return ws.repositoryRoot?.lastPathComponent ?? ws.name
        }
        let existing = store.workspaces
            .filter { $0.id != workspace.id && !$0.isArchived && $0.kind == .repository }
            .map { $0.workspaceIcon ?? SidebarItemIcon.referenceRandomRepository(preferredSeed: seed($0), avoiding: []) }
        return SidebarItemIcon.referenceRandomRepository(preferredSeed: seed(workspace), avoiding: existing)
    }

    func testWorkspaceIconTableMatchesPerRowFormula() throws {
        let override = SidebarItemIcon(symbolName: "star.fill", palette: .gold, fillStyle: .solid)
        try writeState([
            repo("alpha", path: "/tmp/p/widgets"),
            repo("beta", path: "/tmp/q/widgets"),
            repo("gamma", path: "/tmp/api-server"),
            repo("delta", path: "/tmp/docs-site", icon: override),
            repo("remote-a", ssh: ssh("lab", "/home/x/HALO-Drag")),
            repo("remote-b", ssh: ssh("lab", "/home/x/CPSTwin.jl"))
        ])
        let store = WorkspaceStore()
        for ws in store.workspaces where ws.kind == .repository {
            XCTAssertEqual(store.sidebarIcon(for: ws), expectedIcon(for: ws, in: store), ws.name)
        }
    }

    func testWorkspaceIconTableRebuildsAfterSave() throws {
        try writeState([repo("alpha", path: "/tmp/p/widgets")])
        let store = WorkspaceStore()
        let ws = try XCTUnwrap(store.workspaces.first { $0.name == "alpha" })
        _ = store.sidebarIcon(for: ws)
        store.addWorkspaceFromPath(URL(fileURLWithPath: "/tmp/q/widgets"))
        XCTAssertEqual(store.sidebarIcon(for: ws), expectedIcon(for: ws, in: store))
    }

    func testWorktreeIconsAreCachedAndInvalidatedByInputs() throws {
        let ws = WorkspaceModel(name: "HALO-Drag", kind: .repository,
                                repositoryRoot: URL(fileURLWithPath: "/srv/HALO-Drag"))
        func wt(_ name: String, branch: String?) -> WorktreeModel {
            let url = URL(fileURLWithPath: "/srv/HALO-Drag/.worktrees/\(name)")
            return WorktreeModel(id: WorktreeModel.stableID(for: url), path: url,
                                 branch: branch, headCommit: nil, isMainWorktree: false)
        }
        ws.worktrees = [wt("a", branch: "main"), wt("b", branch: "feat/b"), wt("c", branch: "fix/c")]
        let store = WorkspaceStore()

        func expectedTable() -> [String: SidebarItemIcon] {
            let repoName = ws.repositoryRoot.map { $0.lastPathComponent } ?? ws.name
            let seeds = Dictionary(uniqueKeysWithValues: ws.worktrees.map { candidate in
                (candidate.path.path,
                 "\(repoName)|\(candidate.branch ?? candidate.path.lastPathComponent)|\(candidate.path.path)")
            })
            return SidebarItemIcon.generatedWorktreeIcons(seedSourcesByID: seeds,
                                                          overrides: ws.worktreeIconOverrides)
        }

        let first = ws.worktrees.map { store.sidebarIcon(for: $0, in: ws) }
        XCTAssertEqual(first, ws.worktrees.map { expectedTable()[$0.path.path]! })
        XCTAssertEqual(ws.worktrees.map { store.sidebarIcon(for: $0, in: ws) }, first, "stable on repeat")

        // Branch change -> seeds change -> table rebuilds.
        ws.worktrees[1] = wt("b", branch: "feat/renamed")
        XCTAssertEqual(ws.worktrees.map { store.sidebarIcon(for: $0, in: ws) },
                       ws.worktrees.map { expectedTable()[$0.path.path]! })

        // Override -> returned directly, siblings recomputed against it.
        let override = SidebarItemIcon(symbolName: "star.fill", palette: .gold, fillStyle: .solid)
        ws.worktreeIconOverrides[ws.worktrees[0].path.path] = override
        XCTAssertEqual(store.sidebarIcon(for: ws.worktrees[0], in: ws), override)
        XCTAssertEqual(ws.worktrees.map { store.sidebarIcon(for: $0, in: ws) },
                       ws.worktrees.map { expectedTable()[$0.path.path]! })

        // Worktree removed -> table rebuilds without it.
        ws.worktrees.removeLast()
        XCTAssertEqual(ws.worktrees.map { store.sidebarIcon(for: $0, in: ws) },
                       ws.worktrees.map { expectedTable()[$0.path.path]! })
    }
}
```

> 注：`WorkspaceStore()` 在测试里会读写调试状态目录（`~/.treemux-debug`），现有 `WorkspaceStoreIconCacheTests` 也是这样隔离的。

- [ ] **Step 2: 确认测试结果**

Run（终端面板）: 编译 + `-only-testing:TreemuxTests/WorkspaceStoreIconTableTests`。
Expected: 三个测试在旧实现下也应 PASS（它们描述的是要保持的行为）；这是"行为锁定"测试，确保接下来的重构不改结果。

- [ ] **Step 3: 实现图标表**（`WorkspaceStore.swift`）

把 `sidebarIconCache` 声明替换为：

```swift
    /// Generated repository icons for every sidebar workspace, built in one
    /// batch on first read. Invalidated synchronously by `saveWorkspaceState()`
    /// (every add/remove/rename/reorder/icon change converges there).
    @ObservationIgnored private var workspaceIconTable: [UUID: SidebarItemIcon]?

    /// Inputs that determine a workspace's generated worktree icons.
    private struct WorktreeIconKey: Equatable {
        let repositoryName: String
        let worktrees: [(path: String, displayName: String)]
        let overrides: [String: SidebarItemIcon]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.repositoryName == rhs.repositoryName
                && lhs.overrides == rhs.overrides
                && lhs.worktrees.elementsEqual(rhs.worktrees) { $0.path == $1.path && $0.displayName == $1.displayName }
        }
    }

    /// Per-workspace generated worktree icons, revalidated against their inputs
    /// on every read so no extra invalidation point is needed.
    @ObservationIgnored private var worktreeIconTables: [UUID: (key: WorktreeIconKey, icons: [String: SidebarItemIcon])] = [:]
```

`saveWorkspaceState()` 里把 `sidebarIconCache.removeAll()` 改为：

```swift
        workspaceIconTable = nil
        worktreeIconTables.removeAll()
```

`sidebarIcon(for:)` / `generatedRepositoryIcon(for:)` 替换为：

```swift
    /// Returns the resolved sidebar icon for a workspace, considering user overrides and app defaults.
    /// Pure table lookup on the hot path: sidebar rows call this from `body`.
    func sidebarIcon(for workspace: WorkspaceModel) -> SidebarItemIcon {
        if let override = workspace.workspaceIcon {
            return override
        }
        switch workspace.kind {
        case .localTerminal:
            return settings.defaultLocalTerminalIcon
        case .repository:
            if workspaceIconTable == nil {
                workspaceIconTable = buildWorkspaceIconTable()
            }
            if let icon = workspaceIconTable?[workspace.id] {
                return icon
            }
            // Not in the table (e.g. appended without a save yet): compute once.
            let icon = generatedWorkspaceIcon(for: workspace, avoiding: siblingBaseIcons(excluding: workspace.id))
            workspaceIconTable?[workspace.id] = icon
            return icon
        }
    }

    /// Builds every repository icon at once: each sibling's base icon is
    /// computed a single time instead of once per row.
    private func buildWorkspaceIconTable() -> [UUID: SidebarItemIcon] {
        let repositories = workspaces.filter { !$0.isArchived && $0.kind == .repository }
        let baseIcons = repositories.map { $0.workspaceIcon ?? baseRepositoryIcon(for: $0) }
        var table: [UUID: SidebarItemIcon] = [:]
        for (index, workspace) in repositories.enumerated() where workspace.workspaceIcon == nil {
            var avoiding = baseIcons
            avoiding.remove(at: index)
            table[workspace.id] = generatedWorkspaceIcon(for: workspace, avoiding: avoiding)
        }
        return table
    }

    private func siblingBaseIcons(excluding id: UUID) -> [SidebarItemIcon] {
        workspaces
            .filter { $0.id != id && !$0.isArchived && $0.kind == .repository }
            .map { $0.workspaceIcon ?? baseRepositoryIcon(for: $0) }
    }

    private func generatedWorkspaceIcon(for workspace: WorkspaceModel, avoiding: [SidebarItemIcon]) -> SidebarItemIcon {
        SidebarItemIcon.randomRepository(preferredSeed: repositoryIconSeed(for: workspace), avoiding: avoiding)
    }

    /// Deterministic icon for a repository ignoring its siblings.
    private func baseRepositoryIcon(for workspace: WorkspaceModel) -> SidebarItemIcon {
        SidebarItemIcon.randomRepository(preferredSeed: repositoryIconSeed(for: workspace), avoiding: [])
    }

    /// For remote workspaces the remote folder name is the seed, so different
    /// folders on the same host get distinct icons.
    private func repositoryIconSeed(for workspace: WorkspaceModel) -> String {
        if let remotePath = workspace.sshTarget?.remotePath, !remotePath.isEmpty {
            return (remotePath as NSString).lastPathComponent
        }
        return workspace.repositoryRoot?.lastPathComponent ?? workspace.name
    }
```

`sidebarIcon(for:in:)` 替换为：

```swift
    /// Returns the resolved sidebar icon for a worktree, considering user overrides, app defaults,
    /// and deterministic generation when using the default worktree icon.
    func sidebarIcon(for worktree: WorktreeModel, in workspace: WorkspaceModel) -> SidebarItemIcon {
        if let override = workspace.worktreeIconOverrides[worktree.path.path] {
            return override
        }
        let icons = worktreeIcons(in: workspace)
        return icons[worktree.path.path] ?? .randomRepository(
            preferredSeed: worktreeIconSeed(for: worktree, in: workspace),
            avoiding: []
        )
    }

    /// Generated icons for all worktrees of `workspace`, rebuilt only when the
    /// inputs (repository name, worktree paths/branches, overrides) change.
    private func worktreeIcons(in workspace: WorkspaceModel) -> [String: SidebarItemIcon] {
        let key = WorktreeIconKey(
            repositoryName: workspace.repositoryRoot.map { $0.lastPathComponent } ?? workspace.name,
            worktrees: workspace.worktrees.map {
                (path: $0.path.path, displayName: $0.branch ?? $0.path.lastPathComponent)
            },
            overrides: workspace.worktreeIconOverrides
        )
        if let cached = worktreeIconTables[workspace.id], cached.key == key {
            return cached.icons
        }
        let icons = SidebarItemIcon.generatedWorktreeIcons(
            seedSourcesByID: Dictionary(
                uniqueKeysWithValues: workspace.worktrees.map { candidate in
                    (candidate.path.path, worktreeIconSeed(for: candidate, in: workspace))
                }
            ),
            overrides: workspace.worktreeIconOverrides
        )
        worktreeIconTables[workspace.id] = (key, icons)
        return icons
    }
```

同时删除两个函数里的 `_ = workspaces` / `_ = workspaceMetadataGeneration` 及其注释（`remoteWorkspaceGroups` 里的保留）。

- [ ] **Step 4: 更新 `WorkspaceStore.workspaces` 文档注释**里的 `sidebarIconCache` 字样为 `workspaceIconTable`。

- [ ] **Step 5: 测试通过**

Run（终端面板）: 编译 + `-only-testing:TreemuxTests/WorkspaceStoreIconTableTests` + `-only-testing:TreemuxTests/WorkspaceStoreIconCacheTests` + `-only-testing:TreemuxTests/SidebarContextMenuTests`。
Expected: 全部 PASS。

- [ ] **Step 6: 提交**

```bash
git add Treemux/App/WorkspaceStore.swift TreemuxTests/WorkspaceStoreIconTableTests.swift
git commit -m "perf(sidebar): batch workspace icon table and cached worktree icons"
```

---

### Task 4: `refreshWorkspace` 只写变化的值

**Files:**
- Modify: `Treemux/Domain/WorkspaceModels.swift`（`WorktreeModel`、`RepositoryStatusSnapshot` 加 `Equatable`）
- Modify: `Treemux/App/WorkspaceStore.swift:592-675`（`refreshWorkspace`）
- Test: `TreemuxTests/WorkspaceRefreshHygieneTests.swift`

**Interfaces:**
- Produces: `func applyRepositorySnapshot(_ snapshot: RepositorySnapshot, to workspace: WorkspaceModel) -> Bool`（internal，`@MainActor`，返回"是否有侧栏可见变化"）；`refreshWorkspace` 在 git 成功后调用它。

- [ ] **Step 1: 写失败测试** `TreemuxTests/WorkspaceRefreshHygieneTests.swift`

```swift
//
//  WorkspaceRefreshHygieneTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

@MainActor
final class WorkspaceRefreshHygieneTests: XCTestCase {

    private func clearState() throws {
        let dir = treemuxStateDirectoryURL()
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    override func setUp() async throws { try clearState() }
    override func tearDown() async throws { try clearState() }

    private func worktree(_ path: String, branch: String?, main: Bool = false) -> WorktreeModel {
        let url = URL(fileURLWithPath: path)
        return WorktreeModel(id: WorktreeModel.stableID(for: url), path: url, branch: branch,
                             headCommit: "abc123", isMainWorktree: main)
    }

    private func snapshot(branch: String, worktrees: [WorktreeModel]) -> RepositorySnapshot {
        RepositorySnapshot(
            currentBranch: branch, headCommit: "abc123", worktrees: worktrees,
            status: RepositoryStatusSnapshot(changedFileCount: 0, aheadCount: 0, behindCount: 0, untrackedCount: 0)
        )
    }

    func testRepeatedIdenticalSnapshotReportsNoVisibleChange() {
        let store = WorkspaceStore()
        let ws = WorkspaceModel(name: "repo", kind: .repository,
                                repositoryRoot: URL(fileURLWithPath: "/srv/repo"))
        let snap = snapshot(branch: "main", worktrees: [
            worktree("/srv/repo", branch: "main", main: true),
            worktree("/srv/repo/.worktrees/a", branch: "feat/a")
        ])
        XCTAssertTrue(store.applyRepositorySnapshot(snap, to: ws), "first apply changes branch + worktrees")
        let before = ws.worktrees
        XCTAssertFalse(store.applyRepositorySnapshot(snap, to: ws), "identical snapshot is a no-op")
        XCTAssertEqual(ws.worktrees, before)
    }

    func testBranchChangeReportsVisibleChange() {
        let store = WorkspaceStore()
        let ws = WorkspaceModel(name: "repo", kind: .repository,
                                repositoryRoot: URL(fileURLWithPath: "/srv/repo"))
        let wts = [worktree("/srv/repo", branch: "main", main: true)]
        _ = store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: wts), to: ws)
        XCTAssertTrue(store.applyRepositorySnapshot(snapshot(branch: "develop", worktrees: wts), to: ws))
        XCTAssertEqual(ws.currentBranch, "develop")
    }

    func testWorktreeBranchChangeReportsVisibleChangeAndKeepsIDs() {
        let store = WorkspaceStore()
        let ws = WorkspaceModel(name: "repo", kind: .repository,
                                repositoryRoot: URL(fileURLWithPath: "/srv/repo"))
        let a = worktree("/srv/repo/.worktrees/a", branch: "feat/a")
        _ = store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: [a]), to: ws)
        let renamed = worktree("/srv/repo/.worktrees/a", branch: "feat/renamed")
        XCTAssertTrue(store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: [renamed]), to: ws))
        XCTAssertEqual(ws.worktrees.first?.id, a.id)
        XCTAssertEqual(ws.worktrees.first?.branch, "feat/renamed")
    }

    func testPersistedWorktreeOrderIsAppliedBeforeComparison() {
        let store = WorkspaceStore()
        let ws = WorkspaceModel(name: "repo", kind: .repository,
                                repositoryRoot: URL(fileURLWithPath: "/srv/repo"),
                                worktreeOrder: ["/srv/repo/.worktrees/b", "/srv/repo/.worktrees/a"])
        let a = worktree("/srv/repo/.worktrees/a", branch: "a")
        let b = worktree("/srv/repo/.worktrees/b", branch: "b")
        _ = store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: [a, b]), to: ws)
        XCTAssertEqual(ws.worktrees.map(\.branch), ["b", "a"])
        XCTAssertFalse(store.applyRepositorySnapshot(snapshot(branch: "main", worktrees: [a, b]), to: ws),
                       "git order differs from display order but the sorted result is unchanged")
    }
}
```

- [ ] **Step 2: 确认失败**

Run（终端面板）: 编译。
Expected: FAIL，`value of type 'WorkspaceStore' has no member 'applyRepositorySnapshot'`、`WorktreeModel` 不满足 `Equatable`。

- [ ] **Step 3: 加 `Equatable`**（`WorkspaceModels.swift`）

```swift
struct WorktreeModel: Identifiable, Equatable {
```

```swift
struct RepositoryStatusSnapshot: Equatable {
```

- [ ] **Step 4: 抽出 `applyRepositorySnapshot` 并改写 `refreshWorkspace`**（`WorkspaceStore.swift`）

```swift
    /// Merges a git snapshot into `workspace`, writing only fields that
    /// actually changed (each write invalidates observers). Returns true when
    /// something the sidebar shows (branch or worktree list) changed.
    @discardableResult
    func applyRepositorySnapshot(_ snapshot: RepositorySnapshot, to workspace: WorkspaceModel) -> Bool {
        var sidebarChanged = false

        if workspace.currentBranch != snapshot.currentBranch {
            workspace.currentBranch = snapshot.currentBranch
            sidebarChanged = true
        }

        // Merge worktrees: preserve IDs for paths that still exist.
        var merged: [WorktreeModel] = []
        for newWT in snapshot.worktrees {
            if let existing = workspace.worktrees.first(where: { $0.path == newWT.path }) {
                merged.append(WorktreeModel(
                    id: existing.id,
                    path: newWT.path,
                    branch: newWT.branch,
                    headCommit: newWT.headCommit,
                    isMainWorktree: newWT.isMainWorktree
                ))
            } else {
                merged.append(newWT)
            }
        }
        // Sort by persisted display order before comparing.
        if !workspace.worktreeOrder.isEmpty {
            merged.sort { a, b in
                let indexA = workspace.worktreeOrder.firstIndex(of: a.path.path) ?? Int.max
                let indexB = workspace.worktreeOrder.firstIndex(of: b.path.path) ?? Int.max
                return indexA < indexB
            }
        }
        if workspace.worktrees != merged {
            workspace.worktrees = merged
            sidebarChanged = true
        }

        if workspace.repositoryStatus != snapshot.status {
            workspace.repositoryStatus = snapshot.status
        }
        return sidebarChanged
    }
```

`refreshWorkspace` 的 `do` 块改为（其余逻辑保持原样）：

```swift
            let previousWorktreeIDs = Set(workspace.worktrees.map { $0.id })
            let sidebarChanged = applyRepositorySnapshot(snapshot, to: workspace)
            let merged = workspace.worktrees

            // If selected worktree was removed, fall back to workspace selection
            if let selID = selectedWorkspaceID,
               previousWorktreeIDs.contains(selID),
               !merged.contains(where: { $0.id == selID }) {
                selectedWorkspaceID = workspace.id
            }

            // ... cleanupRemovedWorktrees block unchanged ...

            // ... metadataWatcher.watch block unchanged ...

            // Only invalidate the sidebar when something it shows changed;
            // most refreshes (30 s remote poll, window focus) are no-ops.
            if sidebarChanged {
                workspaceMetadataGeneration += 1
                workspaceStructureDidChange?()
            }
```

注意：原来的 `workspace.worktrees.sort` 在赋值之后执行，现在挪进 `applyRepositorySnapshot` 的比较之前；`merged.first(where: { $0.isMainWorktree })` 等后续逻辑读取的 `merged` 现在是已排序的 `workspace.worktrees`，与原行为一致（原代码的 fallback 只用 `isMainWorktree`/`first`，排序不影响 main worktree 的判定；`first` 的取值与原来的"未排序 merged.first"在有自定义顺序时可能不同——原代码 `fallbackPath` 用的是未排序的 `merged`，为保持完全一致，`fallbackPath` 改为使用排序前的路径：在 `applyRepositorySnapshot` 之前不可得，因此这里保留 `snapshot.worktrees` 的顺序计算 fallback：

```swift
                let fallbackPath = snapshot.worktrees.first(where: { $0.isMainWorktree })?.path.path
                    ?? snapshot.worktrees.first?.path.path
                    ?? workspace.repositoryRoot?.path
                    ?? workspace.sshTarget?.remotePath
                    ?? ""
```

`currentWorktreePaths` 用 `Set(merged.map { $0.path.path })`（集合，与顺序无关）。

- [ ] **Step 5: 测试通过**

Run（终端面板）: 编译 + `-only-testing:TreemuxTests/WorkspaceRefreshHygieneTests` + `-only-testing:TreemuxTests/WorkspaceStoreRemoteRefreshTests` + `-only-testing:TreemuxTests/GitRepositoryServiceTests` + `-only-testing:TreemuxTests/WindowManagerTests` + `-only-testing:TreemuxTests/DetachLifecycleIntegrationTests`。
Expected: 全部 PASS。

- [ ] **Step 6: 提交**

```bash
git add Treemux/Domain/WorkspaceModels.swift Treemux/App/WorkspaceStore.swift TreemuxTests/WorkspaceRefreshHygieneTests.swift
git commit -m "perf(sidebar): skip no-op git refresh writes and generation bumps"
```

---

### Task 5: 运行会话的显式活动信号

**Files:**
- Modify: `Treemux/Domain/WorkspaceModels.swift`（`tabControllers` 附近、`closeTab`、`cleanupRemovedWorktrees`、`controller(forTabID:worktreePath:)`、`terminateAllSessions`）
- Modify: `Treemux/UI/Sidebar/WorkspaceOutlineSidebar.swift`（`updateNSView`）
- Modify: `Treemux/UI/Sidebar/SidebarCoordinator.swift`（`apply`）
- Test: `TreemuxTests/WorkspaceRefreshHygieneTests.swift`

**Interfaces:**
- Produces: `WorkspaceModel.sessionActivityRevision: Int`（`private(set)`，被观察）。
- Produces: `SidebarCoordinator` 内部 `lastActivitySignature: [String: SidebarIconActivityIndicator]`；`SidebarIconActivityIndicator` 加 `Equatable`（枚举无关联值，已自动满足；显式写出以防将来加关联值）。

- [ ] **Step 1: 追加失败测试**（加到 `WorkspaceRefreshHygieneTests`）

```swift
    func testSessionActivityRevisionTracksControllerLifecycle() {
        let ws = WorkspaceModel(name: "repo", kind: .localTerminal,
                                repositoryRoot: URL(fileURLWithPath: NSTemporaryDirectory()))
        let start = ws.sessionActivityRevision
        XCTAssertFalse(ws.hasAnyRunningSessions)

        _ = ws.sessionController   // lazily creates the active tab's controller
        XCTAssertTrue(ws.hasAnyRunningSessions)
        XCTAssertGreaterThan(ws.sessionActivityRevision, start)

        let afterCreate = ws.sessionActivityRevision
        _ = ws.sessionController   // existing controller: no change
        XCTAssertEqual(ws.sessionActivityRevision, afterCreate)

        let tabID = try! XCTUnwrap(ws.activeTabID)
        ws.closeTab(tabID)
        XCTAssertFalse(ws.hasAnyRunningSessions)
        XCTAssertGreaterThan(ws.sessionActivityRevision, afterCreate)
        ws.terminateAllSessions()
    }
```

- [ ] **Step 2: 确认失败**

Run（终端面板）: 编译。
Expected: FAIL，`value of type 'WorkspaceModel' has no member 'sessionActivityRevision'`。

- [ ] **Step 3: 实现修订号**（`WorkspaceModels.swift`）

在 `tabControllers` 声明前加：

```swift
    /// Bumped whenever the set of live session controllers changes. The
    /// sidebar's activity dot reads `hasAnyRunningSessions`, which is backed by
    /// the unobserved `tabControllers`; this observed counter is its signal.
    private(set) var sessionActivityRevision: Int = 0
```

在以下位置于修改 `tabControllers` 后 `sessionActivityRevision += 1`：
- `controller(forTabID:worktreePath:)`：`tabControllers[worktreePath]?[tabID] = ctrl` 之后。
- `closeTab(_:)`：`tabControllers[path]?.removeValue(forKey: tabID)` 之后（在 `if let ctrl` 块内）。
- `cleanupRemovedWorktrees`：`if let controllers = tabControllers.removeValue(forKey: path)` 块内。
- `terminateAllSessions()`：`tabControllers.removeAll()` 之后，仅当原本非空时递增：

```swift
    func terminateAllSessions() {
        let hadControllers = tabControllers.values.contains { !$0.isEmpty }
        for (_, controllers) in tabControllers {
            for (_, ctrl) in controllers {
                ctrl.terminateAll()
            }
        }
        tabControllers.removeAll()
        if hadControllers { sessionActivityRevision += 1 }
    }
```

注意：`sessionController` 计算属性在 SwiftUI body 中被读取时可能懒创建控制器并递增修订号；这是一次性的（已存在则不递增），不会形成更新循环。

- [ ] **Step 4: `updateNSView` 显式读取**（`WorkspaceOutlineSidebar.swift`，加在其他显式读取之后）

```swift
        // Session lifecycle signal for the activity dots: tabControllers is
        // unobserved, so read each sidebar workspace's revision explicitly.
        for workspace in store.sidebarWorkspaces {
            _ = workspace.sessionActivityRevision
        }
```

- [ ] **Step 5: `apply` 在数据未变时比较活动签名**（`SidebarCoordinator.swift`）

新增属性：

```swift
    private var lastActivitySignature: [String: SidebarIconActivityIndicator] = [:]
```

新增方法：

```swift
    /// Activity indicator per node, used to refresh rows when sessions start
    /// or stop without any structural change.
    private func activitySignature() -> [String: SidebarIconActivityIndicator] {
        var signature: [String: SidebarIconActivityIndicator] = [:]
        for node in rootNodes.flatMap({ $0.flattened() }) {
            signature[node.nodeID] = activityIndicator(for: node)
        }
        return signature
    }
```

`apply` 的两个分支末尾都更新签名；`else` 分支改为：

```swift
        } else {
            guard let outlineView = container?.outlineView else { return }
            let activity = activitySignature()
            let activityChanged = activity != lastActivitySignature
            lastActivitySignature = activity
            synchronizeSelection(on: outlineView, selectedWorkspaceID: selectedWorkspaceID)
            // synchronizeSelection refreshes visible rows only when a target
            // row is found; make sure activity changes always reach the rows.
            if activityChanged {
                refreshVisibleRows(on: outlineView)
            }
        }
```

`if dataChanged` 分支在 `synchronizeSelection(...)` 之前加 `lastActivitySignature = activitySignature()`。

`SidebarItemIconView.swift` 里：

```swift
enum SidebarIconActivityIndicator: Equatable {
```

- [ ] **Step 6: 测试通过**

Run（终端面板）: 编译 + `-only-testing:TreemuxTests/WorkspaceRefreshHygieneTests` + `-only-testing:TreemuxTests/WorkspaceModelsTests` + `-only-testing:TreemuxTests/WorkspaceModelTabKindTests`。
Expected: 全部 PASS。

- [ ] **Step 7: 提交**

```bash
git add Treemux/Domain/WorkspaceModels.swift Treemux/UI/Sidebar/WorkspaceOutlineSidebar.swift Treemux/UI/Sidebar/SidebarCoordinator.swift Treemux/UI/Sidebar/SidebarItemIconView.swift TreemuxTests/WorkspaceRefreshHygieneTests.swift
git commit -m "perf(sidebar): explicit session activity signal for activity dots"
```

---

### Task 6: "current" 徽标改值参数 + 指纹去掉 `activeWorktreePath`

**Files:**
- Modify: `Treemux/UI/Sidebar/SidebarCoordinator.swift`（`dataFingerprint`、`makeCellContent`）
- Modify: `Treemux/UI/Sidebar/SidebarNodeRow.swift`
- Modify: `Treemux/UI/Detached/RemoteGroupWindowView.swift:54-60`、`Treemux/UI/Detached/SingleWorkspaceWindowView.swift:137`
- Test: `TreemuxTests/WorkspaceRefreshHygieneTests.swift`

**Interfaces:**
- Produces: `SidebarNodeRow(node:store:theme:isSelected:activityIndicator:isCurrentWorktree:)`，`isCurrentWorktree: Bool = false`（默认值让工作区行/分离窗口调用点无需改动语义）。
- Produces: `SidebarCoordinator.dataFingerprint(workspaces:remoteGroups:detached:) -> String` 改为 `static`（internal）以便测试。

- [ ] **Step 1: 追加失败测试**（加到 `WorkspaceRefreshHygieneTests`）

```swift
    func testFingerprintIgnoresActiveWorktreePath() {
        let ws = WorkspaceModel(name: "repo", kind: .repository,
                                repositoryRoot: URL(fileURLWithPath: "/srv/repo"))
        let main = worktree("/srv/repo", branch: "main", main: true)
        let feature = worktree("/srv/repo/.worktrees/a", branch: "feat/a")
        ws.worktrees = [main, feature]
        let before = SidebarCoordinator.dataFingerprint(workspaces: [ws], remoteGroups: [], detached: [])
        ws.switchToWorktree(feature.path.path)
        let after = SidebarCoordinator.dataFingerprint(workspaces: [ws], remoteGroups: [], detached: [])
        XCTAssertEqual(before, after)
        ws.terminateAllSessions()
    }

    func testFingerprintStillTracksBranchChanges() {
        let ws = WorkspaceModel(name: "repo", kind: .repository,
                                repositoryRoot: URL(fileURLWithPath: "/srv/repo"))
        let before = SidebarCoordinator.dataFingerprint(workspaces: [ws], remoteGroups: [], detached: [])
        ws.currentBranch = "develop"
        let after = SidebarCoordinator.dataFingerprint(workspaces: [ws], remoteGroups: [], detached: [])
        XCTAssertNotEqual(before, after)
    }
```

- [ ] **Step 2: 确认失败**

Run（终端面板）: 编译。
Expected: FAIL，`dataFingerprint` 是 private 实例方法 / 指纹包含 `activeWorktreePath`。

- [ ] **Step 3: 修改指纹**（`SidebarCoordinator.swift`）

把 `private func dataFingerprint(` 改为 `static func dataFingerprint(`，并把工作区行改为：

```swift
            // activeWorktreePath is deliberately excluded: switching worktrees
            // only moves the "current" badge, which visible-row refresh
            // handles without a full reloadData().
            parts.append("\(ws.id)|\(ws.name)|\(ws.currentBranch ?? "-")|\(ws.worktrees.count)|\(iconKey)")
```

`apply` 里的调用改为 `Self.dataFingerprint(...)`。

- [ ] **Step 4: 行接收 `isCurrentWorktree`**（`SidebarNodeRow.swift`）

`SidebarNodeRow` 新增：

```swift
    /// Precomputed by the caller: activeWorktreePath is unobserved, so the
    /// "current" badge must arrive as a plain value to refresh reliably.
    var isCurrentWorktree: Bool = false
```

`.worktree` 分支传 `isCurrentWorktree: isCurrentWorktree`；`WorktreeRowContent` 新增 `let isCurrentWorktree: Bool`，并把：

```swift
            if workspace.activeWorktreePath == worktree.path.path {
```

改为：

```swift
            if isCurrentWorktree {
```

- [ ] **Step 5: coordinator 传值**（`makeCellContent`）

```swift
        let isCurrentWorktree: Bool
        if case .worktree(let ws, let wt) = node.kind {
            isCurrentWorktree = ws.activeWorktreePath == wt.path.path
        } else {
            isCurrentWorktree = false
        }
        return AnyView(
            SidebarNodeRow(
                node: node,
                store: store,
                theme: theme,
                isSelected: isSelected,
                activityIndicator: activity,
                isCurrentWorktree: isCurrentWorktree
            )
            .id(theme.activeTheme.id)
        )
```

- [ ] **Step 6: 分离窗口调用点**

`RemoteGroupWindowView` 只有工作区行，默认值 `false` 即可，无需改动。`SingleWorkspaceWindowView.sidebarRow(...)`（第 137 行附近）给 worktree 行传 `isCurrentWorktree: workspace.activeWorktreePath == worktree.path.path`（读取 `node.worktree`）：

```swift
        SidebarNodeRow(
            node: node,
            store: store,
            theme: theme,
            isSelected: localSelection == id,
            activityIndicator: activity,
            isCurrentWorktree: node.worktree.map { workspace.activeWorktreePath == $0.path.path } ?? false
        )
```

（实际参数名以该文件现有调用为准，只新增最后一个参数。）

- [ ] **Step 7: 测试通过**

Run（终端面板）: 编译 + `-only-testing:TreemuxTests/WorkspaceRefreshHygieneTests` + `-only-testing:TreemuxTests/SidebarDetachFilterTests` + `-only-testing:TreemuxTests/SidebarContextMenuTests`。
Expected: 全部 PASS。

- [ ] **Step 8: 提交**

```bash
git add Treemux/UI/Sidebar/SidebarCoordinator.swift Treemux/UI/Sidebar/SidebarNodeRow.swift Treemux/UI/Detached/SingleWorkspaceWindowView.swift TreemuxTests/WorkspaceRefreshHygieneTests.swift
git commit -m "perf(sidebar): current-worktree badge as value, no reload on worktree switch"
```

---

### Task 7: 全量验证

- [ ] **Step 1: 全量测试**

Run（终端面板）: 全量命令（见 Global Constraints）。
Expected: 全部 PASS（基线 + 新增测试）。

- [ ] **Step 2: 检查本地化与颜色**

Run: `git diff main --stat` 并确认未新增 `Text("...")` / `Color(red:` 等。
Expected: 无新增用户可见字符串、无新增硬编码颜色。

- [ ] **Step 3: 代码评审**（superpowers:requesting-code-review）

- [ ] **Step 4: 交付 GUI 冒烟**：滚动、悬停、拖动排序（本地 + 远程组）、点击 worktree（current 徽标移动、无整表闪烁）、开关终端（活动圆点）、切主题、改/重置图标、分离窗口。
