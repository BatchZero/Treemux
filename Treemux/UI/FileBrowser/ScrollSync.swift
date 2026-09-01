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
        let baseLine = CGFloat(max(0, logicalLine))
        guard viewportY.isFinite,
              lineY.isFinite,
              lineHeight.isFinite,
              lineHeight > 0 else {
            return baseLine
        }

        let progress = (viewportY - lineY) / lineHeight
        guard progress.isFinite else { return baseLine }
        let nextLine = logicalLine < Int.max ? CGFloat(logicalLine + 1).nextDown : baseLine
        return min(baseLine + min(max(progress, 0), CGFloat(1).nextDown), nextLine)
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
        return targetY.isFinite ? max(0, targetY) : lineY
    }
}

/// Temporary migration bridge for percentage callers owned by Task 6.
@available(*, deprecated, message: "Use semantic MarkdownScrollLocation values instead.")
enum ScrollSyncMetrics {
    static func fraction(offsetY: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let scrollableHeight = contentHeight - viewportHeight
        guard scrollableHeight > 0 else { return 0 }
        return min(max(offsetY / scrollableHeight, 0), 1)
    }

    static func offsetY(fraction: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let scrollableHeight = max(0, contentHeight - viewportHeight)
        return clampedFraction(fraction) * scrollableHeight
    }

    private static func clampedFraction(_ fraction: CGFloat) -> CGFloat {
        if fraction.isNaN || fraction == -.infinity {
            return 0
        }
        if fraction == .infinity {
            return 1
        }
        return min(max(fraction, 0), 1)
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

    private(set) var lineCount: Int
    private(set) var documentRevision = 0
    private(set) var latestCommand: MarkdownScrollCommand?
    private(set) var sourceRevision = 0
    private(set) var renderRevision = 0
    private(set) var interactionDriver: Driver = .none

    private var nextCommandID: UInt64? = 1
    private var sourcePendingApplicationID: UInt64?
    private var renderPendingApplicationID: UInt64?

    init(lineCount: Int = 0) {
        self.lineCount = max(0, lineCount)
    }

    /// Temporary migration projection for Task 6's percentage callers.
    @available(*, deprecated, message: "Observe latestCommand instead.")
    var fraction: CGFloat {
        guard let latestCommand, lineCount > 0 else { return 0 }
        return latestCommand.location.sourceLine / CGFloat(lineCount)
    }

    /// Temporary migration projection for Task 6's percentage callers.
    @available(*, deprecated, message: "Observe latestCommand instead.")
    var driver: Driver {
        latestCommand?.origin ?? .none
    }

    func beginInteraction(_ driver: Driver) {
        guard driver != .none else { return }
        setPendingApplicationID(nil, for: driver)
        interactionDriver = driver
    }

    func endInteraction(_ driver: Driver) {
        guard interactionDriver == driver else { return }
        interactionDriver = .none
    }

    func publish(sourceLine: CGFloat, from driver: Driver) -> MarkdownScrollCommand? {
        guard driver != .none,
              interactionDriver == .none || interactionDriver == driver,
              !isApplying(to: driver) else {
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

    /// Temporary migration bridge for Task 6. It delegates to semantic publication.
    @available(*, deprecated, message: "Publish sourceLine values instead.")
    func publish(fraction: CGFloat, from driver: Driver) {
        let sourceLine = clampedFraction(fraction) * CGFloat(lineCount)
        _ = publish(sourceLine: sourceLine, from: driver)
    }

    /// Temporary migration bridge for Task 6. Semantic commands complete per target.
    @available(*, deprecated, message: "Finish an application with commandID and target instead.")
    func finish(_ driver: Driver) {}

    @discardableResult
    func beginApplying(_ command: MarkdownScrollCommand, to target: Driver) -> Bool {
        guard target != .none,
              command.origin != .none,
              command.location.documentRevision == documentRevision,
              latestCommand == command else {
            return false
        }

        setPendingApplicationID(command.id, for: target)
        return true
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

    private func clampedSourceLine(_ sourceLine: CGFloat) -> CGFloat {
        if sourceLine.isNaN || sourceLine == -.infinity {
            return 0
        }
        if sourceLine == .infinity {
            return CGFloat(lineCount)
        }
        return min(max(sourceLine, 0), CGFloat(lineCount))
    }

    private func clampedFraction(_ fraction: CGFloat) -> CGFloat {
        if fraction.isNaN || fraction == -.infinity {
            return 0
        }
        if fraction == .infinity {
            return 1
        }
        return min(max(fraction, 0), 1)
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
    private var interactionStartObserver: NSObjectProtocol?
    private var interactionEndObserver: NSObjectProtocol?
    private var pendingCommand: MarkdownScrollCommand?
    private var settlingCommandID: UInt64?
    private var settlingWorkItem: DispatchWorkItem?

    init(sync: ScrollSync) {
        self.sync = sync
    }

    deinit {
        tearDown()
    }

    func prepareCoordinator(controller: TextViewController) {
        textView = controller.textView
        scrollView = controller.scrollView
        applyPendingCommandIfPossible()
    }

    func controllerDidAppear(controller: TextViewController) {
        textView = controller.textView
        scrollView = controller.scrollView
        installObservers(on: controller.scrollView)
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
              sync.latestCommand == command else {
            return
        }

        pendingCommand = command
        applyPendingCommandIfPossible()
    }

    private func applyPendingCommandIfPossible() {
        guard let command = pendingCommand else { return }
        guard command.origin == .render,
              command.location.documentRevision == sync.documentRevision,
              sync.latestCommand == command else {
            pendingCommand = nil
            return
        }
        guard let textView,
              let layoutManager = textView.layoutManager,
              let scrollView,
              let line = layoutManager.textLineForIndex(Int(floor(command.location.sourceLine))) else {
            return
        }

        let clipView = scrollView.contentView
        let contentHeight = scrollView.documentView?.frame.height ?? 0
        let maximumY = contentHeight.isFinite
            ? max(0, contentHeight - clipView.bounds.height)
            : 0
        let targetY = min(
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
        guard sync.beginApplying(command, to: .source) else {
            pendingCommand = nil
            return
        }

        pendingCommand = nil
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
        cancelSettling()
        pendingCommand = nil
        removeObservers()
        sync.endInteraction(.source)
    }

    private func removeObservers() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let interactionStartObserver {
            NotificationCenter.default.removeObserver(interactionStartObserver)
        }
        if let interactionEndObserver {
            NotificationCenter.default.removeObserver(interactionEndObserver)
        }
        observer = nil
        interactionStartObserver = nil
        interactionEndObserver = nil
    }

    private func sourceDidScroll() {
        applyPendingCommandIfPossible()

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
        cancelSettling()
        pendingCommand = nil
        sync.beginInteraction(.source)
    }

    private func restartSettling(commandID: UInt64) {
        cancelSettling()
        settlingCommandID = commandID

        let workItem = DispatchWorkItem { [weak self] in
            guard let self, self.settlingCommandID == commandID else { return }
            self.sync.finishApplying(commandID: commandID, in: .source)
            self.settlingWorkItem = nil
            self.settlingCommandID = nil
        }
        settlingWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settlingDelay, execute: workItem)
    }

    private func cancelSettling() {
        settlingWorkItem?.cancel()
        settlingWorkItem = nil
        settlingCommandID = nil
    }
}
