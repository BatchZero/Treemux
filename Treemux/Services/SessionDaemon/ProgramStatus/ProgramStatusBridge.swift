//
//  ProgramStatusBridge.swift
//  Treemux
//

import Foundation

extension ProgramStatusReport {
    /// Rebuilds the root-record report represented by a tracker snapshot's
    /// root, so the GUI can feed a daemon `programStatus` event into the same
    /// `SessionActivityEngine` path that live OSC 7501 reports use.
    init(root: ProgramStatusRecord) {
        self.init(
            isClear: false,
            state: root.state,
            id: "",
            kind: root.kind,
            progress: root.progress,
            app: root.app,
            title: root.title,
            message: root.message
        )
    }
}
