import MarkdownUI
import SwiftUI

/// Inline-image counterpart of DataURIImageProvider — also `data:`-only.
/// Conforms to MarkdownUI's `InlineImageProvider` protocol.
/// The `throws` in the signature means non-data: URLs throw and are silently
/// suppressed by MarkdownUI — no network request is ever made.
struct DataURIInlineImageProvider: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image {
        if let nsImage = DataURIImage.decode(url) {
            return Image(nsImage: nsImage)
        }
        // Non-data: URLs: throw to signal failure — MarkdownUI renders nothing.
        // This is the mandatory no-network guarantee for inline images.
        // NOTE: throwing here causes MarkdownUI's inline-image task group to drop ALL inline
        // images in the same paragraph (not just the offending one). This is acceptable because
        // it only ever removes images (no security impact), and is a MarkdownUI task-group
        // behavior — not something fixable inside this provider.
        throw URLError(.unsupportedURL)
    }
}

enum RenderScrollTargetKind: Equatable {
    case source
    case layout
}

struct RenderScrollDesiredTarget: Equatable {
    let commandID: UInt64
    let kind: RenderScrollTargetKind
    let sourceLine: CGFloat
    var awaitsMap: Bool
}

struct RenderScrollSettlementTicket: Equatable {
    let commandID: UInt64
    fileprivate let token: UUID
}

/// Owns both the exact settlement identity and the semantic target that must
/// survive preference/geometry callback ordering until settlement completes.
struct RenderScrollSettlementState {
    private(set) var ownedCommandID: UInt64?
    private(set) var desiredTarget: RenderScrollDesiredTarget?
    private var currentToken: UUID?

    mutating func begin(
        commandID: UInt64,
        kind: RenderScrollTargetKind,
        sourceLine: CGFloat,
        awaitsMap: Bool
    ) {
        ownedCommandID = commandID
        desiredTarget = RenderScrollDesiredTarget(
            commandID: commandID,
            kind: kind,
            sourceLine: sourceLine,
            awaitsMap: awaitsMap
        )
        currentToken = nil
    }

    mutating func setAwaitsMap(_ awaitsMap: Bool) {
        desiredTarget?.awaitsMap = awaitsMap
    }

    mutating func arm(commandID: UInt64) -> RenderScrollSettlementTicket {
        let ticket = RenderScrollSettlementTicket(commandID: commandID, token: UUID())
        ownedCommandID = commandID
        currentToken = ticket.token
        return ticket
    }

    mutating func suspend() {
        currentToken = nil
    }

    mutating func suspendIfCurrent(_ ticket: RenderScrollSettlementTicket) -> Bool {
        guard ownedCommandID == ticket.commandID, currentToken == ticket.token else { return false }
        currentToken = nil
        return true
    }

    mutating func finishIfCurrent(_ ticket: RenderScrollSettlementTicket) -> UInt64? {
        guard ownedCommandID == ticket.commandID, currentToken == ticket.token else { return nil }
        let commandID = ticket.commandID
        clear()
        return commandID
    }

    mutating func takeForTeardown() -> UInt64? {
        let commandID = ownedCommandID
        clear()
        return commandID
    }

    mutating func clear() {
        ownedCommandID = nil
        desiredTarget = nil
        currentToken = nil
    }
}

/// Retains programmatic semantic ownership across settlement and later reflow.
/// Automatic callbacks remap this line; source commands replace it and a real
/// render interaction clears it before publishing user geometry.
private struct RenderSemanticIntent {
    var sourceLine: CGFloat
}

enum MarkdownRenderSyncEvent: Equatable {
    case documentRevisionChanged(Int, lineCount: Int)
    case positionsChanged([MarkdownSourcePosition], documentRevision: Int)
    case geometryChanged(RenderScrollGeometry)
    case interactionBegan
    case interactionEnded
    case sourceCommand(MarkdownScrollCommand)
}

enum MarkdownRenderSyncEffect: Equatable {
    case publishUserLine(CGFloat)
    case beginSourceApplication(command: MarkdownScrollCommand, targetY: CGFloat)
    case beginLayoutApplication(commandID: UInt64, sourceLine: CGFloat, targetY: CGFloat?)
    case reapplyPendingTarget(commandID: UInt64, sourceLine: CGFloat, targetY: CGFloat)
    case acknowledgePending(commandID: UInt64)
    case waitForPendingTarget(commandID: UInt64)
    case wait
}

/// Reduces SwiftUI callback ordering into explicit render scroll effects.
/// ScrollSync transaction changes happen here; the view consumes only the
/// physical scroll/re-arm effects returned by `reduce`.
struct MarkdownRenderSyncState {
    private static let topInset: CGFloat = 16

    private(set) var map: MarkdownRenderSourceMap?
    private(set) var documentRevision: Int
    private(set) var lineCount: Int
    private(set) var layoutGeneration = 0
    private(set) var geometry: RenderScrollGeometry?
    private(set) var latestPositions: [MarkdownSourcePosition] = []
    private(set) var isInteracting = false

    private var waitingSourceCommand: MarkdownScrollCommand?
    private var consumedSourceCommandID: UInt64?
    private var settlementState = RenderScrollSettlementState()
    private var semanticIntent: RenderSemanticIntent?
    private var callbackConsumer: ScrollSync.ConsumerToken?

    init(documentRevision: Int, lineCount: Int) {
        self.documentRevision = documentRevision
        self.lineCount = max(0, lineCount)
    }

