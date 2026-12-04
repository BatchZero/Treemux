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
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
        var size = 0

        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0,
              size > 0 else { return [] }

        let count = size / MemoryLayout<kinfo_proc>.stride + 16
        var procList = [kinfo_proc](repeating: kinfo_proc(), count: count)
        size = count * MemoryLayout<kinfo_proc>.stride

        guard sysctl(&mib, UInt32(mib.count), &procList, &size, nil, 0) == 0 else { return [] }

        let actualCount = size / MemoryLayout<kinfo_proc>.stride
        var children: [pid_t: [pid_t]] = [:]
        children.reserveCapacity(actualCount / 4)
        for i in 0..<actualCount {
            let kp = procList[i]
            children[kp.kp_eproc.e_ppid, default: []].append(kp.kp_proc.p_pid)
        }

        var result = Set<pid_t>()
        var queue = children[rootPID] ?? []
        var idx = 0
        while idx < queue.count {
            let pid = queue[idx]
            idx += 1
            guard result.insert(pid).inserted else { continue }
            if let next = children[pid] {
                queue.append(contentsOf: next)
            }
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
    /// When `environmentKeys` is non-nil, only matching keys are decoded from
    /// the raw kernel buffer, avoiding hundreds of unneeded String allocations.
    static func processArguments(pid: pid_t, environmentKeys: Set<String>? = nil) -> ProcessArguments? {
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
        let execPath = String(decoding: buffer[execStart..<offset], as: UTF8.self)
        // Skip trailing NULLs after exec_path
        while offset < size, buffer[offset] == 0 { offset += 1 }

        // Read argv[0..argc-1]
        var arguments: [String] = []
        if argc > 0 { arguments.reserveCapacity(Int(argc)) }
        var argsSeen: Int32 = 0
        while offset < size, argsSeen < argc {
            let start = offset
            while offset < size, buffer[offset] != 0 { offset += 1 }
            if offset > start {
                arguments.append(String(decoding: buffer[start..<offset], as: UTF8.self))
            }
            offset += 1
            argsSeen += 1
        }

        // Parse environment variables
        var env: [String: String] = [:]
        if let filterKeys = environmentKeys {
            guard !filterKeys.isEmpty else {
                return ProcessArguments(execPath: execPath, arguments: arguments, environment: env)
            }
            let rawKeys: [(String, [UInt8])] = filterKeys.map { ($0, Array($0.utf8)) }
            let maxKeyLen = rawKeys.reduce(0) { max($0, $1.1.count) }
            while offset < size {
                let start = offset
                var eqOffset = -1
                while offset < size, buffer[offset] != 0 {
                    if eqOffset < 0 && buffer[offset] == 0x3D { // '='
                        eqOffset = offset
                    }
                    offset += 1
                }
                if eqOffset > start {
                    let keyLen = eqOffset - start
                    if keyLen <= maxKeyLen {
                        for (keyName, keyBytes) in rawKeys where keyBytes.count == keyLen {
                            var matched = true
                            for i in 0..<keyLen where buffer[start + i] != keyBytes[i] {
                                matched = false
                                break
                            }
                            if matched {
                                env[keyName] = String(decoding: buffer[(eqOffset + 1)..<offset], as: UTF8.self)
                                break
                            }
                        }
                    }
                }
                offset += 1
            }
        } else {
            while offset < size {
                let start = offset
                var eqOffset = -1
                while offset < size, buffer[offset] != 0 {
                    if eqOffset < 0 && buffer[offset] == 0x3D { // '='
                        eqOffset = offset
                    }
                    offset += 1
                }
                if eqOffset > start {
                    let key = String(decoding: buffer[start..<eqOffset], as: UTF8.self)
                    let value = String(decoding: buffer[(eqOffset + 1)..<offset], as: UTF8.self)
                    env[key] = value
                }
                offset += 1
            }
        }

        return ProcessArguments(execPath: execPath, arguments: arguments, environment: env)
    }

    /// Fast single-key environment lookup via `KERN_PROCARGS2` without decoding
    /// `exec_path`, `argv`, or unrelated environment entries.
    static func processEnvironmentValue(pid: pid_t, key: String) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0

        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size else { return nil }

        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }

        let argc = buffer.withUnsafeBufferPointer { buf in
            buf.baseAddress!.withMemoryRebound(to: Int32.self, capacity: 1) { $0.pointee }
        }

        var offset = MemoryLayout<Int32>.size
        // Skip exec_path and padding NULLs.
        while offset < size, buffer[offset] != 0 { offset += 1 }
        while offset < size, buffer[offset] == 0 { offset += 1 }

        // Skip argv[0..argc-1].
        var argsSeen: Int32 = 0
        while offset < size, argsSeen < argc {
            while offset < size, buffer[offset] != 0 { offset += 1 }
            offset += 1
            argsSeen += 1
        }

        let targetBytes = Array(key.utf8)
        let targetLen = targetBytes.count
        while offset < size {
            let start = offset
            var eqOffset = -1
            while offset < size, buffer[offset] != 0 {
                if eqOffset < 0 && buffer[offset] == 0x3D {
                    eqOffset = offset
                }
                offset += 1
            }
            if eqOffset - start == targetLen {
                var matched = true
                for i in 0..<targetLen where buffer[start + i] != targetBytes[i] {
                    matched = false
                    break
                }
                if matched {
                    return String(decoding: buffer[(eqOffset + 1)..<offset], as: UTF8.self)
                }
            }
            offset += 1
        }
        return nil
    }

    /// Executable path of a live process via `proc_pidpath` (libproc). Works
    /// even when `KERN_PROCARGS2` is hidden; returns nil for dead / unknown PIDs.
    static func executablePath(pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE == 4 * MAXPATHLEN (the macro is not
        // imported into Swift, so spell it out).
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { buf in
            guard let base = buf.baseAddress else { return nil }
            let length = proc_pidpath(pid, base, UInt32(buf.count))
            guard length > 0 else { return nil }
            return String(cString: base)
        }
    }

    // MARK: - Descendant lookup

    /// Finds the first descendant of `rootPID` whose environment contains `envKey=envValue`.
    static func findDescendant(
        of rootPID: pid_t,
        envKey: String,
        envValue: String
    ) -> pid_t? {
        for pid in descendants(of: rootPID) {
            if processEnvironmentValue(pid: pid, key: envKey) == envValue {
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
