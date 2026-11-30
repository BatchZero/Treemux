//
//  ForegroundProcessInspector.swift
//  Treemux
//

import Darwin
import Foundation

/// Builds a `ForegroundProcessSnapshot` for the process currently in the
/// foreground of a PTY (the PID libghostty reports via `tcgetpgrp`).
///
/// On macOS the kernel hides `KERN_PROCARGS2` of SIP-protected binaries
/// (`/bin/zsh`, `/usr/bin/login`) from non-root callers, so every step has a
/// cheaper fallback: `proc_pidpath` for the executable, `proc_name` for the
/// basename. A snapshot therefore always carries at least a `name`, while
/// `arguments` / `environmentMarkers` may be empty for protected processes.
enum ForegroundProcessInspector {

    /// Environment variables consulted for tool identity. Only these keys are
    /// copied into the snapshot so secrets never travel through the activity
    /// engine (or into logs / notifications).
    static let environmentMarkerKeys = [
        "CLAUDECODE",
        "CURSOR_AGENT",
        "PI_CODING_AGENT",
        "AI_AGENT",
        "CODEX_SANDBOX",
        "GEMINI_CLI",
        "COPILOT_CLI",
    ]

    static func snapshot(pid: pid_t) -> ForegroundProcessSnapshot? {
        guard pid > 0, kill(pid, 0) == 0 else { return nil }

        let arguments = ProcessTree.processArguments(pid: pid)
        let executablePath = arguments?.execPath.nilIfEmpty
            ?? ProcessTree.executablePath(pid: pid)
            ?? ""
        let name = executablePath.nilIfEmpty.map { URL(fileURLWithPath: $0).lastPathComponent }
            ?? processName(pid: pid)
            ?? "pid \(pid)"

        var markers: [String: String] = [:]
        if let environment = arguments?.environment {
            for key in environmentMarkerKeys {
                if let value = environment[key] { markers[key] = value }
            }
        }

        return ForegroundProcessSnapshot(
            pid: pid,
            name: name,
            executablePath: executablePath,
            arguments: arguments?.arguments ?? [],
            environmentMarkers: markers
        )
    }

    /// `proc_name` gives the executable basename (truncated by the kernel to
    /// MAXCOMLEN-1 chars) even when arguments are unreadable.
    private static func processName(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXCOMLEN) + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }
}
