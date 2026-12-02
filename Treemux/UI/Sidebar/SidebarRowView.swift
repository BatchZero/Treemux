//
//  SidebarRowView.swift
//  Treemux

import AppKit
import SwiftUI

/// Row view for the sidebar outline. It draws the selection and hover faces
/// as CALayers under the row's content, spanning the whole row minus a 2pt
/// inset on every side (r8, continuous) — the native macOS sidebar geometry,
/// so the face has equal margins all around regardless of the outline's
/// disclosure / level indentation (which would box a SwiftUI face drawn
/// inside the cell in by 16–25pt on each side). AppKit paints the disclosure
/// triangle above these layers (verified), so a full-width face never hides
/// it. The system highlight is suppressed: the face is the highlight.
@MainActor
final class SidebarRowView: NSTableRowView {

    /// Face colors derived from the active theme.
    @MainActor
    struct Palette: Equatable {
        /// Selection face (`raised`).
        var fill: NSColor
        /// Hover overlay (5%); only shown while the row is not selected.
        var hover: NSColor
        /// Selection shadow; the light skin only (dark separates by tone).
        var shadow: (color: NSColor, radius: CGFloat, offset: CGFloat)?

        static func from(_ theme: ThemeManager) -> Palette {
            Palette(
                fill: NSColor(theme.raisedColor),
                hover: NSColor(theme.hoverColor),
                shadow: theme.isDarkAppearance
                    ? nil
                    : (NSColor(Shadow.selection.color), Shadow.selection.radius, Shadow.selection.y)
            )
        }

        static func == (lhs: Palette, rhs: Palette) -> Bool {
            lhs.fill == rhs.fill && lhs.hover == rhs.hover && lhs.shadow?.color == rhs.shadow?.color
                && lhs.shadow?.radius == rhs.shadow?.radius && lhs.shadow?.offset == rhs.shadow?.offset
        }
    }

    private let hoverLayer = CALayer()
    private let selectionLayer = CALayer()
    private var palette = Palette(fill: .clear, hover: .clear, shadow: nil)
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // The selection shadow spills a few points outside the row; nothing
        // in this row may clip it (design spec §10 #9).
        layer?.masksToBounds = false
        for face in [hoverLayer, selectionLayer] {
            face.cornerRadius = Radius.md
            face.cornerCurve = .continuous
            face.opacity = 0
            layer?.insertSublayer(face, at: 0)
        }
        // Hover under selection: both are never visible at once, but keep a
        // deterministic z-order.
        layer?.insertSublayer(hoverLayer, at: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Installs the theme colors. Call again on every theme switch.
    func apply(palette: Palette) {
        guard palette != self.palette else { return }
        self.palette = palette
        hoverLayer.backgroundColor = palette.hover.cgColor
        selectionLayer.backgroundColor = palette.fill.cgColor
        if let shadow = palette.shadow {
            selectionLayer.shadowColor = shadow.color.cgColor
            selectionLayer.shadowOpacity = 1
            selectionLayer.shadowRadius = shadow.radius
            // Flipped row coordinates: negative height drops the shadow.
            selectionLayer.shadowOffset = CGSize(width: 0, height: -shadow.offset)
        } else {
            selectionLayer.shadowOpacity = 0
        }
        render(animated: false)
    }

    /// Real selection state, mirrored from what AppKit assigns.
    private var selectionState = false

    /// AppKit marks the row through the setter; the face follows it. The
    /// getter reports `false` to other readers on purpose: an `NSHostingView`
    /// in the cell paints the platform list-row selection capsule whenever it
    /// sees its enclosing row as selected (gray / accent blue), on top of the
    /// face layers. `SidebarCellView` also clears that background; this is
    /// the second lock on the same door.
    override var isSelected: Bool {
        get { false }
        set {
            guard newValue != selectionState else { return }
            selectionState = newValue
            render(animated: true)
        }
    }

    override func layout() {
        super.layout()
        let face = bounds.insetBy(dx: Spacing.p2, dy: Spacing.p2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = face
        selectionLayer.frame = face
        CATransaction.commit()
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        render(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        render(animated: true)
    }

    // MARK: Rendering

    private var showsHover: Bool { isHovered && !selectionState }

    /// Fades both faces to their current state (hover in 120ms, out 80ms;
    /// selection 120ms — the Motion tokens, applied through Core Animation).
    private func render(animated: Bool) {
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(isHovered ? Motion.Duration.fast : 0.08)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        hoverLayer.opacity = showsHover ? 1 : 0
        selectionLayer.opacity = selectionState ? 1 : 0
        CATransaction.commit()
    }

    // The faces replace the system highlight entirely, so AppKit's own row
    // drawing must stay off. On macOS 26 the sidebar selection capsule is
    // painted even with `selectionHighlightStyle = .none`, and not only via
    // `drawSelection`, so the whole `draw` pass is skipped: nothing the row
    // view would paint itself may land on top of the face layers. The
    // disclosure triangle is an NSButton subview, not drawn here, so it is
    // unaffected (verified with an offscreen render).
    override func draw(_ dirtyRect: NSRect) {}

    override func drawSelection(in dirtyRect: NSRect) {}

    override func drawBackground(in dirtyRect: NSRect) {}
}