    mutating func reduce(
        _ event: MarkdownRenderSyncEvent,
        sync: ScrollSync
    ) -> MarkdownRenderSyncEffect {
        switch event {
        case let .documentRevisionChanged(newRevision, newLineCount):
            return documentRevisionChanged(
                newRevision,
                lineCount: newLineCount,
                sync: sync
            )
        case let .positionsChanged(positions, candidateRevision):
            return positionsChanged(
                positions,
                documentRevision: candidateRevision,
                sync: sync
            )
        case let .geometryChanged(newGeometry):
            return geometryChanged(newGeometry, sync: sync)
        case .interactionBegan:
            settlementState.clear()
            semanticIntent = nil
            waitingSourceCommand = nil
            isInteracting = true
            guard beginRenderInteraction(sync: sync) else { return .wait }
            return publishCurrentUserLine(sync: sync)
        case .interactionEnded:
            guard isInteracting else { return .wait }
            isInteracting = false
            guard endRenderInteraction(sync: sync) else { return .wait }
            return publishCurrentUserLine(sync: sync)
        case let .sourceCommand(command):
            return sourceCommand(command, sync: sync)
        }
    }

    mutating func reduce(
        _ event: MarkdownRenderSyncEvent,
        sync: ScrollSync,
        consumer: ScrollSync.ConsumerToken
    ) -> MarkdownRenderSyncEffect {
        guard sync.isActiveConsumer(consumer, for: .render) else { return .wait }
        callbackConsumer = consumer
        defer { callbackConsumer = nil }
        return reduce(event, sync: sync)
    }

    mutating func armSettlement(commandID: UInt64) -> RenderScrollSettlementTicket {
        settlementState.arm(commandID: commandID)
    }

    mutating func finishSettlement(
        _ ticket: RenderScrollSettlementTicket,
        sync: ScrollSync
    ) -> Bool {
        guard sync.pendingApplicationID(for: .render) == ticket.commandID else {
            _ = settlementState.suspendIfCurrent(ticket)
            return false
        }
        guard let commandID = settlementState.finishIfCurrent(ticket) else { return false }
        sync.finishApplying(commandID: commandID, in: .render)
        return true
    }

    mutating func finishSettlement(
        _ ticket: RenderScrollSettlementTicket,
        sync: ScrollSync,
        consumer: ScrollSync.ConsumerToken
    ) -> Bool {
        guard sync.isActiveConsumer(consumer, for: .render) else {
            _ = settlementState.suspendIfCurrent(ticket)
            return false
        }
        return finishSettlement(ticket, sync: sync)
    }

    mutating func finishOwnedSettlement(sync: ScrollSync) {
        semanticIntent = nil
        guard let commandID = settlementState.takeForTeardown() else { return }
        sync.finishApplying(commandID: commandID, in: .render)
    }

    private mutating func documentRevisionChanged(
        _ newRevision: Int,
        lineCount newLineCount: Int,
        sync: ScrollSync
    ) -> MarkdownRenderSyncEffect {
        guard newRevision == sync.documentRevision,
              newLineCount == sync.lineCount,
              newRevision != documentRevision || newLineCount != lineCount else {
            return .wait
        }

        let continuesRenderInteraction = isInteracting
        let sourceLine = continuesRenderInteraction ? nil : (
            settlementState.desiredTarget?.sourceLine
                ?? semanticIntent?.sourceLine
                ?? currentSemanticLine()
        )
        documentRevision = newRevision
        lineCount = max(0, newLineCount)
        waitingSourceCommand = nil
        consumedSourceCommandID = nil
        settlementState.clear()
        semanticIntent = sourceLine.map {
            RenderSemanticIntent(sourceLine: $0)
        }
        map = makeMap(positions: latestPositions)
        advanceLayoutGeneration()

        if continuesRenderInteraction {
            // Document reset clears shared ownership, but the same SwiftUI
            // interaction phase does not emit a second begin callback.
            guard beginRenderInteraction(sync: sync) else { return .wait }
            return .wait
        }

        guard let sourceLine else { return .wait }
        return beginLayoutApplication(
            sourceLine: sourceLine,
            awaitsMap: map?.isUsable != true,
            targetY: targetY(forSourceLine: sourceLine),
            sync: sync
        )
    }

    private mutating func positionsChanged(
        _ positions: [MarkdownSourcePosition],
        documentRevision candidateRevision: Int,
        sync: ScrollSync
    ) -> MarkdownRenderSyncEffect {
        guard candidateRevision == documentRevision,
              candidateRevision == sync.documentRevision else {
            return .wait
        }

        let semanticLineBeforeReplacement = settlementState.desiredTarget?.sourceLine
            ?? semanticIntent?.sourceLine
            ?? currentSemanticLine()
        // Reuse the existing map when positions did not change so repeated
        // preference deliveries avoid rebuilding and canonicalizing anchors.
        let candidate: MarkdownRenderSourceMap
        let changed: Bool
        if let existingMap = map, positions == latestPositions {
            candidate = existingMap
            changed = false
        } else {
            let built = makeMap(positions: positions)
            changed = built != map || positions != latestPositions
            candidate = built
            latestPositions = positions
            map = built
        }
        if changed {
            advanceLayoutGeneration()
        }

        if candidate.isUsable {
            settlementState.setAwaitsMap(false)
        } else if settlementState.desiredTarget != nil {
            settlementState.setAwaitsMap(true)
        }

        if isInteracting || sync.interactionDriver == .render {
            waitingSourceCommand = nil
            return publishCurrentUserLine(sync: sync)
        }

        if waitingSourceCommand != nil {
            guard candidate.isUsable, geometry?.isUsable == true else { return .wait }
            return applyWaitingSourceCommand(sync: sync)
        }

        if settlementState.desiredTarget != nil {
            return pendingTargetEffect(sync: sync)
        }

        guard changed, let semanticLineBeforeReplacement else { return .wait }
        let targetY = candidate.isUsable ? targetY(forSourceLine: semanticLineBeforeReplacement) : nil
        return beginLayoutApplication(
            sourceLine: semanticLineBeforeReplacement,
            awaitsMap: !candidate.isUsable,
            targetY: targetY,
            sync: sync
        )
    }

