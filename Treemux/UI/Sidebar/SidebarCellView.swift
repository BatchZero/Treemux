//
//  SidebarCellView.swift
//  Treemux

import AppKit
import SwiftUI

/// Hosts a SwiftUI sidebar row inside an NSTableCellView via NSHostingView.
///
/// The row view (`SidebarRowView`) draws the full-width selection and hover
/// faces (including rounded corners, hairline border, top highlight, and
/// shadow) and suppresses AppKit's lazy `.selection` `NSVisualEffectView`.
/// This cell must stay completely transparent: painting an opaque fill inside
/// the inset cell bounds would overwrite the row face's border and top
/// highlight and create a visible double-layer rectangle inside the selection
/// card.
final class SidebarCellView: NSTableCellView {
    private var hostingView: NSHostingView<AnyView>?
    /// Signature of the last applied cell content; skips `hostingView.rootView`
    /// reassignment when a row's visual inputs are unchanged.
    private var lastRenderKey: AnyHashable?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        focusRingType = .none
    }

    /// Wraps row content for table hosting so SwiftUI draws no row background.
    private static func hosted(_ content: AnyView) -> AnyView {
        AnyView(
            content
                .listRowBackground(Color.clear)
        )
    }

    func apply(content: AnyView, renderKey: AnyHashable? = nil) {
        apply(renderKey: renderKey) { content }
    }

    /// Evaluates `makeContent` lazily only when `renderKey` differs from the
    /// last applied key (or no hosting view exists yet), avoiding wasted
    /// `AnyView` / SwiftUI struct allocation on unchanged sidebar rows.
    func apply(renderKey: AnyHashable?, content makeContent: () -> AnyView) {
        if let renderKey, renderKey == lastRenderKey, hostingView != nil {
            return
        }
        lastRenderKey = renderKey
        let content = Self.hosted(makeContent())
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

    override func prepareForReuse() {
        super.prepareForReuse()
        lastRenderKey = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The layer exists by now; keep it clipping even if re-created.
        hostingView?.layer?.masksToBounds = true
    }
}
