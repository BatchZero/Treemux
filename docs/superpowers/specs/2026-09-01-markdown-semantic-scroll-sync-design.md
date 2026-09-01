# Markdown Semantic Scroll Synchronization Design

## Goal

Replace split-view Markdown percentage synchronization with bidirectional semantic synchronization. Scrolling either the source editor or the MarkdownUI renderer must keep the same Markdown source content at the top of both panes, without jitter or snap-back after the gesture ends.

## Scope

This change applies only to Markdown split mode. Source-only and render-only modes retain their current scrolling behavior. It does not add user-visible settings or strings.

The implementation preserves Treemux's current native SwiftUI renderer, theme integration, code highlighting, text selection, data-URI-only image policy, and safe-link policy. It does not replace MarkdownUI with a web view.

## Root Cause

The current shared coordinate is a percentage of each pane's independently scrollable height. Source and rendered Markdown have different and non-linear layouts, so equal percentages do not identify equal content.

The current feedback guard suppresses only one programmatic scroll callback and clears pane ownership as soon as the initiating callback finishes or a live gesture ends. AppKit and SwiftUI may emit additional delayed geometry callbacks, allowing a stale programmatic callback to publish in the opposite direction and move the initiating pane back.

## Dependency Strategy

Treemux will use an in-repository local Swift package at `Packages/swift-markdown-ui`, based on MarkdownUI 2.4.1 commit `5f613358148239d0292c0cef674a3c2314737f9e`.

Only runtime source files, `Package.swift`, the upstream license, and focused source-position tests are retained. Documentation images, examples, snapshot fixtures, and unrelated development files are omitted. The package remains under its upstream license and records the upstream revision in a README.

`project.yml` will reference this local package. The generated Xcode project will be regenerated with XcodeGen. No external repository is created.

## MarkdownUI Source Positions

### Public types

The local package adds these public values:

```swift
public struct MarkdownSourceRange: Hashable, Sendable {
    public let startLine: Int
    public let endLine: Int
}

public struct MarkdownSourcePosition: Equatable {
    public let range: MarkdownSourceRange
    public let bounds: CGRect
}

public struct MarkdownSourcePositionPreferenceKey: PreferenceKey {
    public static var defaultValue: [MarkdownSourcePosition] { [] }
}
```

Line numbers are zero-based. `endLine` is inclusive and never less than `startLine`.

### Parser representation

The existing `BlockNode` enum gains an internal `sourceMapped(range:block:)` wrapper case. Markdown parsed from a string wraps every supported block node, including nested blockquote and list-item children, using `cmark_node_get_start_line` and `cmark_node_get_end_line`. Markdown built through MarkdownUI's DSL remains unwrapped and behaves exactly as before.

Operations that rewrite, filter, serialize, or traverse block nodes preserve or transparently unwrap the source wrapper. The wrapper does not alter rendered Markdown, HTML, plain text, identity, margins, or theme selection.

### Geometry publication

Rendering a `sourceMapped` node wraps the existing block view in a type-erased boundary and publishes its frame through `MarkdownSourcePositionPreferenceKey`. Frames use a named coordinate space installed on the nearest `Markdown` root, so values are relative to the Markdown content rather than the window.

Nested anchors are expected. Treemux normalizes them into a stable source map by removing invalid or zero-height frames, sorting by source range and vertical position, and preferring the most specific visible block for overlapping source ranges.

## Shared Semantic Coordinate

The live shared value becomes:

```swift
struct MarkdownScrollLocation: Equatable {
    let sourceLine: CGFloat
    let documentRevision: Int
}
```

`sourceLine` is zero-based and fractional. The integer part identifies a logical Markdown line and the fraction identifies progress within that line or block. Values are clamped to `0...lineCount`.

Every publication is wrapped in a command:

```swift
struct MarkdownScrollCommand: Equatable {
    let id: UInt64
    let origin: ScrollSync.Driver
    let location: MarkdownScrollLocation
}
```

Commands are stored per document viewer instance, so tabs and files cannot contaminate one another.

## Render Source Map

Treemux builds an immutable `MarkdownRenderSourceMap` from MarkdownUI positions plus start and end sentinels.

Each normalized entry contains:

```swift
struct MarkdownRenderAnchor: Equatable {
    let startLine: CGFloat
    let endLine: CGFloat
    let minY: CGFloat
    let maxY: CGFloat
}
```

Mapping is symmetric:

- Source line to rendered Y finds the containing anchor. It interpolates across that anchor's source range and visible height. In a source gap it interpolates between the previous anchor's bottom and the next anchor's top.
- Rendered Y to source line finds the containing or adjacent anchors by binary search and performs the inverse interpolation.
- Duplicate container anchors are discarded in favor of smaller nested ranges. Equal source ranges prefer the visible anchor with the smaller height.
- Coordinates and results are clamped. Degenerate ranges use their start line and top edge.

