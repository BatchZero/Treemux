//
//  ProcessTree.swift
//  Treemux
//

import Darwin
import Foundation

/// Walks the macOS process tree using sysctl to discover descendant processes
/// and read their environment variables.
enum ProcessTree {

    struct ProcessEntry {
        let pid: pid_t
        let parentPID: pid_t
        let command: String
    }

    // MARK: - Process enumeration

    /// Returns all processes visible to the current user.
    static func allProcesses() -> [ProcessEntry] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0

        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0,
              size > 0 else { return [] }

        // Over-allocate to handle process list growth between the two sysctl calls.
        let count = size / MemoryLayout<kinfo_proc>.stride + 16
        var procList = [kinfo_proc](repeating: kinfo_proc(), count: count)
        size = count * MemoryLayout<kinfo_proc>.stride

        guard sysctl(&mib, UInt32(mib.count), &procList, &size, nil, 0) == 0 else { return [] }

        let actualCount = size / MemoryLayout<kinfo_proc>.stride
        return (0..<actualCount).map { i in
            let kp = procList[i]
            let comm = withUnsafePointer(to: kp.kp_proc.p_comm) { ptr in
                ptr.withMemoryRebound(
                    to: CChar.self,
                    capacity: MemoryLayout.size(ofValue: kp.kp_proc.p_comm)
                ) { String(cString: $0) }
            }
            return ProcessEntry(
                pid: kp.kp_proc.p_pid,
                parentPID: kp.kp_eproc.e_ppid,
                command: comm
            )
        }
    }

    // MARK: - Tree walking

    /// Returns all descendant PIDs of `rootPID` (not including `rootPID` itself).
    static func descendants(of rootPID: pid_t) -> Set<pid_t> {
        let all = allProcesses()
        var children: [pid_t: [pid_t]] = [:]
        for entry in all {
            children[entry.parentPID, default: []].append(entry.pid)
        }

        var result = Set<pid_t>()
        var queue = children[rootPID] ?? []
        var idx = 0
        while idx < queue.count {
            let pid = queue[idx]
            idx += 1
            guard result.insert(pid).inserted else { continue }
            queue.append(contentsOf: children[pid] ?? [])
        }
        return result
    }

    // MARK: - Environment reading

    /// Exec path, argv and environment of a process as recorded by the kernel
    /// at exec time (`KERN_PROCARGS2`). Note that later `setenv` calls are not
    /// reflected; this is what the process was launched with.
    struct ProcessArguments {
        let execPath: String
        let arguments: [String]
        let environment: [String: String]
    }

    /// Reads the environment variables of a process using KERN_PROCARGS2.
    /// Returns nil if the process cannot be read (wrong user, zombie, invalid PID).
    static func processEnvironment(pid: pid_t) -> [String: String]? {
        processArguments(pid: pid)?.environment
    }

    /// Reads exec path + argv + environment of a process using KERN_PROCARGS2.
    /// Returns nil if the process cannot be read (SIP-protected platform
    /// binaries such as `/bin/zsh` hide their arguments from non-root callers).
    static func processArguments(pid: pid_t) -> ProcessArguments? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0

        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size else { return nil }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }

        // Layout: argc (Int32) | exec_path\0 | padding NULLs | argv[0]\0 ... argv[argc-1]\0 | env[0]\0 ...
        let argc = buffer.withUnsafeBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }
        }

        var offset = MemoryLayout<Int32>.size

        // Read exec_path
        let execStart = offset
        while offset < size, buffer[offset] != 0 { offset += 1 }
        let execPath = String(bytes: buffer[execStart..<offset], encoding: .utf8) ?? ""
        // Skip trailing NULLs after exec_path
        while offset < size, buffer[offset] == 0 { offset += 1 }

        // Read argv[0..argc-1]
        var arguments: [String] = []
        var argsSeen: Int32 = 0
        while offset < size, argsSeen < argc {
            let start = offset
            while offset < size, buffer[offset] != 0 { offset += 1 }
            if offset > start, let arg = String(bytes: buffer[start..<offset], encoding: .utf8) {
                arguments.append(arg)
            }
            offset += 1
            argsSeen += 1
        }

        // Parse environment variables
        var env: [String: String] = [:]
        while offset < size {
            let start = offset
            while offset < size, buffer[offset] != 0 { offset += 1 }
            if offset > start,
               let entry = String(bytes: buffer[start..<offset], encoding: .utf8),
               let eqIdx = entry.firstIndex(of: "=") {
                env[String(entry[..<eqIdx])] = String(entry[entry.index(after: eqIdx)...])
            }
            offset += 1
        }

        return ProcessArguments(execPath: execPath, arguments: arguments, environment: env)
    }

    /// Executable path of a live process via `proc_pidpath` (libproc). Works
    /// even when `KERN_PROCARGS2` is hidden; returns nil for dead / unknown PIDs.
    static func executablePath(pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE == 4 * MAXPATHLEN (the macro is not
        // imported into Swift, so spell it out).
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    // MARK: - Descendant lookup

    /// Finds the first descendant of `rootPID` whose environment contains `envKey=envValue`.
    static func findDescendant(
        of rootPID: pid_t,
        envKey: String,
        envValue: String
    ) -> pid_t? {
        for pid in descendants(of: rootPID) {
            if let env = processEnvironment(pid: pid),
               env[envKey] == envValue {
                return pid
            }
        }
        return nil
    }

    // MARK: - Tmux client list parsing

    /// Parses the output of `tmux list-clients -F '#{client_pid} #{session_name}'`.
    static func parseTmuxClientList(
        _ output: String
    ) -> [(clientPID: pid_t, sessionName: String)] {
        output.split(separator: "\n").compactMap { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let pid = Int32(parts[0]) else { return nil }
            return (clientPID: pid, sessionName: String(parts[1]))
        }
    }

    /// Returns the tmux session a specific pane is attached to, by finding the
    /// client whose process environment carries `TREEMUX_PANE_ID == paneID`.
    ///
    /// We match against the *client* process's environment rather than walking
    /// from the pane's shell, because macOS hides the environment of SIP-protected
    /// platform binaries (`/bin/zsh`, `/usr/bin/login`) from `KERN_PROCARGS2` for
    /// non-root callers — so the login shell's `TREEMUX_PANE_ID` is unreadable.
    /// The tmux client (a Homebrew binary) inherits the same variable and its
    /// environment *is* readable, making it a reliable, per-pane-unique anchor.
    /// `env` is injected for testability.
    static func tmuxSessionForPane(
        paneID: String,
        clients: [(clientPID: pid_t, sessionName: String)],
        env: (pid_t) -> [String: String]?
    ) -> String? {
        for client in clients where env(client.clientPID)?["TREEMUX_PANE_ID"] == paneID {
            return client.sessionName
        }
        return nil
    }
}
