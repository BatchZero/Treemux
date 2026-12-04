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

    @State private var dragStartFraction: Double?
    @State private var isHovered = false
    @State private var hasPushedCursor = false

    /// Divider strip width. `SplitNodeBranchView` reads this same constant so the
    /// layout reservation and the drawn strip can never drift apart.
    static let thickness: CGFloat = 8

    /// Hover handle length along the divider (the thin side is always 2pt).
    private static let handleLength: CGFloat = 28

    var body: some View {
        ZStack {
            // Invisible hit target covering the whole strip. Nothing is drawn at
            // rest; the divider is only revealed on hover or while dragging.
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
                .opacity(isHovered && dragStartFraction == nil ? 1 : 0)
                .animation(Motion.hoverAnimation(isHovered), value: isHovered)

            // While dragging: always-mounted 2pt accent line fading smoothly.
            Rectangle()
                .fill(theme.accentColor)
                .frame(
                    width: axis == .horizontal ? 2 : nil,
                    height: axis == .vertical ? 2 : nil
                )
                .opacity(dragStartFraction != nil ? 1 : 0)
                .animation(Motion.hover, value: dragStartFraction != nil)
        }
        .frame(
            width: axis == .horizontal ? Self.thickness : nil,
            height: axis == .vertical ? Self.thickness : nil
        )
        // Hit area 16 = the 8pt strip plus 4pt overlapping each pane (design
        // spec §5.6); only the strip itself is ever drawn.
        .contentShape(Rectangle().inset(by: -Spacing.p4))
        .onHover { inside in
            isHovered = inside
            if inside {
                if !hasPushedCursor {
                    (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
                    hasPushedCursor = true
                }
            } else if hasPushedCursor {
                NSCursor.pop()
                hasPushedCursor = false
            }
        }
        .onDisappear {
            if hasPushedCursor {
                NSCursor.pop()
                hasPushedCursor = false
            }
        }
        .onTapGesture(count: 2) {
            onDoubleClick?()
        }
        .gesture(
            // Use .global so translation is measured in screen coordinates.
            // The divider's own position changes as we drag (its frame is laid out
            // by the parent based on the new fraction). With the default .local space,
            // each event's translation is reduced by the view's own movement, creating
            // a feedback loop that snaps the divider back and forth (jitter + lag).
            // A 2pt minimum distance keeps double-click-to-reset crisp.
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    let startFraction = dragStartFraction ?? fraction
                    if dragStartFraction == nil {
                        dragStartFraction = fraction
                    }
                    let delta = axis == .horizontal
                        ? value.translation.width / max(availableLength, 1)
                        : value.translation.height / max(availableLength, 1)
                    onUpdate(startFraction + delta)
                }
                .onEnded { _ in
                    dragStartFraction = nil
                    onDragEnded?()
                }
        )
    }
}