    private mutating func geometryChanged(
        _ newGeometry: RenderScrollGeometry,
        sync: ScrollSync
    ) -> MarkdownRenderSyncEffect {
        guard newGeometry.isUsable else {
            let semanticLineBeforeInvalidation = settlementState.desiredTarget?.sourceLine
                ?? semanticIntent?.sourceLine
                ?? currentSemanticLine()
            geometry = nil

            if isInteracting || sync.interactionDriver == .render {
                waitingSourceCommand = nil
                return .wait
            }

            if let target = settlementState.desiredTarget,
               sync.pendingApplicationID(for: .render) == target.commandID {
                settlementState.suspend()
                return .waitForPendingTarget(commandID: target.commandID)
            }

            guard let semanticLineBeforeInvalidation else { return .wait }
            advanceLayoutGeneration()
            return beginLayoutApplication(
                sourceLine: semanticLineBeforeInvalidation,
                awaitsMap: map?.isUsable != true,
                targetY: nil,
                sync: sync
            )
        }

        let oldGeometry = geometry
        let semanticLineBeforeChange = settlementState.desiredTarget?.sourceLine
            ?? semanticIntent?.sourceLine
            ?? currentSemanticLine()
        let contentHeightChanged = oldGeometry.map {
            $0.contentHeight != newGeometry.contentHeight
        } ?? false
        let viewportHeightChanged = oldGeometry.map {
            $0.viewportHeight != newGeometry.viewportHeight
        } ?? false
        let dimensionsChanged = contentHeightChanged || viewportHeightChanged
        geometry = newGeometry

        if isInteracting || sync.interactionDriver == .render {
            waitingSourceCommand = nil
            return publishCurrentUserLine(sync: sync)
        }

        if waitingSourceCommand != nil, !dimensionsChanged {
            let sourceEffect = applyWaitingSourceCommand(sync: sync)
            if sourceEffect != .wait {
                return sourceEffect
            }
        }

        if settlementState.desiredTarget != nil {
            return pendingTargetEffect(sync: sync)
        }

        if contentHeightChanged {
            advanceLayoutGeneration()
            guard let semanticLineBeforeChange else { return .wait }
            let awaitsMap = semanticIntent == nil || map?.isUsable != true
            return beginLayoutApplication(
                sourceLine: semanticLineBeforeChange,
                awaitsMap: awaitsMap,
                targetY: awaitsMap ? nil : targetY(forSourceLine: semanticLineBeforeChange),
                sync: sync
            )
        }

        if viewportHeightChanged {
            advanceLayoutGeneration()
            guard let semanticLineBeforeChange else { return .wait }
            let awaitsMap = map?.isUsable != true
            return beginLayoutApplication(
                sourceLine: semanticLineBeforeChange,
                awaitsMap: awaitsMap,
                targetY: awaitsMap ? nil : targetY(forSourceLine: semanticLineBeforeChange),
                sync: sync
            )
        }

        guard oldGeometry != nil else { return .wait }
        if let semanticIntent {
            guard let targetY = targetY(forSourceLine: semanticIntent.sourceLine) else {
                return .wait
            }
            guard abs(newGeometry.offsetY - targetY) > 0.5 else { return .wait }
            return beginLayoutApplication(
                sourceLine: semanticIntent.sourceLine,
                awaitsMap: false,
                targetY: targetY,
                sync: sync
            )
        }
        return publishCurrentUserLine(sync: sync)
    }

    private mutating func sourceCommand(
        _ command: MarkdownScrollCommand,
        sync: ScrollSync
    ) -> MarkdownRenderSyncEffect {
        guard command.origin == .source,
              command.location.documentRevision == documentRevision,
              command.location.documentRevision == sync.documentRevision,
              command.id != consumedSourceCommandID,
              sync.latestCommand == command else {
            return .wait
        }
        guard !isInteracting, sync.interactionDriver != .render else {
            waitingSourceCommand = nil
            return .wait
        }

        if semanticIntent == nil {
            semanticIntent = RenderSemanticIntent(sourceLine: command.location.sourceLine)
        } else {
            semanticIntent?.sourceLine = command.location.sourceLine
        }
        waitingSourceCommand = command
        return applyWaitingSourceCommand(sync: sync)
    }

    private mutating func applyWaitingSourceCommand(
        sync: ScrollSync
    ) -> MarkdownRenderSyncEffect {
        guard !isInteracting,
              sync.interactionDriver != .render,
              let command = waitingSourceCommand,
              command.location.documentRevision == documentRevision,
              sync.latestCommand == command,
              let map,
              map.isUsable,
              let geometry,
              geometry.isUsable,
              beginApplyingSourceCommand(command, sync: sync) else {
            return .wait
        }

        let targetY = min(
            max(map.renderY(forSourceLine: command.location.sourceLine), 0),
            geometry.maxY
        )
        consumedSourceCommandID = command.id
        waitingSourceCommand = nil
        if semanticIntent == nil {
            semanticIntent = RenderSemanticIntent(sourceLine: command.location.sourceLine)
        } else {
            semanticIntent?.sourceLine = command.location.sourceLine
        }
        settlementState.begin(
            commandID: command.id,
            kind: .source,
            sourceLine: command.location.sourceLine,
            awaitsMap: false
        )
        return .beginSourceApplication(command: command, targetY: targetY)
    }

