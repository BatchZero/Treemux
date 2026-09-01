import SwiftUI
import MarkdownUI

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

/// Owns the revision-scoped render map independently from scroll transactions.
struct MarkdownRenderSyncState {
    private(set) var map: MarkdownRenderSourceMap?
    private(set) var documentRevision: Int
    private(set) var layoutGeneration = 0
    private(set) var liveY: CGFloat = 0
    private(set) var preservedSourceLine: CGFloat?

    private var positions: [MarkdownSourcePosition] = []
    private var consumedSourceCommandID: UInt64?

    init(documentRevision: Int) {
        self.documentRevision = documentRevision
    }

    mutating func updateLiveY(_ y: CGFloat) {
        liveY = y.isFinite ? max(0, y) : 0
    }

    func sourceLine(forDocumentRevision revision: Int) -> CGFloat? {
        guard revision == documentRevision, let map, map.isUsable else { return nil }
        return map.sourceLine(forRenderY: liveY)
    }

    func sourceLine(
        for command: MarkdownScrollCommand,
        currentDocumentRevision: Int
    ) -> CGFloat? {
        guard command.origin == .source,
              command.location.documentRevision == currentDocumentRevision,
              currentDocumentRevision == documentRevision,
              command.id != consumedSourceCommandID,
              map?.isUsable == true else {
            return nil
        }
        return command.location.sourceLine
    }

    mutating func markSourceCommandConsumed(_ commandID: UInt64, sourceLine: CGFloat? = nil) {
        consumedSourceCommandID = commandID
        if let sourceLine, sourceLine.isFinite {
            preservedSourceLine = max(0, sourceLine)
        }
    }

    /// Replaces geometry only when it belongs to the current document. The
    /// returned line was captured through the old usable map before replacement.
    mutating func replaceMap(
        _ candidate: MarkdownRenderSourceMap,
        positions candidatePositions: [MarkdownSourcePosition],
        documentRevision candidateRevision: Int,
        captureLiveLocation: Bool = true
    ) -> CGFloat? {
        guard candidateRevision == documentRevision else { return nil }
        guard candidate != map || candidatePositions != positions else { return nil }

        if captureLiveLocation,
           let liveSourceLine = sourceLine(forDocumentRevision: documentRevision) {
            preservedSourceLine = liveSourceLine
        }

        map = candidate
        positions = candidatePositions
        advanceLayoutGeneration()

        guard candidate.isUsable else { return nil }
        return preservedSourceLine
    }

    mutating func resetDocument(documentRevision newRevision: Int) {
        guard newRevision != documentRevision else { return }
        if let liveSourceLine = sourceLine(forDocumentRevision: documentRevision) {
            preservedSourceLine = liveSourceLine
        }
        documentRevision = newRevision
        map = nil
        positions = []
        liveY = 0
        consumedSourceCommandID = nil
        advanceLayoutGeneration()
    }

    private mutating func advanceLayoutGeneration() {
        guard let nextGeneration = checkedIncrement(layoutGeneration) else {
            preconditionFailure("Markdown render layout generations are exhausted.")
        }
        layoutGeneration = nextGeneration
    }
}

struct RenderScrollSettlementTicket: Equatable {
    let commandID: UInt64
    fileprivate let token: UUID
}

/// Prevents an older timer from settling a re-armed render transaction.
struct RenderScrollSettlementState {
    private(set) var ownedCommandID: UInt64?
    private var currentToken: UUID?

    mutating func arm(commandID: UInt64) -> RenderScrollSettlementTicket {
        let ticket = RenderScrollSettlementTicket(commandID: commandID, token: UUID())
        ownedCommandID = commandID
        currentToken = ticket.token
        return ticket
    }

    mutating func finishIfCurrent(_ ticket: RenderScrollSettlementTicket) -> UInt64? {
        guard ownedCommandID == ticket.commandID, currentToken == ticket.token else { return nil }
        ownedCommandID = nil
        currentToken = nil
        return ticket.commandID
    }

