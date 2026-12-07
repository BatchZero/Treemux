//
//  TerminalHostView.swift
//  Treemux
//

import AppKit
import SwiftUI

// MARK: - Terminal host view (NSViewRepresentable bridge)

/// Bridges a ShellSession's terminal NSView into SwiftUI using a container
/// view that manages layout constraints and first-responder focus.
struct TerminalHostView: NSViewRepresentable {
    let session: ShellSession
    var shouldRestoreFocus: Bool = false

    func makeNSView(context: Context) -> TerminalViewContainer {
        session.resumeSurfaceFromBackground()
        let container = TerminalViewContainer()
        container.attach(session.nsView, restoreFocus: shouldRestoreFocus)
        return container
    }

    func updateNSView(_ nsView: TerminalViewContainer, context: Context) {
        session.resumeSurfaceFromBackground()
        nsView.attach(session.nsView, restoreFocus: shouldRestoreFocus)
    }
}

// MARK: - Terminal view container

/// An AppKit container that hosts the Ghostty terminal NSView with proper
/// Auto Layout constraints and optional first-responder restoration.
final class TerminalViewContainer: NSView {
    private weak var hostedView: NSView?

    func attach(_ view: NSView, restoreFocus: Bool) {
        // SwiftUI can update the outgoing representable after a replacement
        // container has already adopted the terminal view. An old container
        // must not steal the view back from its current owner.
        if hostedView === view,
           let currentSuperview = view.superview,
           currentSuperview !== self {
            return
        }

        let needsAttach = hostedView !== view || view.superview !== self

        if needsAttach {
            if hostedView?.superview === self {
                hostedView?.removeFromSuperview()
            }
            view.removeFromSuperview()
            hostedView = view
            // Preserve the hosted view's current frame until this container
            // receives its real layout bounds so reparenting never pushes a
            // transient 0×0 frame through Auto Layout.
            if bounds.width >= TreemuxGhosttySurfaceSizePolicy.minimumViewDimension,
               bounds.height >= TreemuxGhosttySurfaceSizePolicy.minimumViewDimension {
                view.frame = bounds
            }
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.topAnchor.constraint(equalTo: topAnchor),
                view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            needsLayout = true
        }

        guard restoreFocus, needsAttach else { return }
        DispatchQueue.main.async { [weak self, weak view] in
            guard let self, let view, let window = self.window ?? view.window else { return }
            if window.firstResponder !== view {
                window.makeFirstResponder(view)
            }
        }
    }

    override func layout() {
        super.layout()
        guard let hostedView, hostedView.superview === self else { return }
        if bounds.width >= TreemuxGhosttySurfaceSizePolicy.minimumViewDimension,
           bounds.height >= TreemuxGhosttySurfaceSizePolicy.minimumViewDimension,
           hostedView.frame != bounds {
            hostedView.frame = bounds
        }
    }
}
