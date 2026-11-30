//
//  DaemonControlErrorCompat.swift
//  treemux-helper
//
//  COMPATIBILITY SHIM. `AttachClient.swift` refers to `DaemonControlError`,
//  which is declared in `Treemux/Services/SessionDaemon/DaemonControlClient.swift`
//  — an app-side file that is not part of the `treemux-helper` target (see
//  project.yml). The two targets never share a compilation unit, so this
//  duplicate is conflict-free today. Delete this file once the enum is moved
//  into the shared `Protocol/` directory (then both targets see one copy).
//

import Foundation

/// Errors surfaced by a control connection to the session daemon.
enum DaemonControlError: Error, Equatable {
    case notConnected
    case protocolMismatch(server: Int, client: Int)
    case serverError(code: String, message: String)
    case unexpectedFrame(DaemonFrameType)
    case closed
    case timeout
}
