//
//  SidebarCellView.swift
//  Treemux

import AppKit
import SwiftUI

/// Hosts a SwiftUI sidebar row inside an NSTableCellView via NSHostingView.
///
/// The row view (`SidebarRowView`) draws the selection and hover faces at
/// full row width; this cell only carries content and must never show a
/// background of its own. That is harder than it sounds: an `NSHostingView`
/// inside a selected `NSTableRowView` paints the platform list-row selection
/// capsule itself (gray when the row is not emphasized, accent blue when it
/// is), on macOS 26 regardless of `selectionHighlightStyle`, `.listRowBackground`
/// and the row view's own drawing, and — if the host is unclipped — a few
/// points outside its own frame.
///
/// So the host is sized to exactly the face (the row inset 2pt vertically by
/// the row view) and clipped to it: whatever SwiftUI paints stays inside the
/// face, and a selected row's content carries an opaque background in the
/// face color so the capsule underneath is invisible. Unselected rows stay
/// clear for the hover face.
final class SidebarCellView: NSTableCellView {
    private var hostingView: NSHostingView<AnyView>?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        focusRingType = .none
    }

    /// Wraps row content for table hosting (see the type comment).
    private static func hosted(_ content: AnyView, selectionBackground: Color?) -> AnyView {
        AnyView(
            content
                .listRowBackground(Color.clear)
                .background(selectionBackground ?? Color.clear)
        )
    }

    func apply(content: AnyView, selectionBackground: Color? = nil) {
        let content = Self.hosted(content, selectionBackground: selectionBackground)
        if let hostingView {
            hostingView.rootView = content
        } else {
            let hostingView = NSHostingView(rootView: content)
            hostingView.translatesAutoresizingMaskIntoConstraints = false
            // The SwiftUI row is the selection indicator; never draw a focus
            // ring around the host, and never let SwiftUI's own row drawing
            // spill outside the face.
            hostingView.focusRingType = .none
            hostingView.clipsToBounds = true
            hostingView.layer?.masksToBounds = true
            addSubview(hostingView)
            NSLayoutConstraint.activate([
                hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
                hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
                hostingView.topAnchor.constraint(equalTo: topAnchor),
                hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            self.hostingView = hostingView
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The layer exists by now; keep it clipping even if re-created.
        hostingView?.layer?.masksToBounds = true
    }
}