    private mutating func beginLayoutApplication(
        sourceLine: CGFloat,
        awaitsMap: Bool,
        targetY: CGFloat?,
        sync: ScrollSync
    ) -> MarkdownRenderSyncEffect {
        if semanticIntent == nil {
            semanticIntent = RenderSemanticIntent(sourceLine: sourceLine)
        } else {
            semanticIntent?.sourceLine = sourceLine
        }
        guard let commandID = beginRenderLayoutApplication(sync: sync) else {
            return .wait
        }
        settlementState.begin(
            commandID: commandID,
            kind: .layout,
            sourceLine: sourceLine,
            awaitsMap: awaitsMap
        )
        return .beginLayoutApplication(
            commandID: commandID,
            sourceLine: sourceLine,
            targetY: targetY
        )
    }

    private mutating func pendingTargetEffect(
        sync: ScrollSync
    ) -> MarkdownRenderSyncEffect {
        guard let target = settlementState.desiredTarget,
              sync.pendingApplicationID(for: .render) == target.commandID else {
            settlementState.suspend()
            return .wait
        }
        guard !target.awaitsMap,
              let targetY = targetY(forSourceLine: target.sourceLine) else {
            settlementState.suspend()
            return .waitForPendingTarget(commandID: target.commandID)
        }
        if let geometry,
           abs(geometry.offsetY - targetY) <= 0.5 {
            return .acknowledgePending(commandID: target.commandID)
        }
        return .reapplyPendingTarget(
            commandID: target.commandID,
            sourceLine: target.sourceLine,
            targetY: targetY
        )
    }

    private mutating func publishCurrentUserLine(
        sync: ScrollSync
    ) -> MarkdownRenderSyncEffect {
        guard let map,
              map.isUsable,
              let geometry,
              geometry.isUsable else {
            return .wait
        }
        let sourceLine = map.sourceLine(forRenderY: geometry.offsetY)
        guard publishRenderLine(sourceLine, sync: sync) else {
            return .wait
        }
        waitingSourceCommand = nil
        semanticIntent = nil
        return .publishUserLine(sourceLine)
    }

    private func beginRenderInteraction(sync: ScrollSync) -> Bool {
        guard let callbackConsumer else {
            sync.beginInteraction(.render)
            return true
        }
        return sync.beginInteraction(.render, consumer: callbackConsumer)
    }

    private func endRenderInteraction(sync: ScrollSync) -> Bool {
        guard let callbackConsumer else {
            sync.endInteraction(.render)
            return true
        }
        return sync.endInteraction(.render, consumer: callbackConsumer)
    }

    private func beginApplyingSourceCommand(
        _ command: MarkdownScrollCommand,
        sync: ScrollSync
    ) -> Bool {
        guard let callbackConsumer else {
            return sync.beginApplying(command, to: .render)
        }
        return sync.beginApplying(command, to: .render, consumer: callbackConsumer)
    }

    private func beginRenderLayoutApplication(sync: ScrollSync) -> UInt64? {
        guard let callbackConsumer else {
            return sync.beginLayoutApplication(to: .render)
        }
        return sync.beginLayoutApplication(to: .render, consumer: callbackConsumer)
    }

    private func publishRenderLine(_ sourceLine: CGFloat, sync: ScrollSync) -> Bool {
        if let callbackConsumer {
            return sync.publish(
                sourceLine: sourceLine,
                from: .render,
                consumer: callbackConsumer
            ) != nil
        }
        return sync.publish(sourceLine: sourceLine, from: .render) != nil
    }

    private func currentSemanticLine() -> CGFloat? {
        guard let map,
              map.isUsable,
              let geometry,
              geometry.isUsable else {
            return nil
        }
        return map.sourceLine(forRenderY: geometry.offsetY)
    }

    private func targetY(forSourceLine sourceLine: CGFloat) -> CGFloat? {
        guard let map,
              map.isUsable,
              let geometry,
              geometry.isUsable else {
            return nil
        }
        return min(max(map.renderY(forSourceLine: sourceLine), 0), geometry.maxY)
    }

    private func makeMap(positions: [MarkdownSourcePosition]) -> MarkdownRenderSourceMap {
        MarkdownRenderSourceMap(
            positions: positions,
            lineCount: lineCount,
            topInset: Self.topInset
        )
    }

    private mutating func advanceLayoutGeneration() {
        guard let nextGeneration = checkedIncrement(layoutGeneration) else {
            preconditionFailure("Markdown render layout generations are exhausted.")
        }
        layoutGeneration = nextGeneration
    }
}

/// Work that `RenderedMarkdownView.body` depends on but that only changes
/// with the document or the theme — parsing the Markdown and building the code
/// highlighter — memoized here for the lifetime of one preview.
///
/// In Split mode every scroll frame rewrites the view's sync state and
/// re-evaluates `body`. Without this cache each evaluation re-parsed the whole
/// document, and handed MarkdownUI a brand-new highlighter, which SwiftUI
/// treats as a changed environment value and so re-ran tree-sitter highlighting
/// for every code block of the document, every frame.
@MainActor
final class MarkdownRenderCache {
    private var parsed: (source: String, processed: ProcessedMarkdownDocument, content: MarkdownContent)?
    private var highlighter: (themeID: String, colors: [String: String], font: Font, value: MarkdownCodeSyntaxHighlighter)?

    #if DEBUG
    /// Test seams: real cmark parses (cache misses) per cache and across the
    /// process, so tests can assert that re-renders do not re-parse an
    /// unchanged document.
    nonisolated(unsafe) private(set) static var debugTotalParseCount = 0
    private(set) var debugParseCount = 0
    #endif

