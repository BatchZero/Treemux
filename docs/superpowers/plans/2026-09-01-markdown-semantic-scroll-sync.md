# Markdown Semantic Scroll Synchronization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Markdown split mode keep the same semantic source content aligned when either source or render scrolls, with no delayed feedback or release-time snap-back.

**Architecture:** A local MarkdownUI 2.4.1 package preserves cmark source ranges and emits block geometry. Treemux maps both panes through a fractional source-line coordinate and uses command-scoped programmatic-scroll transactions instead of one-shot callback suppression.

**Tech Stack:** Swift 5, SwiftUI, AppKit, CodeEditSourceEditor 0.15.2, CodeEditTextView BatchZero revision `a2922ce`, MarkdownUI 2.4.1, swift-cmark, XCTest, XcodeGen 2.45.3.

**Spec:** `docs/superpowers/specs/2026-09-01-markdown-semantic-scroll-sync-design.md`

## Global Constraints

- Work only in `/Users/yanu/Documents/code/Terminal/treemux/.worktrees/codex+fix-markdown-semantic-scroll-sync` on branch `codex/fix-markdown-semantic-scroll-sync`.
- Keep `/Users/yanu/Documents/code/Terminal/treemux` on `main` and preserve its untracked `AGENTS.md`.
- Run UI verification only from `/Users/yanu/Library/Developer/Xcode/DerivedData/TreemuxMarkdownSemanticScrollDebug/Build/Products/Debug/Treemux.app` with `~/.treemux-debug` cleared first.
- Preserve MarkdownUI rendering, themes, code highlighting, text selection, data-URI-only images, and safe-link handling.
- Add no user-visible strings or hard-coded colors.
- Write English code comments.
- Follow red-green-refactor for every production behavior.

---

### Task 1: Vendor MarkdownUI 2.4.1 as a Local Runtime Package

**Files:**
- Create: `Packages/swift-markdown-ui/Package.swift`
- Create: `Packages/swift-markdown-ui/LICENSE`
- Create: `Packages/swift-markdown-ui/README-TREEMUX.md`
- Create: `Packages/swift-markdown-ui/Sources/MarkdownUI/**`
- Create: `Packages/swift-markdown-ui/Tests/MarkdownUITests/MarkdownSourceRangeTests.swift`
- Modify: `project.yml:10-35`
- Modify: `Treemux.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: upstream MarkdownUI 2.4.1 commit `5f613358148239d0292c0cef674a3c2314737f9e` already resolved in DerivedData.
- Produces: local Swift package product `MarkdownUI`, with the same module and product names as upstream.

- [ ] **Step 1: Copy only the upstream runtime package inputs**

Use the resolved checkout as the immutable source. Copy `Package.swift`, `LICENSE`, and `Sources/MarkdownUI`, excluding `Documentation.docc`. Do not copy `.git`, examples, snapshots, or upstream build artifacts. Bulk copying is mechanical; inspect the resulting file count and confirm all 126 non-documentation runtime files are present.

- [ ] **Step 2: Add package provenance and a focused empty test target**

Create `README-TREEMUX.md` recording upstream URL, version, commit, license, and the two intentional modifications: source-range retention and block-geometry preference emission. Update `Package.swift` so `MarkdownUITests` depends only on `MarkdownUI`; remove the unused SnapshotTesting package dependency from this local package.

Create the initial package test file:

```swift
import XCTest
@testable import MarkdownUI

final class MarkdownSourceRangeTests: XCTestCase {
    func testUpstreamMarkdownRenderingBaseline() {
        XCTAssertEqual(MarkdownContent("# Heading").renderMarkdown(), "# Heading")
    }
}
```

- [ ] **Step 3: Verify the unmodified local package baseline**

Run:

```bash
swift test --package-path Packages/swift-markdown-ui
```

Expected: the baseline test passes before source-position behavior is introduced.

- [ ] **Step 4: Point XcodeGen at the local package**

Replace the remote package declaration with:

```yaml
  MarkdownUI:
    path: Packages/swift-markdown-ui
