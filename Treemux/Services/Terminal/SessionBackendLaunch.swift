//
//  SessionBackendLaunch.swift
//  Treemux
//

import Foundation

// MARK: - Terminal command definition

struct TerminalCommandDefinition: Hashable {
    var executablePath: String
    var arguments: [String]
    var displayName: String
}

// MARK: - Terminal launch configuration

struct TerminalLaunchConfiguration: Hashable {
    var workingDirectory: String
    var environment: [String: String]
    var command: TerminalCommandDefinition
    var backendConfiguration: SessionBackendConfiguration
    /// Set when `command` is `treemux-helper attach <id>`: the daemon session
    /// this surface is attached to (nil for directly spawned processes).
    var daemonSessionID: UUID? = nil

    /// Returns the full command string suitable for passing to Ghostty.
    var ghosttyCommand: String {
        ([command.executablePath] + command.arguments)
            .map(\.shellQuoted)
            .joined(separator: " ")
    }
}

// MARK: - Launch configuration factory

extension SessionBackendConfiguration {
    /// Creates a launch configuration from the backend configuration.
    func makeLaunchConfiguration(
        preferredWorkingDirectory: String,
        baseEnvironment: [String: String],
        remoteTmuxSession: String? = nil
    ) -> TerminalLaunchConfiguration {
        switch self {
        case .localShell(let local):
            let command = TerminalCommandDefinition(
                executablePath: local.shellPath,
                arguments: local.arguments,
                displayName: URL(fileURLWithPath: local.shellPath).lastPathComponent
            )
            let prepared = TreemuxGhosttyShellIntegration.prepare(
                command: command,
                environment: baseEnvironment
            )
            return TerminalLaunchConfiguration(
                workingDirectory: preferredWorkingDirectory,
                environment: prepared.environment,
                command: prepared.command,
                backendConfiguration: self
            )

        case .ssh(let configuration):
            var sshArgs = configuration.sshArguments()

            // Enable tmux title reporting so remote tmux sessions can be
            // detected via terminal title changes (Pattern 3 in detectTmux).
            let tmuxInject = "tmux set-option -g set-titles on 2>/dev/null;"

            let hasRemoteCommand = configuration.remoteCommand.map {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            } ?? false

            if let remoteTmuxSession, !hasRemoteCommand {
                // L2 remote persistence (research report §6.8): the pane runs
                // inside a treemux-managed tmux session on the server.
                sshArgs.insert("-t", at: 0)
                sshArgs.append(RemoteTmuxPolicy.remoteCommand(
                    sessionName: remoteTmuxSession,
                    workingDirectory: preferredWorkingDirectory.isEmpty ? nil : preferredWorkingDirectory
                ))
                return TerminalLaunchConfiguration(
                    workingDirectory: NSHomeDirectory(),
                    environment: baseEnvironment,
                    command: TerminalCommandDefinition(
                        executablePath: "/usr/bin/ssh",
                        arguments: sshArgs,
                        displayName: configuration.target.displayName
                    ),
                    backendConfiguration: self
                )
            }

            if hasRemoteCommand {
                // Prefix the user's remote command with tmux set-titles injection.
                let lastIdx = sshArgs.count - 1
                sshArgs[lastIdx] = "\(tmuxInject) \(sshArgs[lastIdx])"
                if !sshArgs.contains("-t") {
                    sshArgs.insert("-t", at: 0)
                }
            } else if !preferredWorkingDirectory.isEmpty,
                      preferredWorkingDirectory != NSHomeDirectory() {
                let escaped = preferredWorkingDirectory
                    .replacingOccurrences(of: "'", with: "'\\''")
                // Force PTY allocation since we're passing a remote command
                sshArgs.insert("-t", at: 0)
                sshArgs.append("\(tmuxInject) cd '\(escaped)' && exec $SHELL -l")
            } else {
                // Plain SSH — inject set-titles before login shell
                sshArgs.insert("-t", at: 0)
                sshArgs.append("\(tmuxInject) exec $SHELL -l")
            }

            return TerminalLaunchConfiguration(
                workingDirectory: NSHomeDirectory(),
                environment: baseEnvironment,
                command: TerminalCommandDefinition(
                    executablePath: "/usr/bin/ssh",
                    arguments: sshArgs,
                    displayName: configuration.target.displayName
                ),
                backendConfiguration: self
            )

        case .daemonCommand(let daemon):
            // Direct-spawn fallback for a daemon-created session (used only
            // when the daemon is disabled or unavailable). The environment
            // recorded at spawn time already carries TERM / shell integration.
            let command = TerminalCommandDefinition(
                executablePath: daemon.executable,
                arguments: daemon.arguments,
                displayName: daemon.displayName
            )
            return TerminalLaunchConfiguration(
                workingDirectory: daemon.workingDirectory ?? preferredWorkingDirectory,
                environment: daemon.environment,
                command: command,
                backendConfiguration: self
            )

        case .tmuxAttach(let configuration):
            // Build an ssh+tmux or local tmux attach command.
            var arguments: [String] = []
            var executablePath: String

            if configuration.isRemote, let sshTarget = configuration.sshTarget {
                executablePath = "/usr/bin/ssh"
                var sshArgs: [String] = []
                if sshTarget.port != 22 {
                    sshArgs.append(contentsOf: ["-p", String(sshTarget.port)])
                }
                if let identityFile = sshTarget.identityFile, !identityFile.isEmpty {
                    sshArgs.append(contentsOf: ["-i", identityFile])
                }
                let destination: String
                if let user = sshTarget.user {
                    destination = "\(user)@\(sshTarget.host)"
                } else {
                    destination = sshTarget.host
                }
                // Force PTY allocation since we're running a remote command
                sshArgs.insert("-t", at: 0)
                sshArgs.append(destination)

                var tmuxCmd = "tmux attach-session -t \(configuration.sessionName.shellQuoted)"
                if let windowIndex = configuration.windowIndex {
                    tmuxCmd += " -t \(configuration.sessionName.shellQuoted):\(windowIndex)"
                }
                sshArgs.append(tmuxCmd)
                arguments = sshArgs
            } else {
                // Use the user's login shell to ensure tmux is found in PATH
                // (Homebrew installs tmux outside the default GUI app PATH).
                let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
                executablePath = shell
                var tmuxCmd = "exec tmux attach-session -t \(configuration.sessionName.shellQuoted)"
                if let windowIndex = configuration.windowIndex {
                    tmuxCmd = "exec tmux attach-session -t \(configuration.sessionName.shellQuoted):\(windowIndex)"
                }
                arguments = ["--login", "-c", tmuxCmd]
            }

            return TerminalLaunchConfiguration(
                workingDirectory: NSHomeDirectory(),
                environment: baseEnvironment,
                command: TerminalCommandDefinition(
                    executablePath: executablePath,
                    arguments: arguments,
                    displayName: "tmux: \(configuration.sessionName)"
                ),
                backendConfiguration: self
            )
        }
    }

