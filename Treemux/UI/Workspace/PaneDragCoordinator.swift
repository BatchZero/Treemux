//
//  PaneDragCoordinator.swift
//  Treemux
//

import AppKit
import Observation
import SwiftUI

/// Named coordinate space shared across the tab bar and split-pane canvas so
/// drag gestures, drop-target geometry, and floating overlays align pixel-for-pixel.
enum PaneDragSpace {
    static let name = "treemux.paneDragSpace"
}

/// Active metadata for a pane currently being dragged across the canvas or tab bar.
struct PaneDragSession: Equatable {
    let paneID: UUID
    let sourceTabID: UUID?
    let title: String
    let cwd: String?
    let tool: AgentTool?
    var pointerLocation: CGPoint
}

/// Resolved drop target for an active pane drag gesture.
enum PaneDragDestination: Equatable {
    case canvasPane(paneID: UUID, zone: PaneDropZone, previewRect: CGRect)
    case canvasRootEdge(edge: PaneRootEdge, previewRect: CGRect)
    case existingTab(tabID: UUID)
    case newTab

    var canvasPreviewRect: CGRect? {
        switch self {
        case .canvasPane(_, _, let rect), .canvasRootEdge(_, let rect):
            return rect
        case .existingTab, .newTab:
            return nil
        }
    }

    var badgeIcon: String {
        switch self {
        case .canvasPane(_, .center, _):
            return "arrow.left.arrow.right"
        case .canvasPane(_, .left, _):
            return "rectangle.lefthalf.inset.filled"
        case .canvasPane(_, .right, _):
            return "rectangle.righthalf.inset.filled"
        case .canvasPane(_, .top, _):
            return "rectangle.tophalf.inset.filled"
        case .canvasPane(_, .bottom, _):
            return "rectangle.bottomhalf.inset.filled"
        case .canvasRootEdge(.left, _):
            return "sidebar.left"
        case .canvasRootEdge(.right, _):
            return "sidebar.right"
        case .canvasRootEdge(.top, _):
            return "rectangle.topthird.inset.filled"
        case .canvasRootEdge(.bottom, _):
            return "rectangle.bottomthird.inset.filled"
        case .existingTab:
            return "arrow.right.to.line"
        case .newTab:
            return "plus.rectangle"
        }
    }

    var badgeTitleKey: LocalizedStringKey {
        switch self {
        case .canvasPane(_, .center, _):
            return "Swap"
        case .canvasPane(_, .left, _):
            return "Split Left"
        case .canvasPane(_, .right, _):
            return "Split Right"
        case .canvasPane(_, .top, _):
            return "Split Top"
        case .canvasPane(_, .bottom, _):
            return "Split Bottom"
        case .canvasRootEdge(.left, _):
            return "Full Left"
        case .canvasRootEdge(.right, _):
            return "Full Right"
        case .canvasRootEdge(.top, _):
            return "Full Top"
        case .canvasRootEdge(.bottom, _):
            return "Full Bottom"
        case .existingTab:
            return "Merge into Tab"
        case .newTab:
            return "New Tab"
        }
    }
}

/// Coordinates a single canvas-wide pane drag session across both the split
/// canvas and the workspace tab bar, guaranteeing clean state teardown on drop,
/// Escape cancellation, or window focus loss.
@MainActor
@Observable
final class PaneDragCoordinator {
    private(set) var activeSession: PaneDragSession?
    /// Live pointer position tracked separately from `activeSession` so
    /// 60–120 Hz mouse moves only invalidate `PaneDragOverlayView` instead of
    /// every `PaneHostView` observing `isDraggingPane(_:)`.
    private(set) var pointerLocation: CGPoint = .zero
    private(set) var destination: PaneDragDestination?

    /// Non-observed geometry registrations updated via `onGeometryChange` so
    /// layout resizing never triggers unnecessary observation invalidations.
    @ObservationIgnored var canvasFrame: CGRect = .zero
    @ObservationIgnored var tabBarFrame: CGRect = .zero
    @ObservationIgnored var newTabDropFrame: CGRect = .zero
    @ObservationIgnored var tabFrames: [UUID: CGRect] = [:]
    @ObservationIgnored var terminalTabIDs: Set<UUID> = []