```

Run:

```bash
xcodegen generate
```

Then confirm `Treemux.xcodeproj/project.pbxproj` contains a local package reference and no `gonzalezreal/swift-markdown-ui` URL.

- [ ] **Step 5: Verify Treemux still builds against the local unmodified package**

Run:

```bash
xcodebuild test -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS' -derivedDataPath /Users/yanu/Library/Developer/Xcode/DerivedData/TreemuxMarkdownSemanticScrollDebug CODE_SIGNING_ALLOWED=NO -skipPackagePluginValidation -only-testing:TreemuxTests/RenderedMarkdownViewTests
```

Expected: `RenderedMarkdownViewTests` passes and the build resolves MarkdownUI from `Packages/swift-markdown-ui`.

- [ ] **Step 6: Commit the local-package boundary**

```bash
git add Packages/swift-markdown-ui project.yml Treemux.xcodeproj/project.pbxproj
git commit -m "build: vendor markdown ui runtime package"
```

---

### Task 2: Preserve cmark Source Ranges and Emit MarkdownUI Geometry

**Files:**
- Create: `Packages/swift-markdown-ui/Sources/MarkdownUI/Views/MarkdownSourcePosition.swift`
- Modify: `Packages/swift-markdown-ui/Sources/MarkdownUI/Parser/BlockNode.swift`
- Modify: `Packages/swift-markdown-ui/Sources/MarkdownUI/Parser/MarkdownParser.swift`
- Modify: `Packages/swift-markdown-ui/Sources/MarkdownUI/Parser/BlockNode+Rewrite.swift`
- Modify: `Packages/swift-markdown-ui/Sources/MarkdownUI/Utility/BlockNode+ColorSchemeImage.swift`
- Modify: `Packages/swift-markdown-ui/Sources/MarkdownUI/Views/Blocks/BlockNode+View.swift`
- Modify: `Packages/swift-markdown-ui/Sources/MarkdownUI/Views/Markdown.swift`
- Test: `Packages/swift-markdown-ui/Tests/MarkdownUITests/MarkdownSourceRangeTests.swift`

**Interfaces:**
- Consumes: cmark's one-based `cmark_node_get_start_line` and `cmark_node_get_end_line` values.
- Produces: public zero-based `MarkdownSourceRange`, `MarkdownSourcePosition`, and `MarkdownSourcePositionPreferenceKey`.

- [ ] **Step 1: Write failing parser-range tests**

Add tests that expect the desired internal wrapper:

```swift
func testParsedBlocksRetainZeroBasedSourceRanges() throws {
    let content = MarkdownContent("# Heading\n\nParagraph\ncontinues")
    XCTAssertEqual(content.blocks.compactMap(\.sourceRange), [
        MarkdownSourceRange(startLine: 0, endLine: 0),
        MarkdownSourceRange(startLine: 2, endLine: 3),
    ])
}

func testFencedCodeBlockRetainsFullRange() throws {
    let content = MarkdownContent("```swift\nlet value = 1\n```")
    XCTAssertEqual(content.blocks.first?.sourceRange,
                   MarkdownSourceRange(startLine: 0, endLine: 2))
}

func testNestedListChildrenRetainRanges() throws {
    let content = MarkdownContent("- first\n- second")
    XCTAssertEqual(content.blocks.first?.allSourceRanges.map(\.startLine), [0, 0, 1])
}

func testDSLBlocksRemainUnmapped() {
    let content = MarkdownContent { Paragraph("Plain") }
    XCTAssertNil(content.blocks.first?.sourceRange)
}
```

Add a test-only recursive `allSourceRanges` helper in the test file. Its output includes the list container, each list item and each item paragraph, in preorder.

- [ ] **Step 2: Run package tests and verify the expected RED state**

Run:

```bash
swift test --package-path Packages/swift-markdown-ui --filter MarkdownSourceRangeTests
```

Expected: compilation fails because `MarkdownSourceRange`, `sourceRange`, and `allSourceRanges` do not exist.

- [ ] **Step 3: Add the source-range value and wrapper case**

Implement:

```swift
public struct MarkdownSourceRange: Hashable, Sendable {
    public let startLine: Int
    public let endLine: Int