    /// The preprocessed + parsed document, re-parsed only when `source` differs
    /// from the last parse.
    func parsedDocument(for source: String) -> (processed: ProcessedMarkdownDocument, content: MarkdownContent) {
        if let parsed, parsed.source == source {
            return (parsed.processed, parsed.content)
        }
        #if DEBUG
        debugParseCount += 1
        Self.debugTotalParseCount += 1
        #endif
        let processed = MarkdownDocumentPreprocessor.process(source)
        let content = MarkdownContent(processed.markdown)
        parsed = (source, processed, content)
        return (processed, content)
    }

    func content(for source: String) -> MarkdownContent {
        parsedDocument(for: source).content
    }

    /// A code highlighter for the theme's capture colors. Returning the same
    /// value while the theme is unchanged keeps the SwiftUI environment value
    /// stable, so code-block views are not invalidated by unrelated re-renders.
    /// The highlighter itself keeps the finished results, so a rebuilt Markdown
    /// subtree (new document revision) re-highlights only blocks that changed.
    func codeHighlighter(for theme: Theme, font: Font) -> MarkdownCodeSyntaxHighlighter {
        if let highlighter, highlighter.themeID == theme.id, highlighter.font == font {
            return highlighter.value
        }
        let colors = CodeHighlightTheme.resolvedHex(ansi: theme.terminal.ansi, ui: theme.ui)
        if let highlighter, highlighter.colors == colors, highlighter.font == font {
            return highlighter.value
        }
        let value = MarkdownCodeSyntaxHighlighter(
            captureColors: colors.mapValues { Color(hex: $0) },
            font: font)
        highlighter = (theme.id, colors, font, value)
        return value
    }
}

/// Non-observable reference box for scroll-sync runtime state so high-frequency
/// scroll geometry / settlement updates never trigger redundant SwiftUI `body` passes.
@MainActor
private final class MarkdownRenderSyncBox {
    var state: MarkdownRenderSyncState
    var settlementTask: Task<Void, Never>?

    init(documentRevision: Int, lineCount: Int) {
        self.state = MarkdownRenderSyncState(
            documentRevision: documentRevision,
            lineCount: lineCount
        )
    }

    deinit {
        settlementTask?.cancel()
    }
}

/// Security-hardened markdown rendering surface:
/// - renders `data:` and workspace-relative images (local or SSH) with zero remote fetch,
/// - routes `http`/`https`/`mailto` links to the system browser and relative
///   workspace links directly to sibling sub-tabs,
/// - highlights code blocks via tree-sitter with copyable headers,
/// - renders Mermaid diagrams and KaTeX display math offline,
/// - renders collapsible YAML frontmatter and GitHub Alerts.
struct RenderedMarkdownView: View {
    private static let topInset: CGFloat = 16
    private static let settlingDelayNanoseconds: UInt64 = 100_000_000

    #if DEBUG
    /// Test seam: counts body evaluations (one per scroll-sync state write).
    nonisolated(unsafe) private(set) static var debugBodyCount = 0
    #endif

    @Environment(ThemeManager.self) private var theme
    let content: String
    let scrollSync: ScrollSync?
    let documentPath: String?
    let workspaceRoot: String?
    let dataSource: (any FileBrowserDataSource)?
    let onOpenWorkspaceFile: ((String) -> Void)?
    @State private var renderCache = MarkdownRenderCache()
    @State private var scrollPosition = ScrollPosition()
    @State private var syncBox: MarkdownRenderSyncBox
    @State private var consumerToken: ScrollSync.ConsumerToken

    init(
        content: String,
        scrollSync: ScrollSync? = nil,
        documentPath: String? = nil,
        workspaceRoot: String? = nil,
        dataSource: (any FileBrowserDataSource)? = nil,
        onOpenWorkspaceFile: ((String) -> Void)? = nil
    ) {
        self.content = content
        self.scrollSync = scrollSync
        self.documentPath = documentPath
        self.workspaceRoot = workspaceRoot
        self.dataSource = dataSource
        self.onOpenWorkspaceFile = onOpenWorkspaceFile
        _syncBox = State(initialValue: MarkdownRenderSyncBox(
            documentRevision: scrollSync?.documentRevision ?? 0,
            lineCount: scrollSync?.lineCount ?? 0
        ))
        _consumerToken = State(initialValue: ScrollSync.ConsumerToken())
    }