    @ObservationIgnored private var escapeKeyMonitor: Any?
    @ObservationIgnored private var resignKeyObserver: NSObjectProtocol?
    @ObservationIgnored private var isCancelledForCurrentGesture = false
    @ObservationIgnored private var pushedClosedHandCursor = false

    var isDragging: Bool { activeSession != nil }
    var draggedPaneID: UUID? { activeSession?.paneID }

    func isDraggingPane(_ paneID: UUID) -> Bool {
        activeSession?.paneID == paneID
    }

    func registerTabFrame(_ frame: CGRect, for tabID: UUID, isTerminal: Bool) {
        tabFrames[tabID] = frame
        if isTerminal {
            terminalTabIDs.insert(tabID)
        } else {
            terminalTabIDs.remove(tabID)
        }
    }

    func pruneTabFrames(keeping validTabIDs: Set<UUID>) {
        tabFrames = tabFrames.filter { validTabIDs.contains($0.key) }
        terminalTabIDs = terminalTabIDs.intersection(validTabIDs)
    }

    func beginDrag(
        paneID: UUID,
        sourceTabID: UUID?,
        title: String,
        cwd: String?,
        tool: AgentTool?,
        at location: CGPoint
    ) {
        clearMonitorsAndCursor()
        isCancelledForCurrentGesture = false
        activeSession = PaneDragSession(
            paneID: paneID,
            sourceTabID: sourceTabID,
            title: title,
            cwd: cwd,
            tool: tool,
            pointerLocation: location
        )
        pointerLocation = location
        destination = nil
        installSafetyMonitors()
        if !pushedClosedHandCursor {
            NSCursor.closedHand.push()
            pushedClosedHandCursor = true
        }
    }

    func updateDrag(
        location: CGPoint,
        layout: SessionLayoutNode,
        canDetachToNewTab: Bool
    ) {
        guard !isCancelledForCurrentGesture, let session = activeSession else { return }
        if pointerLocation != location {
            pointerLocation = location
        }

        let nextDestination = resolveDestination(
            at: location,
            session: session,
            layout: layout,
            canDetachToNewTab: canDetachToNewTab
        )
        if destination != nextDestination {
            destination = nextDestination
        }
    }

    func endDrag(commit: (PaneDragSession, PaneDragDestination) -> Void) {
        let wasCancelled = isCancelledForCurrentGesture
        var session = activeSession
        session?.pointerLocation = pointerLocation
        let dest = destination
        clearDragState()
        guard !wasCancelled, let session, let dest else { return }
        commit(session, dest)
    }

    func cancelDrag() {
        isCancelledForCurrentGesture = true
        clearDragState()
    }

    /// Pure destination resolution usable from both live drags and unit tests.
    func resolveDestination(
        at location: CGPoint,
        session: PaneDragSession,
        layout: SessionLayoutNode,
        canDetachToNewTab: Bool
    ) -> PaneDragDestination? {
        // 1. Tab bar hit-testing (merge into another terminal tab, or detach into a new tab).
        if tabBarFrame.width > 0, tabBarFrame.height > 0,
           tabBarFrame.insetBy(dx: -4, dy: -6).contains(location) {
            // Prioritize an explicit target terminal tab other than the source tab.
            if let hitTab = tabFrames.first(where: { tabID, rect in
                tabID != session.sourceTabID
                    && terminalTabIDs.contains(tabID)
                    && rect.insetBy(dx: -2, dy: -4).contains(location)
            }) {
                return .existingTab(tabID: hitTab.key)
            }

            // Dropping onto "+" or open space in the tab strip detaches a pane
            // from a multi-pane tab into a brand-new tab (ignoring the source
            // tab's own pill to prevent accidental detaches when nudging upward).
            if canDetachToNewTab, session.sourceTabID != nil {
                let overSourceTab = session.sourceTabID
                    .flatMap { tabFrames[$0] }?
                    .contains(location) ?? false
                let overFileBrowserTab = tabFrames.contains { tabID, rect in
                    !terminalTabIDs.contains(tabID) && rect.contains(location)
                }
                if newTabDropFrame.insetBy(dx: -6, dy: -6).contains(location)
                    || (!overSourceTab && !overFileBrowserTab) {
                    return .newTab
                }
            }
            return nil
        }

        // 2. Split canvas hit-testing (perimeter root edges + per-pane 5 zones).
        guard let resolution = PaneLayoutGeometry.resolveDropTarget(
            at: location,
            in: canvasFrame,
            layout: layout,
            draggedPaneID: session.paneID,
            dividerThickness: SplitDivider.thickness
        ) else {
            return nil
        }

        switch resolution.target {
        case .pane(let paneID, let zone):
            return .canvasPane(paneID: paneID, zone: zone, previewRect: resolution.previewRect)
        case .rootEdge(let edge):
            return .canvasRootEdge(edge: edge, previewRect: resolution.previewRect)
        }
    }