    public init(startLine: Int, endLine: Int) {
        self.startLine = max(0, startLine)
        self.endLine = max(self.startLine, endLine)
    }
}

enum BlockNode: Hashable {
    indirect case sourceMapped(range: MarkdownSourceRange, block: BlockNode)
    // Existing cases remain unchanged.
}
```

Add `sourceRange`, `unwrapped`, and wrapper-aware `children` computed properties. Preserve the wrapper in both rewrite paths and delegate through it in image filtering and cmark serialization.

- [ ] **Step 4: Wrap every parsed block with its cmark range**

Parse each block into an unwrapped local value, then wrap only valid cmark positions:

```swift
private var sourceRange: MarkdownSourceRange? {
    let start = Int(cmark_node_get_start_line(self))
    let end = Int(cmark_node_get_end_line(self))
    guard start > 0, end >= start else { return nil }
    return MarkdownSourceRange(startLine: start - 1, endLine: end - 1)
}
```

Nested blockquote and list children already pass through `BlockNode.init(unsafeNode:)`, so they receive wrappers recursively. DSL constructors do not call this parser initializer and remain unmapped.

- [ ] **Step 5: Verify parser tests turn GREEN**

Run the filtered package test command again. Expected: all source-range tests pass and `renderMarkdown()` still returns the baseline output.

- [ ] **Step 6: Write a failing public geometry-type test**

Add:

```swift
func testSourcePositionStoresRangeAndBounds() {
    let position = MarkdownSourcePosition(
        range: .init(startLine: 2, endLine: 4),
        bounds: CGRect(x: 0, y: 20, width: 100, height: 60)
    )
    XCTAssertEqual(position.range.startLine, 2)
    XCTAssertEqual(position.bounds.maxY, 80)
}
```

Run the filtered test and confirm it fails because `MarkdownSourcePosition` is missing.

- [ ] **Step 7: Publish mapped block frames without changing their rendering**

Implement:

```swift
public struct MarkdownSourcePosition: Equatable {
    public let range: MarkdownSourceRange
    public let bounds: CGRect
}

public struct MarkdownSourcePositionPreferenceKey: PreferenceKey {
    public static let defaultValue: [MarkdownSourcePosition] = []

    public static func reduce(
        value: inout [MarkdownSourcePosition],
        nextValue: () -> [MarkdownSourcePosition]
    ) {
        value.append(contentsOf: nextValue())
    }
}
```

Install a private named coordinate space on `Markdown`'s root block sequence. Render `sourceMapped` through a type-erased wrapper whose background `GeometryReader` publishes the wrapper range and `proxy.frame(in: .named(...))`. The wrapped block is otherwise rendered by the existing switch.

- [ ] **Step 8: Run all local MarkdownUI tests**

Run `swift test --package-path Packages/swift-markdown-ui`. Expected: all tests pass with no source-range or rendering regression.

- [ ] **Step 9: Commit source-position support**

```bash
git add Packages/swift-markdown-ui
git commit -m "feat: expose markdown block source positions"
```

---

### Task 3: Build the Pure Render Source Map

**Files:**
- Create: `Treemux/UI/FileBrowser/MarkdownRenderSourceMap.swift`
- Create: `TreemuxTests/MarkdownRenderSourceMapTests.swift`

**Interfaces:**
- Consumes: `[MarkdownSourcePosition]`, document line count, and render top inset.
- Produces: `sourceLine(forRenderY:) -> CGFloat` and `renderY(forSourceLine:) -> CGFloat`.

- [ ] **Step 1: Write failing interpolation and normalization tests**

Create fixtures with a heading at lines `0...0` and Y `0...20`, paragraph at `2...5` and Y `40...200`, nested list container at `7...14`, and two smaller list-item anchors. Assert:

```swift
XCTAssertEqual(map.renderY(forSourceLine: 3.5), 100, accuracy: 0.001)
XCTAssertEqual(map.sourceLine(forRenderY: 100), 3.5, accuracy: 0.001)
XCTAssertEqual(map.renderY(forSourceLine: -20), 0)
XCTAssertEqual(map.sourceLine(forRenderY: 10_000), CGFloat(lineCount))
```

Add separate tests proving zero-height, NaN, infinite, and reversed rectangles are removed; a nested item beats its list container; and sampled source lines round-trip within `0.01`.

- [ ] **Step 2: Run the focused tests and verify RED**

Run:

```bash
xcodebuild test -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS' -derivedDataPath /Users/yanu/Library/Developer/Xcode/DerivedData/TreemuxMarkdownSemanticScrollDebug CODE_SIGNING_ALLOWED=NO -skipPackagePluginValidation -only-testing:TreemuxTests/MarkdownRenderSourceMapTests
```

Expected: compilation fails because `MarkdownRenderSourceMap` does not exist.

- [ ] **Step 3: Implement immutable anchors and symmetric mapping**

Use these production interfaces:

```swift
struct MarkdownRenderAnchor: Equatable {
    let startLine: CGFloat
    let endLine: CGFloat
    let minY: CGFloat
    let maxY: CGFloat
}

