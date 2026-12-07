//
//  SplitDivider.swift
//  Treemux
//

import AppKit
import SwiftUI

/// A draggable divider between two panes in a split layout.
/// Supports both horizontal and vertical orientations with drag-to-resize and
/// double-click to reset to its balanced ratio.
struct SplitDivider: View {
    @Environment(ThemeManager.self) private var theme
    let axis: SplitAxis
    let fraction: Double
    let availableLength: CGFloat
    let onUpdate: (Double) -> Void
    var onDragEnded: (() -> Void)? = nil
    var onDoubleClick: (() -> Void)? = nil

    @State private var isHovered = false
    @State private var isDragging = false

    /// Divider strip width. `SplitNodeBranchView` reads this same constant so the
    /// layout reservation and the drawn strip can never drift apart.
    static let thickness: CGFloat = 8

    /// Hover hit-area expansion on each side of the divider strip, yielding a
    /// 16pt interactive target (8pt strip + 4pt overlapping each adjacent pane).
    static let hitAreaExpansion: CGFloat = Spacing.p4

    /// Hover handle length along the divider (the thin side is always 2pt).
    private static let handleLength: CGFloat = 28

    var body: some View {
        ZStack {
            // Invisible strip filling the reserved layout thickness. Nothing is
            // drawn at rest; the divider is only revealed on hover or while dragging.
            Rectangle()
                .fill(Color.clear)

            // Hover handle: a centered 2 × 28 capsule (thin side along the
            // divider's axis). Always rendered so only opacity fades, never scale.
            Capsule(style: .continuous)
                .fill(theme.borderStrongColor)
                .frame(
                    width: axis == .horizontal ? 2 : Self.handleLength,
                    height: axis == .vertical ? 2 : Self.handleLength
                )
                .opacity(isHovered && !isDragging ? 1 : 0)
                .animation(Motion.hoverAnimation(isHovered), value: isHovered)

            // While dragging: always-mounted 2pt accent line fading smoothly.
            Rectangle()
                .fill(theme.accentColor)
                .frame(
                    width: axis == .horizontal ? 2 : nil,
                    height: axis == .vertical ? 2 : nil
                )
                .opacity(isDragging ? 1 : 0)
                .animation(Motion.hover, value: isDragging)
        }
        .frame(
            width: axis == .horizontal ? Self.thickness : nil,
            height: axis == .vertical ? Self.thickness : nil
        )
        // Native AppKit overlay covering the 16pt interactive hit area (8pt strip
        // plus 4pt into each adjacent pane along the split axis). Using an NSView
        // with native cursor rects, tracking areas, and mouse event handling
        // guarantees immediate resize cursors on hover without fighting AppKit's
        // cursorUpdate cycle or adjacent terminal/editor views.
        .overlay {
            SplitDividerInteractionView(
                axis: axis,
                fraction: fraction,
                availableLength: availableLength,
                onHoverChanged: { hovered in
                    if isHovered != hovered {
                        isHovered = hovered
                    }
                },
                onDragStateChanged: { dragging in
                    if isDragging != dragging {
                        isDragging = dragging
                    }
                },
                onUpdate: onUpdate,
                onDragEnded: onDragEnded,
                onDoubleClick: onDoubleClick
            )
            .padding(
                axis == .horizontal ? .horizontal : .vertical,
                -Self.hitAreaExpansion
            )
        }
    }
}

/// Bridges an AppKit `SplitDividerInteractionNSView` into SwiftUI so split
/// dividers get native cursor rects, reliable hover tracking, double-click
/// reset, and flicker-free drag resizing.
struct SplitDividerInteractionView: NSViewRepresentable {
    let axis: SplitAxis
    let fraction: Double
    let availableLength: CGFloat
    let onHoverChanged: (Bool) -> Void
    let onDragStateChanged: (Bool) -> Void
    let onUpdate: (Double) -> Void
    let onDragEnded: (() -> Void)?
    let onDoubleClick: (() -> Void)?

    func makeNSView(context: Context) -> SplitDividerInteractionNSView {
        let view = SplitDividerInteractionNSView()
        applyConfiguration(to: view)
        return view
    }

    func updateNSView(_ nsView: SplitDividerInteractionNSView, context: Context) {
        applyConfiguration(to: nsView)
    }

    private func applyConfiguration(to view: SplitDividerInteractionNSView) {
        let axisChanged = view.axis != axis
        view.axis = axis
        view.fraction = fraction
        view.availableLength = availableLength
        view.onHoverChanged = onHoverChanged
        view.onDragStateChanged = onDragStateChanged
        view.onUpdate = onUpdate
        view.onDragEnded = onDragEnded
        view.onDoubleClick = onDoubleClick
        if axisChanged {
            view.window?.invalidateCursorRects(for: view)
        }
    }
}

/// Native AppKit interaction surface for `SplitDivider`.
///
/// Owns cursor rects, tracking areas, drag-to-resize, and double-click-to-reset
/// so the resize cursor appears immediately on pointer hover (matching native
/// `NSSplitView` / Rex behavior) instead of waiting for a mouse-down or being
/// overwritten by AppKit's `cursorUpdate` cycle.
final class SplitDividerInteractionNSView: NSView {
    /// Minimum pointer travel (in points) before a press transitions into an
    /// active drag gesture, keeping double-click-to-reset crisp.
    static let dragThreshold: CGFloat = 2

