//
//  ScrollSync.swift
//  Treemux
//

import AppKit
import CodeEditSourceEditor
import CodeEditTextView
import Observation

/// Returns a successor only when incrementing preserves monotonic counter values.
internal func checkedIncrement<T: FixedWidthInteger>(_ value: T) -> T? {
    let result = value.addingReportingOverflow(1)
    return result.overflow ? nil : result.partialValue
}

/// Pure conversions between CodeEdit's laid-out line measurements and the
/// shared fractional Markdown source-line coordinate.
enum SourceScrollLocationMetrics {
    static func sourceLine(
        logicalLine: Int,
        viewportY: CGFloat,
        lineY: CGFloat,
        lineHeight: CGFloat
    ) -> CGFloat {
        let clampedLogicalLine = max(0, logicalLine)
        let baseLine = CGFloat(clampedLogicalLine)
        guard viewportY.isFinite,
              lineY.isFinite,
              lineHeight.isFinite,
              lineHeight > 0 else {
            return baseLine
        }

        let progress = (viewportY - lineY) / lineHeight
        guard progress.isFinite else { return baseLine }
        guard clampedLogicalLine < Int.max else { return baseLine }
        let nextLine = CGFloat(clampedLogicalLine + 1)
        guard nextLine > baseLine else { return baseLine }
        let sourceLine = baseLine + min(max(progress, 0), CGFloat(1).nextDown)
        return sourceLine.isFinite ? max(baseLine, min(sourceLine, nextLine.nextDown)) : baseLine
    }

    static func targetY(sourceLine: CGFloat, lineY: CGFloat, lineHeight: CGFloat) -> CGFloat {
        guard lineY.isFinite, lineY >= 0 else {
            return 0
        }
        guard sourceLine.isFinite,
              sourceLine >= 0,
              lineHeight.isFinite,
              lineHeight > 0 else {
            return lineY
        }

        let fraction = sourceLine.truncatingRemainder(dividingBy: 1)
        let targetY = lineY + fraction * lineHeight
        guard targetY.isFinite else { return lineY }
        let nextLineY = lineY + lineHeight
        guard nextLineY.isFinite, nextLineY > lineY else { return lineY }
        return min(max(lineY, targetY), nextLineY.nextDown)
    }
}

/// Resolves the shared source-line coordinate to a valid CodeEdit line index.
enum SourceLineIndexResolver {
    static func index(sourceLine: CGFloat, lineCount: Int) -> Int? {
        guard lineCount > 0, sourceLine.isFinite else { return nil }

        let normalizedSourceLine = max(0, sourceLine)
        let endSentinel = CGFloat(lineCount)
        guard normalizedSourceLine < endSentinel else { return lineCount - 1 }

        let lastLine = lineCount - 1
        guard normalizedSourceLine < CGFloat(lastLine) else { return lastLine }

        let flooredSourceLine = floor(normalizedSourceLine)
        guard flooredSourceLine.isFinite, flooredSourceLine >= 0 else { return nil }
        return Int(flooredSourceLine)
    }

    static func isEndSentinel(sourceLine: CGFloat, lineCount: Int) -> Bool {
        lineCount > 0 && sourceLine.isFinite && sourceLine >= CGFloat(lineCount)
    }
}

/// Keeps only the newest render command while source layout is unavailable.
struct SourceScrollPendingCommandState {
    private(set) var pendingCommand: MarkdownScrollCommand?

    mutating func replace(with command: MarkdownScrollCommand) {
        pendingCommand = command
    }

    mutating func consumeIfReady(_ isReady: Bool) -> MarkdownScrollCommand? {
        guard isReady else { return nil }
        defer { pendingCommand = nil }
        return pendingCommand
    }

    mutating func clear() {
        pendingCommand = nil
    }
}

struct SourceScrollSettlementTicket: Equatable {
    let commandID: UInt64
    fileprivate let token: UUID
}

/// Owns one source-target settlement deadline at a time.
struct SourceScrollSettlementState {
    private(set) var ownedCommandID: UInt64?
    private var currentToken: UUID?

    mutating func arm(commandID: UInt64) -> SourceScrollSettlementTicket {
        let token = UUID()
        ownedCommandID = commandID
        currentToken = token
        return SourceScrollSettlementTicket(commandID: commandID, token: token)
    }

