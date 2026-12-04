//
//  SplitNodeView.swift
//  Treemux
//

import SwiftUI
import UniformTypeIdentifiers

private struct PaneDropTarget: Equatable {
    let paneID: UUID
    let zone: PaneDropZone
}

private enum PaneDragPasteboard {
    static let type = UTType(exportedAs: "com.batchzero.treemux.pane")
}

/// Renders a `SessionLayoutNode` tree and owns the shared pane-drag state.
struct SplitNodeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sessionController: WorkspaceSessionController
    let node: SessionLayoutNode
    var onClosePane: (UUID) -> Void
    /// Hosts without a tab bar (the detached single-worktree window) have no
    /// other place to show the pane header information, so a lone pane keeps
    /// its header there. In the main window the tab carries it (spec §4.1).
    var showsSinglePaneHeader: Bool = false

    @State private var draggedPaneID: UUID?
    @State private var dropTarget: PaneDropTarget?
    /// Panes this view has already rendered. A pane new to the set fades in;
    /// one that merely moved to another place in the tree appears in place
    /// (see `SplitNodeBranchView.paneTransition(_:)`).
    @State private var knownPaneIDs: Set<UUID> = []

    private var isSplit: Bool {
        if case .split = node { return true }
        return false
    }

    var body: some View {
        Group {
            if let zoomedID = sessionController.zoomedPaneID {
                if let session = sessionController.session(for: zoomedID) {
                    TerminalPaneView(session: session, onClose: { onClosePane(zoomedID) })
                } else {
                    PendingPaneView(sessionController: sessionController, paneID: zoomedID)
                }
            } else {
                SplitNodeBranchView(
                    sessionController: sessionController,
                    node: node,
                    onClosePane: onClosePane,
                    draggedPaneID: $draggedPaneID,
                    dropTarget: $dropTarget,
                    // Panes only need a focus ring when there is more than
                    // one of them; the header follows the tab-bar rule above.
                    showsFocusRing: isSplit,
                    showsHeader: isSplit || showsSinglePaneHeader,
                    knownPaneIDs: knownPaneIDs
                )
            }
        }
        // Pane insert / remove fade panes in and out with no frame
        // interpolation (spec §6.2 #17). Keyed on pane identity rather than
        // the whole node so divider drags (which mutate the fraction every
        // frame) are never animated, and disabled during pane drags.
        .animation(reduceMotion || draggedPaneID != nil ? nil : Motion.emphasized, value: node.paneIDs)
        .onChange(of: node.paneIDs, initial: true) { _, paneIDs in
            knownPaneIDs.formUnion(paneIDs)
        }
    }
}

/// Recursive branch renderer. Drag state is supplied by the root so every
/// pane participates in one canvas-wide drag session.
private struct SplitNodeBranchView: View {
    let sessionController: WorkspaceSessionController
    let node: SessionLayoutNode
    var onClosePane: (UUID) -> Void
    @Binding var draggedPaneID: UUID?
    @Binding var dropTarget: PaneDropTarget?
    var showsFocusRing: Bool = false
    var showsHeader: Bool = true
    var knownPaneIDs: Set<UUID> = []

    @ViewBuilder
    var body: some View {
        switch node {
        case .pane(let leaf):
            PaneDropHostView(
                paneID: leaf.paneID,
                sessionController: sessionController,
                onClosePane: onClosePane,
                draggedPaneID: $draggedPaneID,
                dropTarget: $dropTarget,
                showsFocusRing: showsFocusRing,
                showsHeader: showsHeader
            )
            .transition(paneTransition(for: leaf.paneID))
        case .split(let splitNode):
            GeometryReader { geometry in
                splitBody(splitNode, in: geometry.size)
            }
        }
    }

    /// Panes fade out when they leave the tree, but only panes this view has
    /// never rendered fade in. A re-parented pane (`.pane` → `.split` on a
    /// split, a drop rearrange, a merge) lands in the other branch of the node
    /// switch and so gets a new identity: `TerminalHostView.makeNSView` moves
    /// `session.nsView` into its new container at once, the outgoing container
    /// fades out empty and a symmetric fade-in would show the live terminal at
    /// zero opacity for the whole 240ms. Known panes therefore appear in place.
    private func paneTransition(for paneID: UUID) -> AnyTransition {
        .asymmetric(
            insertion: knownPaneIDs.contains(paneID) ? .identity : .opacity,
            removal: .opacity
        )
    }