    mutating func takeForTeardown() -> UInt64? {
        defer {
            ownedCommandID = nil
            currentToken = nil
        }
        return ownedCommandID
    }

    mutating func clear() {
        ownedCommandID = nil
        currentToken = nil
    }
}

/// Security-hardened markdown rendering surface (spec §6):
/// - only `data:` images render (no remote fetch),
/// - links limited to http/https/mailto and opened in the system browser,
/// - code blocks highlighted via tree-sitter.
struct RenderedMarkdownView: View {
    private static let topInset: CGFloat = 16
    private static let settlingDelayNanoseconds: UInt64 = 100_000_000

    @Environment(ThemeManager.self) private var theme
    let content: String
    let scrollSync: ScrollSync?
    @State private var scrollPosition = ScrollPosition()
    @State private var renderMaxY: CGFloat = 0
    @State private var hasRenderGeometry = false
    @State private var renderSyncState: MarkdownRenderSyncState
    @State private var settlementState = RenderScrollSettlementState()
    @State private var settlementTask: Task<Void, Never>?

    init(content: String, scrollSync: ScrollSync? = nil) {
        self.content = content
        self.scrollSync = scrollSync
        _renderSyncState = State(initialValue: MarkdownRenderSyncState(
            documentRevision: scrollSync?.documentRevision ?? 0
        ))
    }

