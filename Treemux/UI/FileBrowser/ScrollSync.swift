//
//  ScrollSync.swift
//  Treemux
//

import AppKit
import CodeEditSourceEditor
import Observation

/// Returns a successor only when incrementing preserves monotonic counter values.
internal func checkedIncrement<T: FixedWidthInteger>(_ value: T) -> T? {
    let result = value.addingReportingOverflow(1)
    return result.overflow ? nil : result.partialValue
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
    private let sync: ScrollSync
    private weak var scrollView: NSScrollView?
    private var observer: NSObjectProtocol?
    private var interactionStartObserver: NSObjectProtocol?
    private var interactionEndObserver: NSObjectProtocol?

    init(sync: ScrollSync) {
        self.sync = sync
    }

    deinit {
        removeObserver()
    }

    func prepareCoordinator(controller: TextViewController) {
        scrollView = controller.scrollView
    }

    func controllerDidAppear(controller: TextViewController) {
        scrollView = controller.scrollView
        installObservers(on: controller.scrollView)
    }

    func controllerDidDisappear(controller: TextViewController) {
        removeObserver()
    }

    func destroy() {
        removeObserver()
        scrollView = nil
    }

    /// Temporary migration bridge for Task 6's render-to-source percentage path.
    @available(*, deprecated, message: "Apply semantic MarkdownScrollCommand values instead.")
    func applyFractionFromRender() {
        guard let scrollView,
              let command = sync.latestCommand,
              command.origin == .render,
              sync.beginApplying(command, to: .source) else {
            return
        }

        let targetY = ScrollSyncMetrics.offsetY(
            fraction: sync.fraction,
            contentHeight: scrollView.documentView?.frame.height ?? 0,
            viewportHeight: scrollView.contentView.bounds.height
        )
        guard abs(scrollView.contentView.bounds.origin.y - targetY) > 0.5 else {
            sync.finishApplying(commandID: command.id, in: .source)
            return
        }

        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func installObservers(on scrollView: NSScrollView) {
        removeObserver()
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
            self?.sync.beginInteraction(.source)
        }
        interactionEndObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didEndLiveScrollNotification,
            object: scrollView,
            queue: .main
        ) { [weak self] _ in
            self?.sync.endInteraction(.source)
        }
    }

    private func removeObserver() {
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
        sync.endInteraction(.source)
    }

    /// Temporary migration bridge for Task 6's source percentage observer.
    private func sourceDidScroll() {
        guard let scrollView else { return }
        sync.publish(
            fraction: ScrollSyncMetrics.fraction(
                offsetY: scrollView.contentView.bounds.origin.y,
                contentHeight: scrollView.documentView?.frame.height ?? 0,
                viewportHeight: scrollView.contentView.bounds.height
            ),
            from: .source
        )
    }
}