    @ViewBuilder
    private func splitBody(_ split: PaneSplitNode, in size: CGSize) -> some View {
        // Single source of truth: the layout reserves exactly what the divider draws.
        let dividerThickness = SplitDivider.thickness
        let clampedFraction = split.clampedFraction

        if split.axis == .horizontal {
            let availableWidth = max(size.width - dividerThickness, 1)
            let firstWidth = max(120, availableWidth * clampedFraction)
            let secondWidth = max(120, availableWidth - firstWidth)

            HStack(spacing: 0) {
                branch(for: split.first)
                    .frame(width: firstWidth)

                SplitDivider(
                    axis: .horizontal,
                    fraction: clampedFraction,
                    availableLength: availableWidth
                ) { fraction in
                    sessionController.updateSplitFraction(splitID: split.id, fraction: fraction)
                }
                // Above the panes so the divider's 16pt hit area wins over
                // the terminal surfaces in the 4pt overlap on either side.
                .zIndex(1)

                branch(for: split.second)
                    .frame(width: secondWidth)
            }
        } else {
            let availableHeight = max(size.height - dividerThickness, 1)
            let firstHeight = max(90, availableHeight * clampedFraction)
            let secondHeight = max(90, availableHeight - firstHeight)

            VStack(spacing: 0) {
                branch(for: split.first)
                    .frame(height: firstHeight)

                SplitDivider(
                    axis: .vertical,
                    fraction: clampedFraction,
                    availableLength: availableHeight
                ) { fraction in
                    sessionController.updateSplitFraction(splitID: split.id, fraction: fraction)
                }
                .zIndex(1)

                branch(for: split.second)
                    .frame(height: secondHeight)
            }
        }
    }

    private func branch(for child: SessionLayoutNode) -> some View {
        SplitNodeBranchView(
            sessionController: sessionController,
            node: child,
            onClosePane: onClosePane,
            draggedPaneID: $draggedPaneID,
            dropTarget: $dropTarget,
            showsFocusRing: showsFocusRing,
            showsHeader: showsHeader,
            knownPaneIDs: knownPaneIDs
        )
    }
}

private struct PaneDropHostView: View {
    let paneID: UUID
    let sessionController: WorkspaceSessionController
    var onClosePane: (UUID) -> Void
    @Binding var draggedPaneID: UUID?
    @Binding var dropTarget: PaneDropTarget?
    var showsFocusRing: Bool = false
    var showsHeader: Bool = true

    var body: some View {
        GeometryReader { geometry in
            // Non-mutating lookup on purpose: creating a session here would
            // mutate observed state mid-update (see PendingPaneView).
            if let session = sessionController.session(for: paneID) {
                paneContent(session: session, in: geometry)
            } else {
                PendingPaneView(sessionController: sessionController, paneID: paneID)
            }
        }
    }

    private func paneContent(session: ShellSession, in geometry: GeometryProxy) -> some View {
        TerminalPaneView(
            session: session,
            onClose: { onClosePane(paneID) },
            onDrag: {
                draggedPaneID = paneID
                return NSItemProvider(
                    item: paneID.uuidString as NSString,
                    typeIdentifier: PaneDragPasteboard.type.identifier
                )
            },
            showsFocusRing: showsFocusRing,
            showsHeader: showsHeader
        )
        .onDrop(of: [PaneDragPasteboard.type], delegate: PaneDropDelegate(
            targetPaneID: paneID,
            targetSize: geometry.size,
            sessionController: sessionController,
            draggedPaneID: $draggedPaneID,
            dropTarget: $dropTarget
        ))
        .overlay {
            if let dropTarget, dropTarget.paneID == paneID {
                PaneDropPreview(zone: dropTarget.zone)
                    .transition(.opacity)
            }
        }
        // Drop-zone preview fades in / out in 120ms; the fade is kept under
        // Reduce Motion (opacity, not displacement).
        .animation(Motion.hover, value: dropTarget)
    }
}