    var axis: SplitAxis = .horizontal
    var fraction: Double = 0.5
    var availableLength: CGFloat = 1
    var onHoverChanged: ((Bool) -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?
    var onUpdate: ((Double) -> Void)?
    var onDragEnded: (() -> Void)?
    var onDoubleClick: (() -> Void)?

    private var trackingArea: NSTrackingArea?
    private(set) var isHovered = false
    private var isTrackingMouseDown = false
    private var hasExceededDragThreshold = false
    private var hasPushedDragCursor = false
    private var dragStartScreenPoint: NSPoint = .zero
    private var dragStartFraction: Double = 0.5

    var resizeCursor: NSCursor {
        Self.cursor(for: axis)
    }

    static func cursor(for axis: SplitAxis) -> NSCursor {
        axis == .horizontal ? .resizeLeftRight : .resizeUpDown
    }

    /// Computes the updated split fraction from a screen-space pointer delta.
    /// AppKit screen coordinates grow upward, so dragging downward along a
    /// vertical split produces a negative `dy` that increases the top pane.
    static func updatedFraction(
        startFraction: Double,
        axis: SplitAxis,
        screenDelta: CGSize,
        availableLength: CGFloat
    ) -> Double {
        let length = max(availableLength, 1)
        let delta: CGFloat = axis == .horizontal
            ? screenDelta.width / length
            : -screenDelta.height / length
        return startFraction + Double(delta)
    }

    deinit {
        if hasPushedDragCursor {
            NSCursor.pop()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cancelActiveDragIfNeeded()
            setHovered(false)
        } else {
            window?.invalidateCursorRects(for: self)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            cancelActiveDragIfNeeded()
            setHovered(false)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func updateTrackingAreas() {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [
                .mouseEnteredAndExited,
                .mouseMoved,
                .cursorUpdate,
                .activeInActiveApp,
                .inVisibleRect,
            ],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: resizeCursor)
    }

    override func cursorUpdate(with event: NSEvent) {
        resizeCursor.set()
    }

    override func mouseEntered(with event: NSEvent) {
        setHovered(true)
        resizeCursor.set()
    }

    override func mouseMoved(with event: NSEvent) {
        setHovered(true)
        resizeCursor.set()
    }

    override func mouseExited(with event: NSEvent) {
        guard !isTrackingMouseDown else { return }
        setHovered(false)
        if window?.isKeyWindow == false {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            cancelActiveDragIfNeeded()
            onDoubleClick?()
            return
        }
        beginDragTracking(atScreenPoint: NSEvent.mouseLocation)
    }

    override func mouseDragged(with event: NSEvent) {
        continueDragTracking(atScreenPoint: NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        endDragTracking()
    }

    // MARK: - Internal test hooks & state transitions

    func beginDragTracking(atScreenPoint screenPoint: NSPoint) {
        dragStartScreenPoint = screenPoint
        dragStartFraction = fraction
        isTrackingMouseDown = true
        hasExceededDragThreshold = false
        pushDragCursor()
    }

    func continueDragTracking(atScreenPoint screenPoint: NSPoint) {
        guard isTrackingMouseDown else { return }
        let delta = CGSize(
            width: screenPoint.x - dragStartScreenPoint.x,
            height: screenPoint.y - dragStartScreenPoint.y
        )
        if !hasExceededDragThreshold {
            guard hypot(delta.width, delta.height) >= Self.dragThreshold else { return }
            hasExceededDragThreshold = true
            onDragStateChanged?(true)
        }
        let nextFraction = Self.updatedFraction(
            startFraction: dragStartFraction,
            axis: axis,
            screenDelta: delta,
            availableLength: availableLength
        )
        onUpdate?(nextFraction)
        resizeCursor.set()
    }

    func endDragTracking() {
        guard isTrackingMouseDown else { return }
        let didDrag = hasExceededDragThreshold
        isTrackingMouseDown = false
        hasExceededDragThreshold = false
        popDragCursor()
        if didDrag {
            onDragStateChanged?(false)
            onDragEnded?()
        }
        let stillInside = isPointerInsideBounds()
        setHovered(stillInside)
        if stillInside {
            resizeCursor.set()
        } else {
            window?.invalidateCursorRects(for: self)
        }
    }

    private func cancelActiveDragIfNeeded() {
        let wasDragging = hasExceededDragThreshold
        isTrackingMouseDown = false
        hasExceededDragThreshold = false
        popDragCursor()
        if wasDragging {
            onDragStateChanged?(false)
        }
    }

    private func pushDragCursor() {
        guard !hasPushedDragCursor else { return }
        resizeCursor.push()
        hasPushedDragCursor = true
    }

    private func popDragCursor() {
        guard hasPushedDragCursor else { return }
        NSCursor.pop()
        hasPushedDragCursor = false
    }

    private func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        onHoverChanged?(hovered)
    }

    private func isPointerInsideBounds() -> Bool {
        guard let window else { return false }
        let pointInSelf = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        return bounds.contains(pointInSelf)
    }
}
