import Foundation

/// Service for interacting with git repositories via CLI commands.
actor GitRepositoryService {

    /// Returns the root directory of the git repository at the given path.
    func repositoryRoot(at path: URL) async throws -> URL {
        let result = try await ShellCommandRunner.run(
            "/usr/bin/git",
            arguments: ["rev-parse", "--show-toplevel"],
            workingDirectory: path
        )
        guard result.exitCode == 0 else {
            throw GitError.notARepository
        }
        return URL(fileURLWithPath: result.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Returns the current branch name at the given path.
    func currentBranch(at path: URL) async throws -> String {
        let result = try await ShellCommandRunner.run(
            "/usr/bin/git",
            arguments: ["rev-parse", "--abbrev-ref", "HEAD"],
            workingDirectory: path
        )
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(result.errorOutput)
        }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Returns the short hash of the HEAD commit.
    func headCommit(at path: URL) async throws -> String {
        let result = try await ShellCommandRunner.run(
            "/usr/bin/git",
            arguments: ["rev-parse", "--short", "HEAD"],
            workingDirectory: path
        )
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(result.errorOutput)
        }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Lists all worktrees for the repository at the given path.
    func listWorktrees(at path: URL) async throws -> [WorktreeModel] {
        let result = try await ShellCommandRunner.run(
            "/usr/bin/git",
            arguments: ["worktree", "list", "--porcelain"],
            workingDirectory: path
        )
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(result.errorOutput)
        }
        return parseWorktreeList(result.output)
    }

    /// Returns a snapshot of the repository's working-tree status.
    func repositoryStatus(at path: URL) async throws -> RepositoryStatusSnapshot {
        async let statusResult = ShellCommandRunner.run(
            "/usr/bin/git",
            arguments: ["--no-optional-locks", "status", "--porcelain"],
            workingDirectory: path
        )
        async let aheadBehindResult = ShellCommandRunner.run(
            "/usr/bin/git",
            arguments: ["rev-list", "--left-right", "--count", "HEAD...@{upstream}"],
            workingDirectory: path
        )

        let status = try await statusResult
        var changedCount = 0
        var untrackedCount = 0
        for line in status.output.split(separator: "\n") {
            if line.hasPrefix("??") {
                untrackedCount += 1
            } else {
                changedCount += 1
            }
        }

        var ahead = 0
        var behind = 0
        if let ab = try? await aheadBehindResult, ab.exitCode == 0 {
            let parts = ab.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t")
            if parts.count == 2 {
                ahead = Int(parts[0]) ?? 0
                behind = Int(parts[1]) ?? 0
            }
        }

        return RepositoryStatusSnapshot(
            changedFileCount: changedCount,
            aheadCount: ahead,
            behindCount: behind,
            untrackedCount: untrackedCount
        )
    }

    /// Lightweight metadata-only inspection (branch + worktrees) for sidebar
    /// refreshes. Skips `git status --porcelain` working-tree crawls and
    /// upstream rev-list queries that the sidebar does not display.
    func inspectMetadata(at path: URL) async throws -> RepositorySnapshot {
        async let branch = currentBranch(at: path)
        async let worktrees = listWorktrees(at: path)
        return RepositorySnapshot(
            currentBranch: try await branch,
            headCommit: nil,
            worktrees: try await worktrees,
            status: nil
        )
    }

    /// Inspects the repository and returns a full snapshot of its state.
    func inspectRepository(at path: URL) async throws -> RepositorySnapshot {
        async let branch = currentBranch(at: path)
        async let head = headCommit(at: path)
        async let worktrees = listWorktrees(at: path)
        let status = try? await repositoryStatus(at: path)

        return RepositorySnapshot(
            currentBranch: try await branch,
            headCommit: try await head,
            worktrees: try await worktrees,
            status: status
        )
    }

    // MARK: - Remote (SSH) Operations

    /// Lightweight metadata-only remote inspection (branch + worktrees) via SSH.
    /// Avoids expensive remote `git status --porcelain` working-tree scans on
    /// every 30-second poll and window activation.
    func inspectMetadata(remotePath: String, sshTarget: SSHTarget) async throws -> RepositorySnapshot {
        let escapedPath = shellEscape(remotePath)
        let script = """
        cd \(escapedPath) && \
        echo __BRANCH__ && git rev-parse --abbrev-ref HEAD && \
        echo __WORKTREE__ && git worktree list --porcelain
        """
        let result = try await runSSH(target: sshTarget, command: script)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(result.errorOutput)
        }
        return parseRemoteInspection(result.output, includeStatus: false)
    }

    /// Inspects a remote repository via SSH and returns a snapshot of its state.
    func inspectRepository(remotePath: String, sshTarget: SSHTarget) async throws -> RepositorySnapshot {
        let escapedPath = shellEscape(remotePath)
        // Run branch, head, worktree, and status commands in one SSH invocation to minimize round-trips.
        let script = """
        cd \(escapedPath) && \
        echo __BRANCH__ && git rev-parse --abbrev-ref HEAD && \
        echo __HEAD__ && git rev-parse --short HEAD && \
        echo __WORKTREE__ && git worktree list --porcelain && \
        echo __STATUS__ && git --no-optional-locks status --porcelain && \
        echo __AHEAD_BEHIND__ && git rev-list --left-right --count HEAD...@{upstream} 2>/dev/null || true
        """
        let result = try await runSSH(target: sshTarget, command: script)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(result.errorOutput)
        }
        return parseRemoteInspection(result.output, includeStatus: true)
    }

    /// Parses the combined output of the remote inspection script.
    private func parseRemoteInspection(_ output: String, includeStatus: Bool) -> RepositorySnapshot {
        var branch: String?
        var head: String?
        var worktreeOutput = ""
        var changedCount = 0
        var untrackedCount = 0
        var aheadBehindOutput = ""

        enum Section { case none, branch, head, worktree, status, aheadBehind }
        var section: Section = .none

        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            switch line {
            case "__BRANCH__": section = .branch; continue
            case "__HEAD__": section = .head; continue
            case "__WORKTREE__": section = .worktree; continue
            case "__STATUS__": section = .status; continue
            case "__AHEAD_BEHIND__": section = .aheadBehind; continue
            default: break
            }
            switch section {
            case .branch:
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { branch = trimmed }
            case .head:
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { head = trimmed }
            case .worktree:
                worktreeOutput.append(contentsOf: line)
                worktreeOutput.append("\n")
            case .status:
                if !line.isEmpty {
                    if line.hasPrefix("??") {
                        untrackedCount += 1
                    } else {
                        changedCount += 1
                    }
                }
            case .aheadBehind:
                aheadBehindOutput.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
            case .none:
                break
            }
        }

        let worktrees = parseWorktreeList(worktreeOutput)

        var status: RepositoryStatusSnapshot?
        if includeStatus {
            var ahead = 0
            var behind = 0
            let abParts = aheadBehindOutput.split(separator: "\t")
            if abParts.count == 2 {
                ahead = Int(abParts[0]) ?? 0
                behind = Int(abParts[1]) ?? 0
            }
            status = RepositoryStatusSnapshot(
                changedFileCount: changedCount,
                aheadCount: ahead,
                behindCount: behind,
                untrackedCount: untrackedCount
            )
        }

        return RepositorySnapshot(
            currentBranch: branch,
            headCommit: head,
            worktrees: worktrees,
            status: status
        )
    }

    // MARK: - SSH Helper

    private struct SSHResult {
        let exitCode: Int32
        let output: String
        let errorOutput: String
    }

    /// Wall-clock ceiling for one remote inspection. `ConnectTimeout` only
    /// bounds the handshake; a remote git that stalls afterwards (hung
    /// network filesystem, dead TCP session) would otherwise hold the whole
    /// remote refresh round, which waits for every workspace before the next
    /// one may start.
    static let remoteCommandTimeout: TimeInterval = 60

    /// Runs a command on a remote host via system SSH. Argument construction
    /// (including ControlMaster connection reuse) is shared with SFTPService
    /// via SSHMultiplexing.
    private func runSSH(target: SSHTarget, command: String) async throws -> SSHResult {
        let result = try await ShellCommandRunner.run(
            "/usr/bin/ssh",
            arguments: SSHMultiplexing.sshArguments(target: target, command: command),
            timeout: Self.remoteCommandTimeout
        )
        return SSHResult(exitCode: result.exitCode, output: result.output, errorOutput: result.errorOutput)
    }

    private func shellEscape(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: - Local Worktree Management

    /// Creates a new worktree for the given branch at the target path.
    func createWorktree(at repoPath: URL, branch: String, targetPath: URL) async throws {
        let result = try await ShellCommandRunner.run(
            "/usr/bin/git",
            arguments: ["worktree", "add", targetPath.path, branch],
            workingDirectory: repoPath
        )
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(result.errorOutput)
        }
    }

    /// Removes the worktree at the given path.
    func removeWorktree(at repoPath: URL, worktreePath: URL) async throws {
        let result = try await ShellCommandRunner.run(
            "/usr/bin/git",
            arguments: ["worktree", "remove", worktreePath.path],
            workingDirectory: repoPath
        )
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(result.errorOutput)
        }
    }

    // MARK: - Parsing

    /// Parses the porcelain output of `git worktree list --porcelain`.
    private func parseWorktreeList(_ output: String) -> [WorktreeModel] {
        var worktrees: [WorktreeModel] = []
        var currentPath: String?
        var currentBranch: String?
        var currentHead: String?
        var isMainWorktree = true

        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let lineStr = String(line)
            if lineStr.isEmpty {
                if let path = currentPath {
                    worktrees.append(WorktreeModel(
                        id: WorktreeModel.stableID(for: URL(fileURLWithPath: path)),
                        path: URL(fileURLWithPath: path),
                        branch: currentBranch,
                        headCommit: currentHead,
                        isMainWorktree: isMainWorktree
                    ))
                }
                currentPath = nil
                currentBranch = nil
                currentHead = nil
                isMainWorktree = false
            } else if lineStr.hasPrefix("worktree ") {
                currentPath = String(lineStr.dropFirst("worktree ".count))
            } else if lineStr.hasPrefix("HEAD ") {
                currentHead = String(lineStr.dropFirst("HEAD ".count).prefix(7))
            } else if lineStr.hasPrefix("branch ") {
                let ref = String(lineStr.dropFirst("branch ".count))
                currentBranch = ref.replacingOccurrences(of: "refs/heads/", with: "")
            }
        }

        // Handle the last worktree entry if output doesn't end with empty line
        if let path = currentPath {
            worktrees.append(WorktreeModel(
                id: WorktreeModel.stableID(for: URL(fileURLWithPath: path)),
                path: URL(fileURLWithPath: path),
                branch: currentBranch,
                headCommit: currentHead,
                isMainWorktree: isMainWorktree
            ))
        }

        return worktrees
    }
}

/// Errors that can occur during git operations.
enum GitError: Error, LocalizedError {
    case notARepository
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .notARepository: return String(localized: "Not a git repository", bundle: L10n.bundle)
        case .commandFailed(let msg): return String(localized: "Git command failed: \(msg)", bundle: L10n.bundle)
        }
    }
}