Fenced code blocks receive their complete source range from cmark, so interpolation naturally traverses the block instead of treating it as a one-line element.

## Source Editor Mapping

`ScrollSyncCoordinator` keeps references to both `TextViewController.textView` and its `scrollView`.

For source-to-render publication, the coordinator queries the CodeEditTextView layout manager for the text line intersecting the clip view's top Y. It converts the text line's character index to a logical line number and uses progress through the laid-out line for the fractional component.

For render-to-source application, it resolves the integer source line to the corresponding string index, asks the layout manager for that line's Y and height, adds the fractional progress, and scrolls the clip view to the resulting Y.

If layout data is temporarily unavailable, the coordinator keeps the newest command pending and retries on the next layout or bounds callback. It never falls back to global document percentage for live synchronization.

## Feedback State Machine

`suppressNextPublication` is replaced by a transaction state:

```text
idle
userScrolling(source | render)
applying(commandID, targetPane)
settling(commandID, targetPane)
```

Rules:

1. A genuine user gesture publishes a new command and becomes the interaction owner.
2. Before applying a command, the target pane records its command ID.
3. Bounds and geometry callbacks produced while that command is applying or settling are acknowledgements, not new publications.
4. Repeated acknowledgements restart a short settling deadline. Source uses 200 ms; render uses 100 ms because SwiftUI may report multiple layout passes.
5. Ending the user's gesture does not clear a target pane's pending command.
6. A genuine gesture beginning in the target pane cancels its pending command immediately and takes ownership.
7. Older command IDs and document revisions are ignored.
8. Only the latest command per direction is applied.

The deadlines are fallback cleanup. Command identity and user-interaction state, not the timer alone, determine whether an event is an echo.

## Layout Invalidation

The render source map has a layout generation. Markdown content changes, split width changes, font or theme changes, image geometry changes, and source-position preference changes produce a new generation.

Before replacing a usable map, the view retains its current semantic source location. Once the new map contains start and end sentinels and has stable geometry, the view reapplies that semantic location unless a user gesture is active.

Invalid document revisions never drive either pane.

## Error Handling

- Missing or incomplete render anchors disable programmatic semantic movement until a valid map arrives; they do not publish a percentage fallback.
- NaN, infinite, negative, reversed, hidden, and zero-height anchors are discarded.
- Empty documents map both panes to source line zero.
- A source line outside the current revision is clamped to the current line count.
- Removing or replacing a view cancels pending settling work.

## Testing

### MarkdownUI package tests

- Parsed headings, paragraphs, code blocks, lists, and nested list content expose correct zero-based ranges.
- DSL-created Markdown remains source-unmapped.
- Rewriting and renderMarkdown preserve wrapper metadata and output.

### Treemux unit tests

- Render-map interpolation is monotonic, clamped, and approximately round-trips in both directions.
- Nested and duplicate anchors choose the most specific visible block.
- Empty, invalid, and zero-height anchors are rejected.
- Render-originated commands reject all delayed source echoes after the render gesture ends.
- Source-originated commands reject all delayed render echoes symmetrically.
- A new genuine gesture cancels a pending programmatic command and takes control immediately.
- Stale document revisions and command IDs are ignored.

### Integration verification

Build and open only the uniquely derived Debug app with an isolated `~/.treemux-debug` data directory. Use `/Users/yanu/Documents/code/Terminal/treemux/AGENTS.md` and verify wheel, trackpad inertia, thumb dragging, release, rapid direction switching, split resizing, and both source-to-render and render-to-source movement.

Acceptance criteria:

- Normal prose aligns within one logical source line at the top of both panes.
- Large composite blocks align within two logical source lines.
- No jitter or snap-back occurs during or after dragging either scrollbar.
- Source-only and render-only modes remain unchanged.

## Files

- Create `Packages/swift-markdown-ui` from upstream 2.4.1 runtime sources.
- Modify local MarkdownUI parser, block traversal, renderer, and package tests for source ranges.
- Modify `project.yml` and regenerate `Treemux.xcodeproj/project.pbxproj` for the local package.
- Replace percentage calculations and one-shot suppression in `Treemux/UI/FileBrowser/ScrollSync.swift`.
- Add render source-map types in `Treemux/UI/FileBrowser/MarkdownRenderSourceMap.swift`.
- Integrate geometry preferences in `Treemux/UI/FileBrowser/RenderedMarkdownView.swift`.
- Integrate source-line layout mapping in `Treemux/UI/FileBrowser/TextEditorView.swift` and `ScrollSyncCoordinator`.
- Replace and extend `TreemuxTests/ScrollSyncTests.swift`; add `TreemuxTests/MarkdownRenderSourceMapTests.swift`.

## Non-Goals

- Pixel-perfect equivalence with VS Code's HTML renderer.
- Synchronizing selections or cursor positions.
- Network image loading.
- A new preference UI.
- Refactoring unrelated document viewer or theme code.