    /// A human-readable display name for this backend.
    var displayName: String {
        switch self {
        case .localShell:
            return "Local shell"
        case .ssh(let config):
            return config.target.displayName
        case .tmuxAttach(let config):
            return "tmux: \(config.sessionName)"
        case .daemonCommand(let backend):
            return backend.displayName
        }
    }
}

// MARK: - SSH argument builder

extension SSHSessionConfig {
    /// `-p port` / `-i identity` for the target (no destination).
    var sshIdentityArguments: [String] {
        var arguments: [String] = []
        if target.port != 22 {
            arguments.append(contentsOf: ["-p", String(target.port)])
        }
        if let identityFile = target.identityFile, !identityFile.isEmpty {
            arguments.append(contentsOf: ["-i", identityFile])
        }
        return arguments
    }
}

private extension SSHSessionConfig {
    func sshArguments() -> [String] {
        var arguments: [String] = []
        if target.port != 22 {
            arguments.append(contentsOf: ["-p", String(target.port)])
        }
        if let identityFile = target.identityFile, !identityFile.isEmpty {
            arguments.append(contentsOf: ["-i", identityFile])
        }
        let destination: String
        if let user = target.user {
            destination = "\(user)@\(target.host)"
        } else {
            destination = target.host
        }
        arguments.append(destination)
        if let remoteCommand, !remoteCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            arguments.append(remoteCommand)
        }
        return arguments
    }
}
