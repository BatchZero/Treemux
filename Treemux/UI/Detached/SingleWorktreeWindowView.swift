//
//  SingleWorktreeWindowView.swift
//  Treemux

import SwiftUI

/// Body of a detached child window showing one worktree's active tab without
/// a sidebar or tab bar.
///
/// Resolves terminal and file-browser content via NON-mutating accessors so the
/// detached window does NOT switch `WorkspaceModel.activeWorktreePath` out from
/// under another view. Controllers remain shared for the same worktree/tab pair,
/// while the selected worktree and active tab stay scoped to this window.
struct SingleWorktreeWindowView: View {
    @Bindable var workspace: WorkspaceModel
    let worktree: WorktreeModel
    @Environment(\.windowCommandContext) private var commandContext
    @Environment(\.isSidebarCollapsed) private var isSidebarCollapsed

    var body: some View {
        let _ = commandContext?.revision
        VStack(spacing: 0) {
            if isSidebarCollapsed {
                DetailEmptyTopChromeBar()
            } else {
                Color.clear
                    .frame(height: Spacing.p4)
                    .background { WindowDragRegion() }
            }

            Group {
                if commandContext?.activeTab?.kind == .fileBrowser,
                   let controller = commandContext?.activeFileBrowserController {
                    FileBrowserTabContentView(controller: controller)
                } else if let controller = commandContext?.existingActiveSessionController
                            ?? workspace.existingSessionController(forWorktreePathReadOnly: worktree.path.path) {
                    WorkspaceSessionDetailView(
                        controller: controller,
                        onCloseTab: {
                            // Closing the last pane in a detached worktree window
                            // closes that worktree's terminal tab. Only close when
                            // the workspace is currently viewing this worktree;
                            // otherwise the inactive tab state has no live UI to
                            // dismiss and there is nothing to do here.
                            if workspace.activeWorktreePath == worktree.path.path,
                               let tabID = workspace.activeTabID {
                                workspace.requestCloseTab(tabID)
                            }
                        }
                    )
                } else if (commandContext?.activeTab ?? workspace.activeTab(forWorktreePathReadOnly: worktree.path.path))?.kind == .terminal {
                    // The active terminal tab has no controller yet (first render of
                    // this window). Resolving the creating accessor from `body`
                    // would start sessions mid-update and crash AttributeGraph, so
                    // create it on the next run-loop turn and re-render then.
                    Color.clear
                        .task {
                            _ = commandContext?.activeSessionController
                                ?? workspace.sessionController(forWorktreePathReadOnly: worktree.path.path)
                        }
                } else {
                    TreemuxEmptyState(
                        title: "No Terminal Session",
                        systemImage: "terminal",
                        description: "This worktree has no active terminal session."
                    )
                }
            }
        }
    }
}
