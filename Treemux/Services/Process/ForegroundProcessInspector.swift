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

    private static let environmentMarkerKeySet = Set(environmentMarkerKeys)

    static func snapshot(pid: pid_t) -> ForegroundProcessSnapshot? {
        guard pid > 0, kill(pid, 0) == 0 else { return nil }

        let arguments = ProcessTree.processArguments(
            pid: pid,
            environmentKeys: environmentMarkerKeySet
        )
        let executablePath = arguments?.execPath.nilIfEmpty
            ?? ProcessTree.executablePath(pid: pid)
            ?? ""
        guard let name = Self.basename(of: executablePath) ?? processName(pid: pid),
              !name.isEmpty else {
            return nil
        }

        return ForegroundProcessSnapshot(
            pid: pid,
            name: name,
            executablePath: executablePath,
            arguments: arguments?.arguments ?? [],
            environmentMarkers: arguments?.environment ?? [:]
        )
    }

    private static func basename(of path: String) -> String? {
        guard !path.isEmpty else { return nil }
        var slice = Substring(path)
        while slice.count > 1, slice.last == "/" {
            slice = slice.dropLast()
        }
        if let slash = slice.lastIndex(of: "/") {
            let after = slice.index(after: slash)
            if after < slice.endIndex {
                return String(slice[after...])
            }
        }
        return String(slice)
    }

    /// `proc_name` gives the executable basename even when arguments are
    /// unreadable. macOS requires `buffersize >= 2 * MAXCOMLEN` (otherwise
    /// `proc_name` returns 0).
    private static func processName(pid: pid_t) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: max(256, Int(MAXCOMLEN) * 2 + 1)) { buf in
            guard let base = buf.baseAddress else { return nil }
            let length = proc_name(pid, base, UInt32(buf.count))
            guard length > 0 else { return nil }
            return String(cString: base)
        }
    }
}
