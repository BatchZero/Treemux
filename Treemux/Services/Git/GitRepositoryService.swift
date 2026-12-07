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
    /// upstream rev-list queries, and derives `currentBranch` from the matching
    /// worktree entry to avoid spawning a second `git rev-parse` subprocess.
    func inspectMetadata(at path: URL) async throws -> RepositorySnapshot {
        let worktrees = try await listWorktrees(at: path)
        let resolvedPath = path.standardizedFileURL.resolvingSymlinksInPath().path
        let branchFromWorktree = worktrees.first {
            $0.path.standardizedFileURL.resolvingSymlinksInPath().path == resolvedPath
        }?.branch
        let branch: String
        if let branchFromWorktree, !branchFromWorktree.isEmpty {
            branch = branchFromWorktree
        } else {
            branch = try await currentBranch(at: path)
        }
        return RepositorySnapshot(
            currentBranch: branch,
            headCommit: nil,
            worktrees: worktrees,
            status: nil
        )
    }

    // MARK: - Remote (SSH) Operations

    /// Lightweight metadata-only remote inspection (branch + worktrees) via SSH.
    /// Avoids expensive remote `git status --porcelain` working-tree scans on
    /// every 30-second poll and window activation.
    func inspectMetadata(remotePath: String, sshTarget: SSHTarget) async throws -> RepositorySnapshot {
        let script = """
        cd \(remotePath.shellQuoted) && \
        echo __BRANCH__ && git rev-parse --abbrev-ref HEAD && \
        echo __WORKTREE__ && git worktree list --porcelain
        """
        let result = try await runSSH(target: sshTarget, command: script)
        guard result.exitCode == 0 else {
            throw GitError.commandFailed(result.errorOutput)
        }
        return parseRemoteMetadata(result.output)
    }

    /// Parses the combined output of the remote metadata inspection script.
    private func parseRemoteMetadata(_ output: String) -> RepositorySnapshot {
        var branch: String?
        var worktreeOutput = ""

        enum Section { case none, branch, worktree }
        var section: Section = .none

        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            switch line {
            case "__BRANCH__": section = .branch; continue
            case "__WORKTREE__": section = .worktree; continue
            default: break
            }
            switch section {
            case .branch:
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { branch = trimmed }
            case .worktree:
                worktreeOutput.append(contentsOf: line)
                worktreeOutput.append("\n")
            case .none:
                break
            }
        }

        return RepositorySnapshot(
            currentBranch: branch,
            headCommit: nil,
            worktrees: parseWorktreeList(worktreeOutput),
            status: nil
        )
    }

    // MARK: - SSH Helper

    /// Wall-clock ceiling for one remote inspection. `ConnectTimeout` only
    /// bounds the handshake; a remote git that stalls afterwards (hung
    /// network filesystem, dead TCP session) would otherwise hold the whole
    /// remote refresh round, which waits for every workspace before the next
    /// one may start.
    static let remoteCommandTimeout: TimeInterval = 60

    /// Runs a command on a remote host via system SSH. Argument construction
    /// (including ControlMaster connection reuse) is shared with SFTPService
    /// via SSHMultiplexing.
    private func runSSH(target: SSHTarget, command: String) async throws -> CommandResult {
        try await ShellCommandRunner.run(
            "/usr/bin/ssh",
            arguments: SSHMultiplexing.sshArguments(target: target, command: command),
            timeout: Self.remoteCommandTimeout
        )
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