    var body: some View {
        #if DEBUG
        Self.debugBodyCount += 1
        #endif
        let activeTheme = theme.activeTheme
        let parsed = renderCache.parsedDocument(for: content)
        let imageProvider = WorkspaceMarkdownImageProvider(
            documentPath: documentPath,
            workspaceRoot: workspaceRoot,
            dataSource: dataSource
        )
        let inlineImageProvider = WorkspaceMarkdownInlineImageProvider(
            documentPath: documentPath,
            workspaceRoot: workspaceRoot,
            dataSource: dataSource
        )
        let codeHighlighter = renderCache.codeHighlighter(
            for: activeTheme,
            font: DesignFonts.dataBody
        )
        return ScrollView {
            MarkdownThemeSurface(
                themeID: activeTheme.id,
                source: content,
                documentRevision: scrollSync?.documentRevision
            ) {
                VStack(alignment: .leading, spacing: Spacing.p12) {
                    if parsed.processed.hasFrontmatter {
                        MarkdownFrontmatterCard(entries: parsed.processed.frontmatter)
                    }
                    Markdown(parsed.content)
                        .id(scrollSync?.documentRevision ?? 0)
                        .markdownImageProvider(imageProvider)
                        .markdownInlineImageProvider(inlineImageProvider)
                        .markdownCodeSyntaxHighlighter(codeHighlighter)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Self.topInset)
                .padding(.horizontal, Spacing.p24)
            }
            .equatable()
            // Reading column: 960pt cap (incl. insets), centered on wide displays,
            // full-width in Split mode.
            .frame(maxWidth: 960, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollPosition($scrollPosition)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            guard let scrollSync else { return }
            scrollSync.registerConsumer(consumerToken, for: .render)
            guard let command = scrollSync.reservedCommand(
                for: .render,
                consumer: consumerToken
            ) else {
                return
            }
            consume(syncBox.state.reduce(
                .sourceCommand(command),
                sync: scrollSync,
                consumer: consumerToken
            ))
        }
        .onPreferenceChange(MarkdownSourcePositionPreferenceKey.self) { positions in
            guard let scrollSync else { return }
            consume(syncBox.state.reduce(
                .positionsChanged(
                    positions,
                    documentRevision: scrollSync.documentRevision
                ),
                sync: scrollSync,
                consumer: consumerToken
            ))
        }
        .onScrollPhaseChange { _, newPhase in
            guard let scrollSync else { return }
            if newPhase == .interacting {
                cancelSettlementTask()
                consume(syncBox.state.reduce(
                    .interactionBegan,
                    sync: scrollSync,
                    consumer: consumerToken
                ))
            } else if !newPhase.isScrolling {
                consume(syncBox.state.reduce(
                    .interactionEnded,
                    sync: scrollSync,
                    consumer: consumerToken
                ))
            }
        }
        .onDisappear {
            finishOwnedSettlement()
            guard let scrollSync else { return }
            scrollSync.endInteraction(.render, consumer: consumerToken)
            scrollSync.unregisterConsumer(consumerToken, for: .render)
        }
        .onScrollGeometryChange(for: RenderScrollGeometry.self) { geometry in
            RenderScrollGeometry(
                offsetY: geometry.contentOffset.y,
                contentHeight: geometry.contentSize.height,
                viewportHeight: geometry.containerSize.height
            )
        } action: { _, geometry in
            guard let scrollSync else { return }
            consume(syncBox.state.reduce(
                .geometryChanged(geometry),
                sync: scrollSync,
                consumer: consumerToken
            ))
        }
        .onChange(of: scrollSync?.sourceRevision) { _, _ in
            guard let scrollSync,
                  let command = scrollSync.latestCommand else {
                return
            }
            consume(syncBox.state.reduce(
                .sourceCommand(command),
                sync: scrollSync,
                consumer: consumerToken
            ))
        }
        .onChange(of: scrollSync?.documentRevision) { _, newRevision in
            guard let scrollSync, let newRevision else { return }
            cancelSettlementTask()
            consume(syncBox.state.reduce(
                .documentRevisionChanged(newRevision, lineCount: scrollSync.lineCount),
                sync: scrollSync,
                consumer: consumerToken
            ))
        }
        .background(theme.paneBackground)
        .environment(\.openURL, OpenURLAction { url in
            if RenderedDocumentPolicy.isAllowedLinkScheme(url.scheme) {
                NSWorkspace.shared.open(url)
                return .handled
            }
            if let documentPath,
               let workspaceRoot,
               let onOpenWorkspaceFile,
               (url.scheme == nil || url.scheme?.lowercased() == "file") {
                let rawTarget = url.scheme == nil ? url.relativeString : url.path
                if let resolved = HardenedWebContent.resolveRelativeWorkspacePath(
                    rawTarget,
                    relativeTo: documentPath,
                    workspaceRoot: workspaceRoot
                ) {
                    onOpenWorkspaceFile(resolved)
                    return .handled
                }
            }
            return .discarded // block javascript:/unknown/out-of-workspace schemes
        })
    }

    private func consume(_ effect: MarkdownRenderSyncEffect) {
        switch effect {
        case .publishUserLine, .wait:
            break
        case let .beginSourceApplication(command, targetY):
            applyRenderY(targetY, commandID: command.id)
        case let .beginLayoutApplication(commandID, _, targetY):
            if let targetY {
                applyRenderY(targetY, commandID: commandID)
            }
        case let .reapplyPendingTarget(commandID, _, targetY):
            applyRenderY(targetY, commandID: commandID)
        case let .acknowledgePending(commandID):
            restartSettlement(commandID: commandID)
        case .waitForPendingTarget:
            cancelSettlementTask()
        }
    }

    private func applyRenderY(_ targetY: CGFloat, commandID: UInt64) {
        restartSettlement(commandID: commandID)
        guard let liveY = syncBox.state.geometry?.offsetY,
              abs(liveY - targetY) > 0.5 else {
            return
        }
        scrollPosition.scrollTo(y: targetY)
    }

    private func restartSettlement(commandID: UInt64) {
        syncBox.settlementTask?.cancel()
        let ticket = syncBox.state.armSettlement(commandID: commandID)
        syncBox.settlementTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: Self.settlingDelayNanoseconds)
            } catch {
                return
            }
            guard let scrollSync,
                  syncBox.state.finishSettlement(
                    ticket,
                    sync: scrollSync,
                    consumer: consumerToken
                  ) else {
                return
            }
            syncBox.settlementTask = nil
        }
    }

    private func cancelSettlementTask() {
        syncBox.settlementTask?.cancel()
        syncBox.settlementTask = nil
    }

    private func finishOwnedSettlement() {
        cancelSettlementTask()
        guard let scrollSync else { return }
        syncBox.state.finishOwnedSettlement(sync: scrollSync)
    }
}

