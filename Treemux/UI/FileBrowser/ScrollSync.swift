//
//  ScrollSync.swift
//  Treemux
//

import AppKit
import CodeEditSourceEditor
import Observation

/// Pure proportional-scroll calculations shared by the AppKit and SwiftUI
/// sides of the split document viewer.
enum ScrollSyncMetrics {
    static func fraction(offsetY: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let scrollableHeight = contentHeight - viewportHeight
        guard scrollableHeight > 0 else { return 0 }
        return min(max(offsetY / scrollableHeight, 0), 1)
    }

    static func offsetY(fraction: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let scrollableHeight = max(0, contentHeight - viewportHeight)
        return min(max(fraction, 0), 1) * scrollableHeight
    }
}

/// Shared proportional scroll event for a split document viewer. Separate
/// revisions let each pane observe only updates published by the other pane.
@Observable final class ScrollSync {
    enum Driver: Equatable {
        case none
        case source
        case render
    }

    private(set) var fraction: CGFloat = 0
    private(set) var driver: Driver = .none
    /// Keeps mirrored callbacks from taking ownership during a live gesture.
    private(set) var interactionDriver: Driver = .none
    private(set) var sourceRevision = 0
    private(set) var renderRevision = 0

    func beginInteraction(_ driver: Driver) {
        guard driver != .none,
              interactionDriver == .none || interactionDriver == driver else { return }
        interactionDriver = driver
    }

    func endInteraction(_ driver: Driver) {
        guard interactionDriver == driver else { return }
        interactionDriver = .none
    }

    func publish(fraction: CGFloat, from driver: Driver) {
        guard driver != .none,
              interactionDriver == .none || interactionDriver == driver else { return }
        self.fraction = min(max(fraction, 0), 1)
        self.driver = driver
        switch driver {
        case .source:
            sourceRevision &+= 1
        case .render:
            renderRevision &+= 1
        case .none:
            break
        }
    }

    func finish(_ driver: Driver) {
        guard self.driver == driver else { return }
        self.driver = .none
    }
}

/// Editor-side bridge between CodeEditSourceEditor's AppKit scroll view and
/// the shared split-view scroll event.
final class ScrollSyncCoordinator: TextViewCoordinator {
    private let sync: ScrollSync
    private weak var scrollView: NSScrollView?
    private var observer: NSObjectProtocol?
    private var interactionStartObserver: NSObjectProtocol?
    private var interactionEndObserver: NSObjectProtocol?
    private var suppressNextPublication = false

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

    /// Applies a render-originated event without publishing the resulting
    /// AppKit bounds notification back to the render pane.
    func applyFractionFromRender() {
        guard let scrollView else { return }
        let targetY = ScrollSyncMetrics.offsetY(
            fraction: sync.fraction,
            contentHeight: scrollView.documentView?.frame.height ?? 0,
            viewportHeight: scrollView.contentView.bounds.height
        )
        guard abs(scrollView.contentView.bounds.origin.y - targetY) > 0.5 else { return }

        suppressNextPublication = true
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        DispatchQueue.main.async { [weak self] in
            self?.suppressNextPublication = false
        }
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

    private func sourceDidScroll() {
        if suppressNextPublication {
            suppressNextPublication = false
            return
        }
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