    // MARK: - Private teardown

    private func clearDragState() {
        activeSession = nil
        destination = nil
        clearMonitorsAndCursor()
    }

    private func installSafetyMonitors() {
        escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // keyCode 53 = Escape
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in
                    self?.cancelDrag()
                }
                return nil
            }
            return event
        }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelDrag()
            }
        }
    }

    private func clearMonitorsAndCursor() {
        if let monitor = escapeKeyMonitor {
            NSEvent.removeMonitor(monitor)
            escapeKeyMonitor = nil
        }
        if let observer = resignKeyObserver {
            NotificationCenter.default.removeObserver(observer)
            resignKeyObserver = nil
        }
        if pushedClosedHandCursor {
            NSCursor.pop()
            pushedClosedHandCursor = false
        }
    }
}

// MARK: - Environment propagation

private struct PaneDragCoordinatorEnvironmentKey: EnvironmentKey {
    static let defaultValue: PaneDragCoordinator? = nil
}

extension EnvironmentValues {
    var paneDragCoordinator: PaneDragCoordinator? {
        get { self[PaneDragCoordinatorEnvironmentKey.self] }
        set { self[PaneDragCoordinatorEnvironmentKey.self] = newValue }
    }
}

// MARK: - Unified drag overlay

/// Renders the smooth spring-sliding drop preview inside the split canvas and
/// the floating ghost pill that tracks the pointer across canvas and tab bar.
struct PaneDragOverlayView: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let coordinator: PaneDragCoordinator

    /// Cached geometry of the most recent canvas preview so fade-out keeps its
    /// last rect instead of collapsing to `.zero`.
    @State private var lastPreviewRect: CGRect = .zero
    @State private var lastCanvasDestination: PaneDragDestination?

    private var activeCanvasDestination: PaneDragDestination? {
        guard let dest = coordinator.destination, dest.canvasPreviewRect != nil else {
            return nil
        }
        return dest
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Single always-mounted canvas drop preview that springs smoothly
            // between zones, panes, and full-edge perimeter targets.
            if let displayedDestination = activeCanvasDestination ?? lastCanvasDestination {
                let rect = activeCanvasDestination?.canvasPreviewRect ?? lastPreviewRect
                let isVisible = activeCanvasDestination != nil && rect.width > 0 && rect.height > 0
                if rect.width > 0, rect.height > 0 {
                    canvasPreview(for: displayedDestination, in: rect)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                        .opacity(isVisible ? 1 : 0)
                        .animation(
                            Motion.adaptive(Motion.indicator, reduceMotion: reduceMotion),
                            value: rect
                        )
                        .animation(Motion.hoverAnimation(isVisible), value: isVisible)
                }
            }

            // Floating ghost card tracking the pointer.
            if let session = coordinator.activeSession {
                dragGhostPill(session: session, destination: coordinator.destination)
                    .position(
                        x: coordinator.pointerLocation.x,
                        y: coordinator.pointerLocation.y + 22
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .onChange(of: coordinator.destination) { _, next in
            if let next, let rect = next.canvasPreviewRect {
                lastPreviewRect = rect
                lastCanvasDestination = next
            }
        }
        .onChange(of: coordinator.isDragging) { _, dragging in
            if !dragging {
                lastCanvasDestination = nil
            }
        }
    }

    private func canvasPreview(for destination: PaneDragDestination, in rect: CGRect) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        let isSwap: Bool = {
            if case .canvasPane(_, .center, _) = destination { return true }
            return false
        }()
        let isRootEdge: Bool = {
            if case .canvasRootEdge = destination { return true }
            return false
        }()

        return ZStack {
            shape
                .fill(theme.dropTargetColor)
                .overlay(
                    shape.strokeBorder(
                        theme.accentColor.opacity(isSwap || isRootEdge ? 0.9 : 0.75),
                        lineWidth: isSwap || isRootEdge ? 1.5 : 1.25
                    )
                )

            if rect.width >= 60, rect.height >= 36 {
                HStack(spacing: Spacing.p4) {
                    Image(systemName: destination.badgeIcon)
                        .font(DesignFonts.glyph(11, weight: .medium))
                        .foregroundStyle(theme.accentColor)
                    if rect.width >= 112 {
                        Text(destination.badgeTitleKey)
                            .font(DesignFonts.caption.weight(.medium))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, Spacing.p8)
                .padding(.vertical, Spacing.p4)
                .background(
                    theme.elevatedColor,
                    in: RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                        .strokeBorder(theme.borderStrongColor, lineWidth: 0.75)
                )
                .shadow(
                    color: Shadow.selection.resolvedColor(isDark: theme.isDarkAppearance),
                    radius: Shadow.selection.radius,
                    y: Shadow.selection.y
                )
            }
        }
    }

    private func dragGhostPill(session: PaneDragSession, destination: PaneDragDestination?) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        return HStack(spacing: Spacing.p8) {
            if let tool = session.tool {
                AgentToolIcon(tool: tool, size: 12, emphasized: true)
            } else {
                Image(systemName: "terminal")
                    .font(DesignFonts.glyph(11, weight: .medium))
                    .foregroundStyle(theme.accentColor)
            }

            Text(session.title)
                .font(DesignFonts.dataTitle)
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: 180, alignment: .leading)

            if let destination,
               case .existingTab = destination {
                destinationActionChip(icon: destination.badgeIcon, label: destination.badgeTitleKey)
            } else if let destination,
                      case .newTab = destination {
                destinationActionChip(icon: destination.badgeIcon, label: destination.badgeTitleKey)
            }
        }
        .padding(.horizontal, Spacing.p12)
        .padding(.vertical, Spacing.p8)
        .background(theme.elevatedColor, in: shape)
        .overlay(
            TopSpecularHighlight(
                cornerRadius: Radius.md,
                highlightColor: theme.innerHighlightColor
            )
        )
        .overlay(shape.strokeBorder(theme.borderStrongColor, lineWidth: 1))
        .shadow(
            color: Shadow.popover.resolvedColor(isDark: theme.isDarkAppearance),
            radius: Shadow.popover.radius,
            y: Shadow.popover.y
        )
    }

    private func destinationActionChip(icon: String, label: LocalizedStringKey) -> some View {
        HStack(spacing: Spacing.p4) {
            Image(systemName: icon)
                .font(DesignFonts.glyph(10, weight: .medium))
            Text(label)
                .font(DesignFonts.badgeLabel)
                .lineLimit(1)
        }
        .foregroundStyle(theme.onAccentContainerColor)
        .padding(.horizontal, Spacing.p8)
        .frame(height: 18)
        .background(theme.accentContainerColor, in: Capsule())
    }
}

// MARK: - Native cursor rect helper

/// Installs a native AppKit cursor rect (such as `NSCursor.openHand`) over a
/// pane header's draggable title handle without intercepting clicks, drags, or
/// context menus. Using cursor rects instead of `NSCursor.push/pop` on hover
/// guarantees zero cursor-stack drift when `PaneDragCoordinator` pushes
/// `.closedHand` mid-drag or when panes unmount while hovered.
struct PaneDragCursorRectView: NSViewRepresentable {
    let cursor: NSCursor?

    func makeNSView(context: Context) -> CursorRectNSView {
        let view = CursorRectNSView()
        view.cursor = cursor
        return view
    }

    func updateNSView(_ nsView: CursorRectNSView, context: Context) {
        if nsView.cursor !== cursor {
            nsView.cursor = cursor
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }

    final class CursorRectNSView: NSView {
        var cursor: NSCursor?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            guard let cursor else { return }
            addCursorRect(bounds, cursor: cursor)
        }

        override func cursorUpdate(with event: NSEvent) {
            if let cursor {
                cursor.set()
            } else {
                super.cursorUpdate(with: event)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.invalidateCursorRects(for: self)
        }
    }
}