/// Applies the MarkdownUI theme once per (theme, document) instead of once per
/// `body` evaluation. `Theme` carries view-builder closures, so SwiftUI has no
/// equality for it and would treat every fresh value as a change — re-running
/// every block view (including `CodeBlockView`, which calls into the tree-sitter
/// highlighter) on each scroll-sync frame in Split mode. `EquatableView` lets
/// the parent re-render freely while this subtree stays put.
private struct MarkdownThemeSurface<Content: View>: View, Equatable {
    let themeID: String
    let source: String
    let documentRevision: Int?
    @Environment(ThemeManager.self) private var theme
    @ViewBuilder let content: () -> Content

    static func == (
        lhs: MarkdownThemeSurface<Content>,
        rhs: MarkdownThemeSurface<Content>
    ) -> Bool {
        lhs.themeID == rhs.themeID
            && lhs.source == rhs.source
            && lhs.documentRevision == rhs.documentRevision
    }

    var body: some View {
        content()
            .markdownTheme(treemuxMarkdownTheme)
    }

    /// Quiet Precision Markdown theme: crisp heading hierarchy, subtle inline
    /// code badges, horizontally scrollable bordered tables, GitHub Alerts,
    /// copyable code-block cards, and offline Mermaid/KaTeX blocks.
    private var treemuxMarkdownTheme: MarkdownUI.Theme {
        MarkdownUI.Theme.basic
            .text {
                ForegroundColor(theme.textPrimary)
                FontSize(14)
            }
            .code {
                FontFamilyVariant(.monospaced)
                FontSize(.em(0.88))
                BackgroundColor(theme.controlColor)
            }
            .strong {
                FontWeight(.semibold)
            }
            .link {
                ForegroundColor(theme.accentColor)
            }
            .heading1 { configuration in
                VStack(alignment: .leading, spacing: Spacing.p8) {
                    configuration.label
                        .relativeLineSpacing(.em(0.15))
                        .markdownTextStyle {
                            FontWeight(.semibold)
                            FontSize(.em(1.75))
                        }
                    Rectangle()
                        .fill(theme.hairlineColor)
                        .frame(height: 1)
                }
                .markdownMargin(top: Spacing.p24, bottom: Spacing.p16)
            }
            .heading2 { configuration in
                VStack(alignment: .leading, spacing: Spacing.p4) {
                    configuration.label
                        .relativeLineSpacing(.em(0.15))
                        .markdownTextStyle {
                            FontWeight(.semibold)
                            FontSize(.em(1.4))
                        }
                    Rectangle()
                        .fill(theme.hairlineColor)
                        .frame(height: 1)
                }
                .markdownMargin(top: Spacing.p20, bottom: Spacing.p12)
            }
            .heading3 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.15))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.18))
                    }
                    .markdownMargin(top: Spacing.p16, bottom: Spacing.p8)
            }
            .heading4 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.15))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(1.05))
                    }
                    .markdownMargin(top: Spacing.p16, bottom: Spacing.p8)
            }
            .heading5 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.15))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(0.95))
                    }
                    .markdownMargin(top: Spacing.p12, bottom: Spacing.p4)
            }
            .heading6 { configuration in
                configuration.label
                    .relativeLineSpacing(.em(0.15))
                    .markdownTextStyle {
                        FontWeight(.semibold)
                        FontSize(.em(0.9))
                        ForegroundColor(theme.textSecondary)
                    }
                    .markdownMargin(top: Spacing.p12, bottom: Spacing.p4)
            }
            .paragraph { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.28))
                    .markdownMargin(top: 0, bottom: Spacing.p12)
            }
            .listItem { configuration in
                configuration.label
                    .markdownMargin(top: Spacing.p4)
            }
            .taskListMarker { configuration in
                Image(systemName: configuration.isCompleted ? "checkmark.square.fill" : "square")
                    .font(DesignFonts.glyph(13))
                    .foregroundStyle(configuration.isCompleted ? theme.accentColor : theme.textMuted)
                    .relativeFrame(minWidth: .em(1.5), alignment: .trailing)
            }
            .codeBlock { configuration in
                MarkdownCodeBlockCard(configuration: configuration)
                    .markdownMargin(top: Spacing.p12, bottom: Spacing.p16)
            }
            .blockquote { configuration in
                MarkdownBlockquoteCard(configuration: configuration)
                    .markdownMargin(top: Spacing.p8, bottom: Spacing.p12)
            }
            .table { configuration in
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .markdownTableBorderStyle(.init(color: theme.hairlineColor))
                    .markdownTableBackgroundStyle(
                        .alternatingRows(theme.paneBackground, theme.raisedColor)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                            .strokeBorder(theme.hairlineColor, lineWidth: 1)
                    )
                    .markdownMargin(top: Spacing.p8, bottom: Spacing.p16)
            }
            .tableCell { configuration in
                configuration.label
                    .markdownTextStyle {
                        if configuration.row == 0 {
                            FontWeight(.semibold)
                        }
                        BackgroundColor(nil)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, Spacing.p8)
                    .padding(.horizontal, Spacing.p12)
                    .relativeLineSpacing(.em(0.2))
            }
            .thematicBreak {
                Rectangle()
                    .fill(theme.hairlineColor)
                    .frame(height: 1)
                    .markdownMargin(top: Spacing.p16, bottom: Spacing.p16)
            }
    }
}

/// Code block card with language badge + one-click copy, or delegates `mermaid`
/// and `math`/`latex`/`tex` blocks to `MarkdownWebBlockView`.
private struct MarkdownCodeBlockCard: View {
    let configuration: CodeBlockConfiguration
    @Environment(ThemeManager.self) private var theme
    @State private var copied = false

