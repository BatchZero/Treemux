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
final class SidebarCellView: NSTableCellView {
    private var hostingView: NSHostingView<AnyView>?

    func apply(content: AnyView) {
        if let hostingView {
            hostingView.rootView = content
        } else {
            let hostingView = NSHostingView(rootView: content)
            hostingView.translatesAutoresizingMaskIntoConstraints = false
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