struct MarkdownRenderSourceMap: Equatable {
    let anchors: [MarkdownRenderAnchor]
    let lineCount: Int

    init(positions: [MarkdownSourcePosition], lineCount: Int, topInset: CGFloat)
    func sourceLine(forRenderY y: CGFloat) -> CGFloat
    func renderY(forSourceLine line: CGFloat) -> CGFloat
}
```

Treat source ranges as inclusive and interpolate across `max(1, endLine - startLine + 1)`. For overlapping anchors choose the smallest source span, then the smallest visible height. For gaps interpolate between the previous bottom and next top. Add start line/Y and end line/Y sentinels after normalization.

- [ ] **Step 4: Run focused and related tests GREEN**

Run the focused command, followed by `-only-testing:TreemuxTests/ScrollSyncTests`. Expected: both suites pass.

- [ ] **Step 5: Commit the pure mapping layer**

```bash
git add Treemux/UI/FileBrowser/MarkdownRenderSourceMap.swift TreemuxTests/MarkdownRenderSourceMapTests.swift
git commit -m "feat: map markdown source lines to render geometry"
```

---

### Task 4: Replace Percentage State with Command-Scoped Semantic Transactions

**Files:**
- Modify: `Treemux/UI/FileBrowser/ScrollSync.swift`
- Modify: `TreemuxTests/ScrollSyncTests.swift`

**Interfaces:**
- Consumes: fractional source lines from either pane.
- Produces: latest `MarkdownScrollCommand`, per-origin observation revisions, document revision, and per-target pending application IDs.

- [ ] **Step 1: Replace percentage expectations with failing semantic-state tests**

Delete `ScrollSyncMetricsTests` and percentage assertions. Add tests for:

```swift
let sync = ScrollSync(lineCount: 100)
let command = try XCTUnwrap(sync.publish(sourceLine: 40.5, from: .render))
XCTAssertEqual(command.location.sourceLine, 40.5)
XCTAssertEqual(command.location.documentRevision, sync.documentRevision)

sync.beginApplying(command, to: .source)
sync.endInteraction(.render)
XCTAssertNil(sync.publish(sourceLine: 5, from: .source))
XCTAssertTrue(sync.isApplying(to: .source))

sync.finishApplying(commandID: command.id, in: .source)
XCTAssertNotNil(sync.publish(sourceLine: 5, from: .source))
```

Add symmetric source-to-render tests, stale command completion tests, clamping tests, document revision reset tests, and a test that `beginInteraction(.source)` cancels a pending source application and permits immediate source publication.

- [ ] **Step 2: Run `ScrollSyncTests` and verify RED**

Expected: compilation fails because the semantic command APIs do not exist.

- [ ] **Step 3: Implement semantic command values and state machine**

Use:

```swift
struct MarkdownScrollLocation: Equatable {
    let sourceLine: CGFloat
    let documentRevision: Int
}