    mutating func finishIfCurrent(_ ticket: SourceScrollSettlementTicket) -> UInt64? {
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

struct MarkdownScrollLocation: Equatable {
    let sourceLine: CGFloat
    let documentRevision: Int
}

struct MarkdownScrollCommand: Equatable {
    let id: UInt64
    let origin: ScrollSync.Driver
    let location: MarkdownScrollLocation
}

/// Shared semantic scroll transactions for a split Markdown document viewer.
@Observable final class ScrollSync {
    enum Driver: Equatable {
        case none
        case source
        case render
    }

    struct DeliveryReservationState {
        private var sourceCommandID: UInt64?
        private var renderCommandID: UInt64?

        func commandID(for target: Driver) -> UInt64? {
            switch target {
            case .source:
                sourceCommandID
            case .render:
                renderCommandID
            case .none:
                nil
            }
        }

        mutating func reserve(commandID: UInt64, for target: Driver) {
            setCommandID(commandID, for: target)
        }

        @discardableResult
        mutating func consume(commandID: UInt64, in target: Driver) -> Bool {
            clear(commandID: commandID, in: target)
        }

        @discardableResult
        mutating func cancel(commandID: UInt64, in target: Driver) -> Bool {
            clear(commandID: commandID, in: target)
        }

        mutating func cancelAll(in target: Driver) {
            setCommandID(nil, for: target)
        }

        mutating func clearAll() {
            sourceCommandID = nil
            renderCommandID = nil
        }

        private mutating func clear(commandID: UInt64, in target: Driver) -> Bool {
            guard self.commandID(for: target) == commandID else { return false }
            setCommandID(nil, for: target)
            return true
        }

        private mutating func setCommandID(_ commandID: UInt64?, for target: Driver) {
            switch target {
            case .source:
                sourceCommandID = commandID
            case .render:
                renderCommandID = commandID
            case .none:
                break
            }
        }
    }

    private(set) var lineCount: Int
    private(set) var documentRevision = 0
    private(set) var latestCommand: MarkdownScrollCommand?
    private(set) var sourceRevision = 0
    private(set) var renderRevision = 0
    private(set) var interactionDriver: Driver = .none

    private var nextCommandID: UInt64? = 1
    private var sourcePendingApplicationID: UInt64?
    private var renderPendingApplicationID: UInt64?
    private var deliveryReservations = DeliveryReservationState()

    init(lineCount: Int = 0) {
        self.lineCount = max(0, lineCount)
    }

    func beginInteraction(_ driver: Driver) {
        guard driver != .none else { return }
        setPendingApplicationID(nil, for: driver)
        deliveryReservations.cancelAll(in: driver)
        interactionDriver = driver
    }

    func endInteraction(_ driver: Driver) {
        guard interactionDriver == driver else { return }
        interactionDriver = .none
    }

    func publish(sourceLine: CGFloat, from driver: Driver) -> MarkdownScrollCommand? {
        guard driver != .none,
              interactionDriver == .none || interactionDriver == driver,
              !isApplying(to: driver),
              deliveryReservationID(for: driver) == nil else {
            return nil
        }

        let command = MarkdownScrollCommand(
            id: allocateCommandID(),
            origin: driver,
            location: MarkdownScrollLocation(
                sourceLine: clampedSourceLine(sourceLine),
                documentRevision: documentRevision
            )
        )
        latestCommand = command
        deliveryReservations.reserve(
            commandID: command.id,
            for: deliveryTarget(for: driver)
        )

        switch driver {
        case .source:
            guard let nextSourceRevision = checkedIncrement(sourceRevision) else {
                preconditionFailure("Markdown source observation revisions are exhausted.")
            }
            sourceRevision = nextSourceRevision
        case .render:
            guard let nextRenderRevision = checkedIncrement(renderRevision) else {
                preconditionFailure("Markdown render observation revisions are exhausted.")
            }
            renderRevision = nextRenderRevision
        case .none:
            break
        }

        return command
    }

    @discardableResult
    func beginApplying(_ command: MarkdownScrollCommand, to target: Driver) -> Bool {
        guard target != .none,
              command.origin != .none,
              command.location.documentRevision == documentRevision,
              latestCommand == command,
              deliveryReservations.consume(commandID: command.id, in: target) else {
            return false
        }

        setPendingApplicationID(command.id, for: target)
        return true
    }

    func deliveryReservationID(for target: Driver) -> UInt64? {
        deliveryReservations.commandID(for: target)
    }

    func reservedCommand(for target: Driver) -> MarkdownScrollCommand? {
        guard let command = latestCommand,
              deliveryReservationID(for: target) == command.id,
              deliveryTarget(for: command.origin) == target else {
            return nil
        }
        return command
    }

    @discardableResult
    func cancelDeliveryReservation(commandID: UInt64, in target: Driver) -> Bool {
        deliveryReservations.cancel(commandID: commandID, in: target)
    }

    @discardableResult
    func cancelCurrentDeliveryReservation(in target: Driver) -> UInt64? {
        guard let commandID = deliveryReservations.commandID(for: target),
              deliveryReservations.cancel(commandID: commandID, in: target) else {
            return nil
        }
        return commandID
    }

    func finishApplying(commandID: UInt64, in target: Driver) {
        guard pendingApplicationID(for: target) == commandID else { return }
        setPendingApplicationID(nil, for: target)
    }

    /// Records a geometry-only semantic reapplication without publishing it.
    func beginLayoutApplication(to target: Driver) -> UInt64 {
        guard target != .none else { return 0 }
        let commandID = allocateCommandID()
        setPendingApplicationID(commandID, for: target)
        return commandID
    }

    func isApplying(to target: Driver) -> Bool {
        pendingApplicationID(for: target) != nil
    }

    func pendingApplicationID(for target: Driver) -> UInt64? {
        switch target {
        case .source:
            sourcePendingApplicationID
        case .render:
            renderPendingApplicationID
        case .none:
            nil
        }
    }

    func updateDocument(lineCount: Int) {
        self.lineCount = max(0, lineCount)
        guard let nextDocumentRevision = checkedIncrement(documentRevision) else {
            preconditionFailure("Markdown document revisions are exhausted.")
        }
        documentRevision = nextDocumentRevision
        latestCommand = nil
        interactionDriver = .none
        sourcePendingApplicationID = nil
        renderPendingApplicationID = nil
        deliveryReservations.clearAll()
    }

    private func allocateCommandID() -> UInt64 {
        guard let commandID = nextCommandID else {
            preconditionFailure("Markdown scroll command IDs are exhausted.")
        }
        nextCommandID = checkedIncrement(commandID)
        return commandID
    }

    private func setPendingApplicationID(_ commandID: UInt64?, for target: Driver) {
        switch target {
        case .source:
            sourcePendingApplicationID = commandID
        case .render:
            renderPendingApplicationID = commandID
        case .none:
            break
        }
    }

    private func deliveryTarget(for origin: Driver) -> Driver {
        switch origin {
        case .source:
            .render
        case .render:
            .source
        case .none:
            .none
        }
    }

    private func clampedSourceLine(_ sourceLine: CGFloat) -> CGFloat {
        if sourceLine.isNaN || sourceLine == -.infinity {
            return 0
        }
        if sourceLine == .infinity {
            return CGFloat(lineCount)
        }
        return min(max(sourceLine, 0), CGFloat(lineCount))
    }

}

/// Editor-side bridge between CodeEditSourceEditor's AppKit scroll view and
/// the shared semantic scroll transaction state.
final class ScrollSyncCoordinator: TextViewCoordinator {
    private static let settlingDelay: DispatchTimeInterval = .milliseconds(200)

    private let sync: ScrollSync
    private weak var textView: TextView?
    private weak var scrollView: NSScrollView?
    private var observer: NSObjectProtocol?
    private var layoutObserver: NSObjectProtocol?
    private var interactionStartObserver: NSObjectProtocol?
    private var interactionEndObserver: NSObjectProtocol?
    private var pendingCommandState = SourceScrollPendingCommandState()
    private var settlementState = SourceScrollSettlementState()
    private var settlingWorkItem: DispatchWorkItem?
    private var appliedRenderCommandID: UInt64?

    init(sync: ScrollSync) {
        self.sync = sync
    }

    deinit {
        tearDown()
    }

    func prepareCoordinator(controller: TextViewController) {
        textView = controller.textView
        scrollView = controller.scrollView
        pullReservedRenderCommand()
        applyPendingCommandIfPossible()
    }

    func controllerDidAppear(controller: TextViewController) {
        textView = controller.textView
        scrollView = controller.scrollView
        installObservers(on: controller.scrollView)
        pullReservedRenderCommand()
        applyPendingCommandIfPossible()
    }

    func controllerDidDisappear(controller: TextViewController) {
        tearDown()
    }

    func destroy() {
        tearDown()
        textView = nil
        scrollView = nil
    }

    func apply(_ command: MarkdownScrollCommand) {
        guard command.origin == .render,
              command.location.documentRevision == sync.documentRevision,
              sync.latestCommand == command,
              sync.reservedCommand(for: .source) == command,
              appliedRenderCommandID != command.id else {
            return
        }

        pendingCommandState.replace(with: command)
        applyPendingCommandIfPossible()
    }

    private func applyPendingCommandIfPossible() {
        guard let command = pendingCommandState.pendingCommand else { return }
        guard command.origin == .render,
              command.location.documentRevision == sync.documentRevision,
              sync.latestCommand == command else {
            pendingCommandState.clear()
            return
        }
        guard let lineIndex = SourceLineIndexResolver.index(
            sourceLine: command.location.sourceLine,
            lineCount: sync.lineCount
        ) else {
            pendingCommandState.clear()
            return
        }
        guard let textView,
              let layoutManager = textView.layoutManager,
              let scrollView,
              let line = layoutManager.textLineForIndex(lineIndex) else {
            return
        }

        let clipView = scrollView.contentView
        let contentHeight = scrollView.documentView?.frame.height ?? 0
        let maximumY = contentHeight.isFinite
            ? max(0, contentHeight - clipView.bounds.height)
            : 0
        let targetY: CGFloat
        if SourceLineIndexResolver.isEndSentinel(
            sourceLine: command.location.sourceLine,
            lineCount: sync.lineCount
        ) {
            targetY = maximumY
        } else {
            targetY = min(
                max(
                    SourceScrollLocationMetrics.targetY(
                        sourceLine: command.location.sourceLine,
                        lineY: line.yPos,
                        lineHeight: line.height
                    ),
                    0
                ),
                maximumY
            )
        }
        guard sync.beginApplying(command, to: .source) else {
            pendingCommandState.clear()
            return
        }

        _ = pendingCommandState.consumeIfReady(true)
        appliedRenderCommandID = command.id
        restartSettling(commandID: command.id)

        guard abs(clipView.bounds.origin.y - targetY) > 0.5 else { return }

        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
    }

    private func installObservers(on scrollView: NSScrollView) {
        removeObservers()
        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: .main
        ) { [weak self] _ in
            self?.sourceDidScroll()
        }
        if let textView {
            textView.postsFrameChangedNotifications = true
            layoutObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: textView,
                queue: .main
            ) { [weak self] _ in
                self?.retryReservedRenderCommand()
            }
        }
        interactionStartObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            self?.sourceInteractionDidStart()
        }
        interactionEndObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            self?.sync.endInteraction(.source)
        }
    }

    private func tearDown() {
        finishOwnedSettlement()
        sync.cancelCurrentDeliveryReservation(in: .source)
        pendingCommandState.clear()
        removeObservers()
        sync.endInteraction(.source)
    }

    private func removeObservers() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let layoutObserver {
            NotificationCenter.default.removeObserver(layoutObserver)
        }
        if let interactionStartObserver {
            NotificationCenter.default.removeObserver(interactionStartObserver)
        }
        if let interactionEndObserver {
            NotificationCenter.default.removeObserver(interactionEndObserver)
        }
        observer = nil
        layoutObserver = nil
        interactionStartObserver = nil
        interactionEndObserver = nil
    }

    private func sourceDidScroll() {
        pullReservedRenderCommand()
        applyPendingCommandIfPossible()

        guard pendingCommandState.pendingCommand == nil,
              sync.deliveryReservationID(for: .source) == nil else {
            return
        }

        guard !sync.isApplying(to: .source),
              let textView,
              let layoutManager = textView.layoutManager,
              let scrollView,
              let line = layoutManager.textLineForPosition(scrollView.contentView.bounds.minY) else {
            if sync.isApplying(to: .source), let commandID = sync.pendingApplicationID(for: .source) {
                restartSettling(commandID: commandID)
            }
            return
        }

        _ = sync.publish(
            sourceLine: SourceScrollLocationMetrics.sourceLine(
                logicalLine: line.index,
                viewportY: scrollView.contentView.bounds.minY,
                lineY: line.yPos,
                lineHeight: line.height
            ),
            from: .source
        )
    }

    private func sourceInteractionDidStart() {
        invalidateSettling()
        pendingCommandState.clear()
        sync.beginInteraction(.source)
    }

    private func pullReservedRenderCommand() {
        guard let command = sync.reservedCommand(for: .source),
              command.id != appliedRenderCommandID,
              pendingCommandState.pendingCommand != command else {
            return
        }
        pendingCommandState.replace(with: command)
    }

    private func retryReservedRenderCommand() {
        pullReservedRenderCommand()
        applyPendingCommandIfPossible()
    }

    private func restartSettling(commandID: UInt64) {
        settlingWorkItem?.cancel()
        let ticket = settlementState.arm(commandID: commandID)

        let workItem = DispatchWorkItem { [weak self] in
            guard let self,
                  let settledCommandID = self.settlementState.finishIfCurrent(ticket) else {
                return
            }
            self.sync.finishApplying(commandID: settledCommandID, in: .source)
            self.settlingWorkItem = nil
        }
        settlingWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settlingDelay, execute: workItem)
    }

    private func invalidateSettling() {
        settlingWorkItem?.cancel()
        settlingWorkItem = nil
        settlementState.clear()
    }

    private func finishOwnedSettlement() {
        settlingWorkItem?.cancel()
        settlingWorkItem = nil
        guard let commandID = settlementState.takeForTeardown() else { return }
        sync.finishApplying(commandID: commandID, in: .source)
    }
}