    private var normalizedLanguage: String {
        (configuration.language ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map { String($0).lowercased() } ?? ""
    }

    var body: some View {
        switch normalizedLanguage {
        case "mermaid":
            MarkdownWebBlockView(kind: .mermaid, source: configuration.content)
        case "math", "latex", "tex":
            MarkdownWebBlockView(kind: .math, source: configuration.content)
        default:
            codeCard
        }
    }

    private var codeCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.p8) {
                Text(normalizedLanguage.isEmpty ? "text" : normalizedLanguage)
                    .font(DesignFonts.dataMicro)
                    .foregroundStyle(theme.textSecondary)
                Spacer(minLength: 0)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(configuration.content, forType: .string)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(1500))
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied ? theme.successColor : theme.textSecondary)
                }
                .buttonStyle(.iconSmall)
                .help(LocalizedStringKey("Copy Code"))
            }
            .padding(.horizontal, Spacing.p12)
            .padding(.vertical, Spacing.p4)
            .background(theme.raisedColor)
            .hairline(.bottom)

            ScrollView(.horizontal, showsIndicators: false) {
                configuration.label
                    .fixedSize(horizontal: false, vertical: true)
                    .relativeLineSpacing(.em(0.2))
                    .padding(Spacing.p12)
            }
        }
        .background(
            theme.raisedColor,
            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(theme.hairlineColor, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}

/// Renders standard blockquotes as a clean leading-bar quote, and upgrades
/// GitHub Alerts (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`)
/// into semantic callout cards.
private struct MarkdownBlockquoteCard: View {
    let configuration: BlockConfiguration
    @Environment(ThemeManager.self) private var theme

    var body: some View {
        if let alert = MarkdownDocumentPreprocessor.parseGitHubAlert(
            fromBlockquoteMarkdown: configuration.content.renderMarkdown()
        ) {
            alertCard(kind: alert.kind, bodyMarkdown: alert.bodyMarkdown)
        } else {
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                    .fill(theme.borderStrongColor)
                    .frame(width: 3)
                configuration.label
                    .markdownTextStyle {
                        ForegroundColor(theme.textSecondary)
                    }
                    .padding(.leading, Spacing.p12)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func alertCard(kind: MarkdownAlertKind, bodyMarkdown: String) -> some View {
        let tint = alertTint(for: kind)
        let container = alertContainer(for: kind)
        return VStack(alignment: .leading, spacing: Spacing.p8) {
            HStack(spacing: Spacing.p8) {
                Image(systemName: kind.symbolName)
                    .font(DesignFonts.glyph(13, weight: .semibold))
                    .foregroundStyle(tint)
                Text(LocalizedStringKey(kind.titleKey))
                    .font(DesignFonts.callout.weight(.semibold))
                    .foregroundStyle(tint)
            }
            if !bodyMarkdown.isEmpty {
                Markdown(bodyMarkdown)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Spacing.p12)
        .padding(.horizontal, Spacing.p12)
        .background(
            container,
            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        )
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(tint)
                .frame(width: 3)
        }
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(theme.hairlineColor, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }

    private func alertTint(for kind: MarkdownAlertKind) -> Color {
        switch kind {
        case .note, .important: return theme.accentColor
        case .tip: return theme.successColor
        case .warning: return theme.warningColor
        case .caution: return theme.dangerColor
        }
    }

    private func alertContainer(for kind: MarkdownAlertKind) -> Color {
        switch kind {
        case .note, .important: return theme.accentContainerColor
        case .tip: return theme.successContainerColor
        case .warning: return theme.warningContainerColor
        case .caution: return theme.dangerContainerColor
        }
    }
}

/// Collapsible YAML frontmatter card rendered at the top of a Markdown preview.
private struct MarkdownFrontmatterCard: View {
    let entries: [MarkdownFrontmatterEntry]
    @Environment(ThemeManager.self) private var theme
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: Spacing.p8) {
                    Image(systemName: "chevron.right")
                        .font(DesignFonts.glyph(10, weight: .semibold))
                        .foregroundStyle(theme.textMuted)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(LocalizedStringKey("Frontmatter"))
                        .font(DesignFonts.caption.weight(.medium))
                        .foregroundStyle(theme.textSecondary)
                    Text("\(entries.count)")
                        .font(DesignFonts.dataMicro)
                        .monospacedDigit()
                        .foregroundStyle(theme.textMuted)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Spacing.p12)
                .padding(.vertical, Spacing.p8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: Spacing.p4) {
                    ForEach(entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: Spacing.p12) {
                            Text(entry.key)
                                .font(DesignFonts.dataMeta)
                                .foregroundStyle(theme.textSecondary)
                                .frame(minWidth: 96, alignment: .leading)
                            Text(entry.value)
                                .font(DesignFonts.dataRow)
                                .foregroundStyle(theme.textPrimary)
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, Spacing.p12)
                .padding(.vertical, Spacing.p8)
                .hairline(.top)
            }
        }
        .background(
            theme.raisedColor,
            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(theme.hairlineColor, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
    }
}

struct RenderScrollGeometry: Equatable {
    let offsetY: CGFloat
    let contentHeight: CGFloat
    let viewportHeight: CGFloat

    var isUsable: Bool {
        offsetY.isFinite
            && contentHeight.isFinite
            && contentHeight >= 0
            && viewportHeight.isFinite
            && viewportHeight > 0
    }

    var maxY: CGFloat {
        guard isUsable else { return 0 }
        return max(0, contentHeight - viewportHeight)
    }
}