    var body: some View {
        ScrollView {
            Markdown(content)
                .markdownImageProvider(DataURIImageProvider())
                .markdownInlineImageProvider(DataURIInlineImageProvider())
                .markdownCodeSyntaxHighlighter(MarkdownCodeSyntaxHighlighter(
                    captureColors: CodeHighlightTheme.table(
                        ansi: theme.activeTheme.terminal.ansi,
                        ui: theme.activeTheme.ui),
                    font: DesignFonts.dataLayer(size: 12)))
                .markdownTextStyle {
                    ForegroundColor(theme.textPrimary)
                }
                .textSelection(.enabled)
                .padding(Self.topInset)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition($scrollPosition)
        .onPreferenceChange(MarkdownSourcePositionPreferenceKey.self) { positions in
            replaceRenderMap(with: positions)
        }
        .onScrollPhaseChange { _, newPhase in
            guard let scrollSync else { return }
            if newPhase == .interacting {
                invalidateSettlement()
                scrollSync.beginInteraction(.render)
            } else if !newPhase.isScrolling {
                scrollSync.endInteraction(.render)
            }
        }
        .onDisappear {
            finishOwnedSettlement()
            scrollSync?.endInteraction(.render)
        }
        .onScrollGeometryChange(for: RenderScrollGeometry.self) { geometry in
            RenderScrollGeometry(
                offsetY: geometry.contentOffset.y,
                contentHeight: geometry.contentSize.height,
                viewportHeight: geometry.containerSize.height
            )
        } action: { _, geometry in
            renderSyncState.updateLiveY(geometry.offsetY)
            renderMaxY = geometry.maxY
            hasRenderGeometry = true

            guard let scrollSync else { return }
            if let commandID = scrollSync.pendingApplicationID(for: .render) {
                restartSettlement(commandID: commandID)
                return
            }

            if applyLatestSourceCommandIfPossible() {
                return
            }

            guard let sourceLine = renderSyncState.sourceLine(
                forDocumentRevision: scrollSync.documentRevision
            ) else { return }
            _ = scrollSync.publish(sourceLine: sourceLine, from: .render)
        }
        .onChange(of: scrollSync?.sourceRevision) { _, _ in
            _ = applyLatestSourceCommandIfPossible()
        }
        .onChange(of: scrollSync?.documentRevision) { _, newRevision in
            guard let newRevision else { return }
            finishOwnedSettlement()
            renderSyncState.resetDocument(documentRevision: newRevision)
        }
        .background(theme.paneBackground)
        .environment(\.openURL, OpenURLAction { url in
            guard RenderedDocumentPolicy.isAllowedLinkScheme(url.scheme) else {
                return .discarded // block javascript:/file:/custom schemes
            }
            NSWorkspace.shared.open(url)
            return .handled
        })
    }

    private func replaceRenderMap(with positions: [MarkdownSourcePosition]) {
        guard let scrollSync else { return }
        if renderSyncState.documentRevision != scrollSync.documentRevision {
            finishOwnedSettlement()
            renderSyncState.resetDocument(documentRevision: scrollSync.documentRevision)
        }

        let candidate = MarkdownRenderSourceMap(
            positions: positions,
            lineCount: scrollSync.lineCount,
            topInset: Self.topInset
        )
        let captureLiveLocation = !scrollSync.isApplying(to: .render)
        let preservedLine = renderSyncState.replaceMap(
            candidate,
            positions: positions,
            documentRevision: scrollSync.documentRevision,
            captureLiveLocation: captureLiveLocation
        )

        guard candidate.isUsable,
              scrollSync.interactionDriver != .render else {
            return
        }
        if applyLatestSourceCommandIfPossible() {
            return
        }
        guard let preservedLine else { return }
        applyLayoutPreservation(sourceLine: preservedLine)
    }

    @discardableResult
    private func applyLatestSourceCommandIfPossible() -> Bool {
        guard hasRenderGeometry,
              let scrollSync,
              let command = scrollSync.latestCommand,
              let sourceLine = renderSyncState.sourceLine(
                for: command,
                currentDocumentRevision: scrollSync.documentRevision
              ),
              renderMaxY.isFinite,
              let map = renderSyncState.map,
              map.isUsable,
              scrollSync.beginApplying(command, to: .render) else {
            return false
        }

        let targetY = min(
            max(map.renderY(forSourceLine: sourceLine), 0),
            max(0, renderMaxY)
        )
        renderSyncState.markSourceCommandConsumed(command.id, sourceLine: sourceLine)
        applyRenderY(targetY, commandID: command.id)
        return true
    }

    private func applyLayoutPreservation(sourceLine: CGFloat) {
        guard let scrollSync,
              let targetY = targetY(forSourceLine: sourceLine) else {
            return
        }
        let commandID = scrollSync.beginLayoutApplication(to: .render)
        applyRenderY(targetY, commandID: commandID)
    }

    private func targetY(forSourceLine sourceLine: CGFloat) -> CGFloat? {
        guard hasRenderGeometry,
              renderMaxY.isFinite,
              let map = renderSyncState.map,
              map.isUsable else {
            return nil
        }
        return min(max(map.renderY(forSourceLine: sourceLine), 0), max(0, renderMaxY))
    }

    private func applyRenderY(_ targetY: CGFloat, commandID: UInt64) {
        restartSettlement(commandID: commandID)
        guard abs(renderSyncState.liveY - targetY) > 0.5 else { return }
        scrollPosition.scrollTo(y: targetY)
    }

    private func restartSettlement(commandID: UInt64) {
        settlementTask?.cancel()
        let ticket = settlementState.arm(commandID: commandID)
        settlementTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: Self.settlingDelayNanoseconds)
            } catch {
                return
            }
            guard let settledCommandID = settlementState.finishIfCurrent(ticket) else { return }
            scrollSync?.finishApplying(commandID: settledCommandID, in: .render)
            settlementTask = nil
        }
    }

    private func invalidateSettlement() {
        settlementTask?.cancel()
        settlementTask = nil
        settlementState.clear()
    }

    private func finishOwnedSettlement() {
        settlementTask?.cancel()
        settlementTask = nil
        guard let commandID = settlementState.takeForTeardown() else { return }
        scrollSync?.finishApplying(commandID: commandID, in: .render)
    }
}

private struct RenderScrollGeometry: Equatable {
    let offsetY: CGFloat
    let contentHeight: CGFloat
    let viewportHeight: CGFloat

    var maxY: CGFloat {
        max(0, contentHeight - viewportHeight)
    }
}
