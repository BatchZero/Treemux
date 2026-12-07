//
//  SidebarOutlineView.swift
//  Treemux

import AppKit

/// NSOutlineView subclass that forwards keyboard events, provides context menus,
/// and centralizes single-row hover tracking for `SidebarRowView`.
@MainActor
final class SidebarOutlineView: NSOutlineView {
    var activateSelection: (() -> Void)?
    var toggleExpansionForSelection: (() -> Void)?
    var menuProvider: ((Int) -> NSMenu?)?

    private weak var hoveredRowView: SidebarRowView?
    private var hoverTrackingArea: NSTrackingArea?
    private weak var observedClipView: NSClipView?
    private weak var observedWindow: NSWindow?

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: activateSelection?()    // Return / Enter
        case 49: toggleExpansionForSelection?() // Space
        default: super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        clearHover(animated: false)
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0, !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        return menuProvider?(row)
    }

    // MARK: - Centralized Hover Tracking

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .inVisibleRect, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
        syncHoverToCurrentMouseLocation(animated: false)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        updateHoveredRow(for: event, animated: true)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHoveredRow(for: event, animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearHover(animated: true)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let observedClipView {
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.boundsDidChangeNotification,
                object: observedClipView
            )
            self.observedClipView = nil
        }
        if let clipView = superview as? NSClipView {
            clipView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(scrollBoundsDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: clipView
            )
            observedClipView = clipView
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        clearHover(animated: false)
        if let observedWindow {
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didResignKeyNotification,
                object: observedWindow
            )
            NotificationCenter.default.removeObserver(
                self,
                name: NSWindow.didBecomeKeyNotification,
                object: observedWindow
            )
            self.observedWindow = nil
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        observedWindow = window
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidResignKey(_:)),
            name: NSWindow.didResignKeyNotification,
            object: window
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: window
        )
    }

    override func reloadData() {
        clearHover(animated: false)
        super.reloadData()
        syncHoverToCurrentMouseLocation(animated: false)
    }

    override func endUpdates() {
        super.endUpdates()
        syncHoverToCurrentMouseLocation(animated: false)
    }

    override func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        clearHover(animated: false)
        super.draggingSession(session, willBeginAt: screenPoint)
    }

    /// Highlights the single row at `localPoint` (in outline coordinates) and
    /// clears any previously hovered row.
    func updateHoveredRow(at localPoint: NSPoint, animated: Bool) {
        guard visibleRect.contains(localPoint) else {
            clearHover(animated: animated)
            return
        }
        let row = self.row(at: localPoint)
        guard row >= 0,
              let rowView = self.rowView(atRow: row, makeIfNecessary: false) as? SidebarRowView else {
            clearHover(animated: animated)
            return
        }
        setHoveredRowView(rowView, animated: animated)
    }

    /// Re-evaluates the hovered row against the live cursor position. Clears
    /// hover whenever the window is not key, the cursor is outside the visible
    /// outline rect, or another view (such as a scroller or overlay) occludes it.
    func syncHoverToCurrentMouseLocation(animated: Bool) {
        guard let window, window.isKeyWindow else {
            clearHover(animated: animated)
            return
        }
        let windowPoint = window.mouseLocationOutsideOfEventStream
        guard isWindowPointHitOnOutline(windowPoint) else {
            clearHover(animated: animated)
            return
        }
        let localPoint = convert(windowPoint, from: nil)
        updateHoveredRow(at: localPoint, animated: animated)
    }

    func clearHover(animated: Bool) {
        setHoveredRowView(nil, animated: animated)
    }

    func rowViewDidLeaveOutline(_ rowView: SidebarRowView) {
        if hoveredRowView === rowView {
            hoveredRowView = nil
        }
        rowView.setHovered(false, animated: false)
    }

    private func isWindowPointHitOnOutline(_ windowPoint: NSPoint) -> Bool {
        let localPoint = convert(windowPoint, from: nil)
        guard visibleRect.contains(localPoint) else { return false }
        guard let contentView = window?.contentView else { return true }
        let pointInSuperview = contentView.superview?.convert(windowPoint, from: nil) ?? windowPoint
        guard let hitView = contentView.hitTest(pointInSuperview) else { return false }
        return hitView.isDescendant(of: self)
    }

    private func updateHoveredRow(for event: NSEvent, animated: Bool) {
        let windowPoint = event.locationInWindow
        guard isWindowPointHitOnOutline(windowPoint) else {
            clearHover(animated: animated)
            return
        }
        let localPoint = convert(windowPoint, from: nil)
        updateHoveredRow(at: localPoint, animated: animated)
    }

    private func setHoveredRowView(_ newRowView: SidebarRowView?, animated: Bool) {
        guard hoveredRowView !== newRowView else { return }
        hoveredRowView?.setHovered(false, animated: animated)
        hoveredRowView = newRowView
        newRowView?.setHovered(true, animated: animated)
    }

    @objc private func scrollBoundsDidChange(_ notification: Notification) {
        syncHoverToCurrentMouseLocation(animated: false)
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        clearHover(animated: false)
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        syncHoverToCurrentMouseLocation(animated: false)
    }
}