struct MarkdownScrollCommand: Equatable {
    let id: UInt64
    let origin: ScrollSync.Driver
    let location: MarkdownScrollLocation
}
```

`ScrollSync` keeps `lineCount`, monotonically increasing `documentRevision`, `nextCommandID`, `latestCommand`, separate source/render observation revisions, `interactionDriver`, and separate pending command IDs for source/render. `publish` returns `nil` for `.none`, a non-owning pane during a genuine interaction, or a pane with a pending programmatic application.

`beginApplying(_:to:)` rejects a stale document revision. `beginInteraction` cancels only the pending application targeting that pane. `endInteraction` never clears pending applications. `finishApplying` clears only an exactly matching command ID. `updateDocument(lineCount:)` increments the revision and clears commands, interactions, and applications without resetting observation counters.

Add `beginLayoutApplication(to:) -> UInt64` for geometry-only reflow preservation. It allocates a command ID and marks the target pane pending without publishing a command or advancing either observation revision.

- [ ] **Step 4: Run `ScrollSyncTests` GREEN**

Expected: all semantic state tests pass, especially the release-then-late-echo regression.

- [ ] **Step 5: Commit the transaction state**

```bash
git add Treemux/UI/FileBrowser/ScrollSync.swift TreemuxTests/ScrollSyncTests.swift
git commit -m "fix: make markdown scroll updates transactional"
```

---

### Task 5: Map CodeEditSourceEditor Scrolling to Fractional Source Lines

**Files:**
- Modify: `Treemux/UI/FileBrowser/ScrollSync.swift`
- Modify: `Treemux/UI/FileBrowser/TextEditorView.swift`
- Modify: `TreemuxTests/ScrollSyncTests.swift`

**Interfaces:**
- Consumes: `TextViewController.textView.layoutManager`, clip-view bounds, and render-originated commands.
- Produces: source-originated semantic publications and transaction-protected AppKit scrolling.

- [ ] **Step 1: Write failing pure source-layout calculation tests**

Extract calculations into `SourceScrollLocationMetrics` and test:

```swift
XCTAssertEqual(
    SourceScrollLocationMetrics.sourceLine(
        logicalLine: 12,
        viewportY: 130,
        lineY: 100,
        lineHeight: 60
    ),
    12.5,
    accuracy: 0.000_001
)

