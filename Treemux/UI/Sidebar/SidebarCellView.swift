//
//  SidebarCellView.swift
//  Treemux

import AppKit
import SwiftUI

/// Hosts a SwiftUI sidebar row inside an NSTableCellView via NSHostingView.
///
/// The host is pinned to all four cell edges. The selection face's drop
/// shadow (r2, y1) extends ~3pt past the face, and with rows touching
/// (`intercellSpacing` 0) it spills about 1pt into the neighbouring row's
/// frame, so nothing in this cell may clip (design spec §10 #9). The
/// horizontal 8pt face inset already contains the shadow on the sides.
///
/// Unclipping the host also lets it draw outside its frame, which exposed the
/// AppKit keyboard focus ring NSHostingView paints around the whole cell when
/// it is first responder (a 3-4pt system-blue halo around the raised face). The
/// selection face already marks the current row, so the ring is turned off on
/// both the cell and the host, matching `focusRingType = .none` on the outline.
final class SidebarCellView: NSTableCellView {
    private var hostingView: NSHostingView<AnyView>?

    /// Wraps row content for table hosting.
    ///
    /// An `NSHostingView` inside a selected `NSTableRowView` paints the
    /// platform list-row selection (the sidebar capsule: gray when the row is
    /// not emphasized, accent blue when it is) — and on macOS 26 it does so
    /// regardless of `selectionHighlightStyle`, `listRowBackground`, and the
    /// row view's own drawing. Whatever draws it, SwiftUI guarantees that the
    /// row background sits *under the row content*. So a selected row's
    /// content carries an opaque background in the face color, inset 2pt
    /// vertically to match the face `SidebarRowView` draws at full row width;
    /// the capsule ends up beneath it and invisible. Unselected rows stay
    /// clear so the hover face (drawn by the row view) shows through.
    private static func hosted(
        _ content: AnyView,
        selectionBackground: Color?
    ) -> AnyView {
        AnyView(
            content
                .listRowBackground(Color.clear)
                .background { (selectionBackground ?? Color.clear).padding(.vertical, Spacing.p2) }
        )
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        focusRingType = .none
    }

    func apply(content: AnyView, selectionBackground: Color? = nil) {
        let content = Self.hosted(content, selectionBackground: selectionBackground)
        if let hostingView {
            hostingView.rootView = content
        } else {
            let hostingView = NSHostingView(rootView: content)
            hostingView.translatesAutoresizingMaskIntoConstraints = false
            // The SwiftUI row is the selection indicator; never draw a focus
            // ring around the host (see the type comment).
            hostingView.focusRingType = .none
            addSubview(hostingView)
            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
                hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
                hostingView.topAnchor.constraint(equalTo: topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            self.hostingView = hostingView
            clipsToBounds = false
            setHostClipping(false)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The layer exists by now; re-assert so a layer re-creation cannot
        // restore maskToBounds behind our back.
        setHostClipping(false)
    }

    private func setHostClipping(_ clips: Bool) {
        hostingView?.clipsToBounds = clips
        hostingView?.layer?.masksToBounds = clips
    }
}