/// Defensive fallback for a layout pane that has no session yet. Sessions are
/// created when the layout mutates (`WorkspaceSessionController.init`,
/// `splitPane`), so this should never render; if it does, the session is created
/// on the next run-loop turn instead of inside `body`. Starting a `ShellSession`
/// registers with `AgentActivityCoordinator` and bumps observed state, which
/// AttributeGraph treats as a fatal "Modifying state during view update" when
/// the sidebar is part of the same pass (e.g. right after closing a tab).
private struct PendingPaneView: View {
    let sessionController: WorkspaceSessionController
    let paneID: UUID

    var body: some View {
        Color.clear
            .task { sessionController.ensureSession(for: paneID) }
    }
}

private struct PaneDropDelegate: DropDelegate {
    let targetPaneID: UUID
    let targetSize: CGSize
    let sessionController: WorkspaceSessionController
    @Binding var draggedPaneID: UUID?
    @Binding var dropTarget: PaneDropTarget?

    func validateDrop(info _: DropInfo) -> Bool {
        guard let draggedPaneID else { return false }
        return draggedPaneID != targetPaneID
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard let draggedPaneID, draggedPaneID != targetPaneID else {
            if dropTarget?.paneID == targetPaneID {
                dropTarget = nil
            }
            return nil
        }
        let zone = PaneDropZone.resolve(location: info.location, in: targetSize)
        let updatedTarget = PaneDropTarget(paneID: targetPaneID, zone: zone)
        if dropTarget != updatedTarget {
            dropTarget = updatedTarget
        }
        return DropProposal(operation: .move)
    }

    func dropExited(info _: DropInfo) {
        if dropTarget?.paneID == targetPaneID {
            dropTarget = nil
        }
    }

    func performDrop(info _: DropInfo) -> Bool {
        defer {
            draggedPaneID = nil
            dropTarget = nil
        }
        guard let draggedPaneID,
              draggedPaneID != targetPaneID,
              let dropTarget,
              dropTarget.paneID == targetPaneID else {
            return false
        }
        return sessionController.rearrangePane(
            draggedPaneID,
            relativeTo: targetPaneID,
            dropZone: dropTarget.zone
        )
    }
}

private struct PaneDropPreview: View {
    @Environment(ThemeManager.self) private var theme
    let zone: PaneDropZone

    var body: some View {
        GeometryReader { geometry in
            switch zone {
            case .center:
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .fill(theme.dropTargetColor)
                    .overlay {
                        // Concentric with the pane card: r12 outer − 4pt inset = r8.
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(theme.accentColor, lineWidth: 1.5)
                    }
                    .padding(Spacing.p4)
            case .left:
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        .fill(theme.dropTargetColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                .strokeBorder(theme.accentColor.opacity(0.65), lineWidth: 1)
                        )
                        .frame(width: geometry.size.width * 0.3)
                        .padding(Spacing.p4)
                    Spacer(minLength: 0)
                }
            case .right:
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        .fill(theme.dropTargetColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                .strokeBorder(theme.accentColor.opacity(0.65), lineWidth: 1)
                        )
                        .frame(width: geometry.size.width * 0.3)
                        .padding(Spacing.p4)
                }
            case .top:
                VStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        .fill(theme.dropTargetColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                .strokeBorder(theme.accentColor.opacity(0.65), lineWidth: 1)
                        )
                        .frame(height: geometry.size.height * 0.3)
                        .padding(Spacing.p4)
                    Spacer(minLength: 0)
                }
            case .bottom:
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                        .fill(theme.dropTargetColor)
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                                .strokeBorder(theme.accentColor.opacity(0.65), lineWidth: 1)
                        )
                        .frame(height: geometry.size.height * 0.3)
                        .padding(Spacing.p4)
                }
            }
        }
        // The overlay sits outside the pane card's r12 clip shape, so the
        // edge zones are clipped here to stay inside the card's corners.
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .allowsHitTesting(false)
    }
}