XCTAssertEqual(
    SourceScrollLocationMetrics.targetY(
        sourceLine: 12.5,
        lineY: 100,
        lineHeight: 60
    ),
    130,
    accuracy: 0.000_001
)
```

Add zero-height and fraction-clamping tests. Run `ScrollSyncTests` and confirm compilation fails because the metrics type is absent.

- [ ] **Step 2: Implement the pure layout calculations**

`sourceLine` clamps progress to `0..<1`; `targetY` uses the fractional part and non-negative height. Keep this type independent of AppKit so XCTest covers the math directly.

- [ ] **Step 3: Replace `ScrollSyncCoordinator` percentage reads**

Store weak references to `TextViewController.textView` and `scrollView`. In `sourceDidScroll`, query:

```swift
let line = textView.layoutManager.textLineForPosition(clipView.bounds.minY)
```

Publish `CGFloat(line.index)` plus progress through `line.yPos...line.yPos + line.height`. If `sync.isApplying(to: .source)` is true, treat the callback as an acknowledgement, restart the 200 ms settling task, and do not publish.

- [ ] **Step 4: Replace render-originated percentage application**

Change the coordinator entry point to `apply(_ command: MarkdownScrollCommand)`. Resolve `floor(sourceLine)` using `textLineForIndex`, calculate target Y from the returned `yPos` and `height`, clamp to the clip view's scrollable height, call `sync.beginApplying(command, to: .source)` before moving the clip view, and schedule exact-ID settlement afterward.

If layout is unavailable, retain only the newest pending command and retry it from the next bounds/layout callback. Cancel the task and pending command when the coordinator is destroyed.

- [ ] **Step 5: Update `TextEditorView` observation**

On `renderRevision`, retrieve `scrollSync.latestCommand`, require `.render` origin and matching document revision, and pass it to `scrollSyncCoordinator.apply`. Remove `finish(.render)` because settlement owns completion.

- [ ] **Step 6: Run source mapping and construction tests**

Run `ScrollSyncTests`, `RenderedMarkdownViewTests`, and `DocumentViewerViewTests`. Expected: all pass.

- [ ] **Step 7: Commit source integration**

```bash
git add Treemux/UI/FileBrowser/ScrollSync.swift Treemux/UI/FileBrowser/TextEditorView.swift TreemuxTests/ScrollSyncTests.swift
git commit -m "feat: synchronize source editor by markdown line"
```

---

### Task 6: Integrate MarkdownUI Geometry and Semantic Render Scrolling

**Files:**
- Modify: `Treemux/UI/FileBrowser/DocumentViewerView.swift`
- Modify: `Treemux/UI/FileBrowser/RenderedMarkdownView.swift`
- Modify: `TreemuxTests/RenderedMarkdownViewTests.swift`
- Modify: `TreemuxTests/DocumentViewerViewTests.swift`

**Interfaces:**
- Consumes: MarkdownUI source-position preferences, `MarkdownRenderSourceMap`, and source-originated commands.
- Produces: render-originated semantic publications, transaction-protected SwiftUI scrolling, and render-map regeneration across layout changes.

- [ ] **Step 1: Write failing document-revision and render-map readiness tests**

Add a pure `MarkdownRenderSyncState` value used by the view. Test that it returns no source line before a valid map, preserves the old semantic line while replacing a map, and rejects a map with a mismatched document revision.

Update construction tests to require `RenderedMarkdownView` to accept the shared sync initialized with the Markdown line count. Run the focused tests and confirm RED because the render state does not exist.

- [ ] **Step 2: Implement render synchronization state**

The state stores `map`, `documentRevision`, `layoutGeneration`, `liveY`, and the semantic line captured from the previous valid map. Its `replaceMap` returns the line that should be reapplied when no render interaction is active.

- [ ] **Step 3: Initialize and advance the document revision at the viewer boundary**

Initialize `ScrollSync(lineCount:)` from the initial Markdown content in `DocumentViewerView.init`. Whenever `debouncedContent` is replaced, call `scrollSync.updateDocument(lineCount:)` in the same main-actor operation before MarkdownUI receives the new value. Count lines with `split(separator: "\n", omittingEmptySubsequences: false).count`, with an empty document represented as one logical line.

- [ ] **Step 4: Build the map from MarkdownUI preferences**

In `RenderedMarkdownView`, observe `MarkdownSourcePositionPreferenceKey`. Rebuild `MarkdownRenderSourceMap` with the current `scrollSync.lineCount`, current document revision, and the existing 16-point top inset. Increment the layout generation for every distinct preference array.

On a usable replacement map, preserve the previous semantic source line if no render gesture is active. Start an internal render application through `ScrollSync`, scroll to the new mapped Y, and settle it through the same render transaction path.

- [ ] **Step 5: Publish render user scrolling semantically**

In `onScrollGeometryChange`, update `liveY`. If a render application is pending, acknowledge it, restart the 100 ms settling task, and return. Otherwise map `geometry.offsetY` to a source line and publish it from `.render`.

Keep render ownership through `.interacting` and inertial scrolling. On idle, end only the user interaction; do not clear a pending application.

- [ ] **Step 6: Apply source commands through the map**

On `sourceRevision`, require the latest source-originated command, matching document revision, and a valid current map. Call `sync.beginApplying(command, to: .render)` before `scrollPosition.scrollTo(y:)`. Clamp mapped Y to `0...renderMaxY`. If the target is already within 0.5 points, schedule settlement without forcing a scroll.

Cancel settlement tasks on disappearance. Remove `suppressNextPublication` and all live percentage calculations.

- [ ] **Step 7: Run focused render and synchronization tests GREEN**

Run:

```bash
xcodebuild test -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS' -derivedDataPath /Users/yanu/Library/Developer/Xcode/DerivedData/TreemuxMarkdownSemanticScrollDebug CODE_SIGNING_ALLOWED=NO -skipPackagePluginValidation -only-testing:TreemuxTests/MarkdownRenderSourceMapTests -only-testing:TreemuxTests/ScrollSyncTests -only-testing:TreemuxTests/RenderedMarkdownViewTests -only-testing:TreemuxTests/DocumentViewerViewTests
```

Expected: all focused tests pass.

- [ ] **Step 8: Commit render integration**

```bash
git add Treemux/UI/FileBrowser/DocumentViewerView.swift Treemux/UI/FileBrowser/RenderedMarkdownView.swift TreemuxTests/RenderedMarkdownViewTests.swift TreemuxTests/DocumentViewerViewTests.swift
git commit -m "feat: synchronize markdown render by source position"
```

---

### Task 7: Full Verification and Isolated Debug Validation

**Files:**
- Modify only if verification exposes an in-scope defect in the preceding files.

**Interfaces:**
- Consumes: completed local package and Treemux integration.
- Produces: fresh automated evidence, isolated Debug app, manual acceptance record, and final branch commit state.

- [ ] **Step 1: Run local MarkdownUI tests**

Run `swift test --package-path Packages/swift-markdown-ui`. Expected: all package tests pass.

- [ ] **Step 2: Run the complete Treemux suite**

Run:

```bash
xcodebuild test -project Treemux.xcodeproj -scheme Treemux -destination 'platform=macOS' -derivedDataPath /Users/yanu/Library/Developer/Xcode/DerivedData/TreemuxMarkdownSemanticScrollDebug CODE_SIGNING_ALLOWED=NO -skipPackagePluginValidation
```

Expected: every Treemux test passes. Record the executed test count and failures from the final XCTest summary.

- [ ] **Step 3: Build the isolated Debug application**

Run:

```bash
xcodebuild build -project Treemux.xcodeproj -scheme Treemux -configuration Debug -destination 'platform=macOS' -derivedDataPath /Users/yanu/Library/Developer/Xcode/DerivedData/TreemuxMarkdownSemanticScrollDebug CODE_SIGNING_ALLOWED=NO -skipPackagePluginValidation
```

Expected: `** BUILD SUCCEEDED **` and an app at `/Users/yanu/Library/Developer/Xcode/DerivedData/TreemuxMarkdownSemanticScrollDebug/Build/Products/Debug/Treemux.app`.

- [ ] **Step 4: Open only the isolated Debug app**

Run:

```bash
rm -rf ~/.treemux-debug/
open /Users/yanu/Library/Developer/Xcode/DerivedData/TreemuxMarkdownSemanticScrollDebug/Build/Products/Debug/Treemux.app
```

Do not operate the user's existing Treemux instance.

- [ ] **Step 5: Verify the original fixture and interaction matrix**

Open `/Users/yanu/Documents/code/Terminal/treemux/AGENTS.md` in split mode in the Debug app. Verify source wheel, render wheel, both scrollbar thumbs, trackpad inertia, release, rapid side switching, and split-width resizing. Confirm ordinary text aligns within one source line, composite blocks within two lines, and neither side snaps back after release.

- [ ] **Step 6: Verify unchanged single-pane modes**

Switch to source-only and render-only modes. Confirm each scrollbar operates independently and no shared command is produced.

- [ ] **Step 7: Inspect final repository state**

Run `git diff --check`, `git status --short`, `git log --oneline main..HEAD`, and inspect the complete diff. Confirm only planned files, the local MarkdownUI package, the design, and the plan are present. Confirm the main checkout remains on `main` with its pre-existing untracked `AGENTS.md` untouched.

- [ ] **Step 8: Commit any final in-scope verification correction**

If verification required a correction, first demonstrate its regression test RED against the pre-correction code, restore the correction, rerun it GREEN, and commit only those files with a focused `fix:` message. If no correction was required, create no empty commit.
