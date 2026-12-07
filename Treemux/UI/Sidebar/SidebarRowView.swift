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
        /// Subtle border around selection face (gives dark-mode cards crisp depth).
        var selectionBorder: NSColor
        /// Top specular bevel color on the selected row face.
        var topHighlight: NSColor
        /// Selection shadow; the light skin only (dark separates by tone + bevel).
        var shadow: (color: NSColor, radius: CGFloat, offset: CGFloat)?

        static func from(_ theme: ThemeManager) -> Palette {
            Palette(
                fill: NSColor(theme.raisedColor),
                hover: NSColor(theme.hoverColor),
                selectionBorder: NSColor(theme.isDarkAppearance ? theme.borderStrongColor.opacity(0.65) : theme.hairlineColor),
                topHighlight: NSColor(theme.innerHighlightColor),
                shadow: theme.isDarkAppearance
                    ? nil
                    : (NSColor(Shadow.selection.color), Shadow.selection.radius, Shadow.selection.y)
            )
        }

        static func == (lhs: Palette, rhs: Palette) -> Bool {
            lhs.fill == rhs.fill
                && lhs.hover == rhs.hover
                && lhs.selectionBorder == rhs.selectionBorder
                && lhs.topHighlight == rhs.topHighlight
                && lhs.shadow?.color == rhs.shadow?.color
                && lhs.shadow?.radius == rhs.shadow?.radius
                && lhs.shadow?.offset == rhs.shadow?.offset
        }
    }

    private let hoverLayer = CALayer()
    private let selectionLayer = CALayer()
    private let topHighlightLayer = CAGradientLayer()
    private var palette = Palette(
        fill: .clear,
        hover: .clear,
        selectionBorder: .clear,
        topHighlight: .clear,
        shadow: nil
    )
    private(set) var isHovered = false

    /// Exposed for tests verifying the actual rendered CALayer state.
    var isHoverFaceVisible: Bool { hoverLayer.opacity > 0 }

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
        selectionLayer.borderWidth = 0.75
        topHighlightLayer.cornerRadius = Radius.md
        topHighlightLayer.cornerCurve = .continuous
        topHighlightLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        topHighlightLayer.endPoint = CGPoint(x: 0.5, y: 0.5)
        topHighlightLayer.opacity = 0
        selectionLayer.addSublayer(topHighlightLayer)
        // Hover under selection: both are never visible at once, but keep a
        // deterministic z-order.
        layer?.insertSublayer(hoverLayer, at: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Installs the theme colors. Call again on every theme switch.
    func apply(palette: Palette) {
        guard palette != self.palette else { return }
        self.palette = palette
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.backgroundColor = palette.hover.cgColor
        selectionLayer.backgroundColor = palette.fill.cgColor
        selectionLayer.borderColor = palette.selectionBorder.cgColor
        topHighlightLayer.colors = [
            palette.topHighlight.cgColor,
            palette.topHighlight.withAlphaComponent(0).cgColor,
        ]
        if let shadow = palette.shadow {
            selectionLayer.shadowColor = shadow.color.cgColor
            selectionLayer.shadowOpacity = 1
            selectionLayer.shadowRadius = shadow.radius
            // Flipped row coordinates: negative height drops the shadow.
            selectionLayer.shadowOffset = CGSize(width: 0, height: -shadow.offset)
        } else {
            selectionLayer.shadowOpacity = 0
        }
        CATransaction.commit()
        render(animated: false)
    }

    /// AppKit owns selection; the face just follows it. (Reporting `false`
    /// from the getter was tried to hide the row from SwiftUI's own row
    /// background, but it also told AppKit that recycled rows were never
    /// selected, so it skipped deselecting them and every row kept its face.)
    override var isSelected: Bool {
        didSet {
            if oldValue != isSelected { render(animated: true) }
            suppressSystemSelectionViews()
        }
    }

    /// Emphasis (window key + first responder) re-tints the system view; it
    /// may also bring it back, so hide it again on every change.
    override var isEmphasized: Bool {
        didSet { suppressSystemSelectionViews() }
    }

    /// Keeps row subviews — notably AppKit's disclosure triangle `NSButton` —
    /// in the `.normal` background style even when selected and emphasized.
    /// Inside a sidebar `NSSplitViewItem`, AppKit promotes `NSOutlineView` to
    /// `.sourceList`, where `NSTableRowView.interiorBackgroundStyle` defaults
    /// to `.emphasized` on selected active-window rows and draws the disclosure
    /// chevron in pure white, making it invisible against our light raised
    /// selection card.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

    private func suppressSystemSelectionViews() {
        for subview in subviews { suppressSystemSelectionView(subview) }
    }

    /// On macOS 26 AppKit inserts an `NSVisualEffectView` with material
    /// `.selection` into a row the moment it becomes selected (lazily, so it
    /// is absent from an offscreen dump), positioned 10pt inside the row and
    /// above every layer of ours: a BehindWindow material that reads gray when
    /// the window is not key and accent blue when it is — the "capsule" that
    /// sat inside the face. The face is the highlight; hide it on arrival.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        suppressSystemSelectionView(subview)
    }

    private func suppressSystemSelectionView(_ view: NSView) {
        guard let effect = view as? NSVisualEffectView, effect.material == .selection else { return }
        effect.isHidden = true
    }

    override func layout() {
        super.layout()
        suppressSystemSelectionViews()
        let face = bounds.insetBy(dx: Spacing.p2, dy: Spacing.p2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hoverLayer.frame = face
        selectionLayer.frame = face
        topHighlightLayer.frame = CGRect(x: 0.5, y: 0.5, width: max(0, face.width - 1), height: min(1.5, face.height))
        CATransaction.commit()
    }

    // MARK: Hover

    /// Updates the hover face. Driven exclusively by `SidebarOutlineView` so at
    /// most one row in the outline can hold a hover face at a time, eliminating
    /// stale hover fills left behind when per-row tracking areas are torn down
    /// during scrolling, layout, menus, or focus changes.
    func setHovered(_ hovered: Bool, animated: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        render(animated: animated)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setHovered(false, animated: false)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            setHovered(false, animated: false)
        }
    }

    // MARK: Rendering

    private var showsHover: Bool { isHovered && !isSelected }

    /// Fades both faces to their current state (hover in 120ms, out 80ms;
    /// selection 120ms — the Motion tokens, applied through Core Animation).
    private func render(animated: Bool) {
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration((showsHover || isSelected) ? Motion.Duration.fast : 0.08)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
            hoverLayer.removeAnimation(forKey: "opacity")
            selectionLayer.removeAnimation(forKey: "opacity")
            topHighlightLayer.removeAnimation(forKey: "opacity")
        }
        hoverLayer.opacity = showsHover ? 1 : 0
        selectionLayer.opacity = isSelected ? 1 : 0
        topHighlightLayer.opacity = isSelected ? 1 : 0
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
