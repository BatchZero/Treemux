//
//  SessionBackend.swift
//  Treemux
//

import Foundation

// MARK: - Local shell configuration

struct LocalShellConfig: Codable, Hashable {
    let shellPath: String
    let arguments: [String]

    /// Returns a configuration using the user's default shell.
    static func defaultShell() -> LocalShellConfig {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return LocalShellConfig(shellPath: shell, arguments: ["--login"])
    }
}

// MARK: - SSH session configuration

struct SSHSessionConfig: Codable, Hashable {
    let target: SSHTarget
    let remoteCommand: String?
}

// MARK: - Tmux attach configuration

struct TmuxAttachConfig: Codable, Hashable {
    let sessionName: String
    let windowIndex: Int?
    let isRemote: Bool
    let sshTarget: SSHTarget?
}

// MARK: - Session backend configuration

enum SessionBackendConfiguration: Codable, Hashable {
    case localShell(LocalShellConfig)
    case ssh(SSHSessionConfig)
    case tmuxAttach(TmuxAttachConfig)
    /// A raw command originally spawned through the session daemon (typically a
    /// background session that was re-attached into a new tab). Carries the
    /// exact executable / argv / environment so the pane can be recreated.
    case daemonCommand(DaemonSpawnBackend)

    /// Returns the appropriate default backend for the given SSH target.
    /// SSH target present → SSH session; nil → local shell.
    static func defaultBackend(for sshTarget: SSHTarget?) -> SessionBackendConfiguration {
        if let target = sshTarget {
            return .ssh(SSHSessionConfig(target: target, remoteCommand: nil))
        }
        return .localShell(LocalShellConfig.defaultShell())
    }

    private enum CodingKeys: String, CodingKey {
        case type
    }

    private enum BackendType: String, Codable {
        case localShell, ssh, tmuxAttach, daemonCommand
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .localShell(let config):
            try container.encode(BackendType.localShell, forKey: .type)
            try config.encode(to: encoder)
        case .ssh(let config):
            try container.encode(BackendType.ssh, forKey: .type)
            try config.encode(to: encoder)
        case .tmuxAttach(let config):
            try container.encode(BackendType.tmuxAttach, forKey: .type)
            try config.encode(to: encoder)
        case .daemonCommand(let backend):
            try container.encode(BackendType.daemonCommand, forKey: .type)
            try backend.encode(to: encoder)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(BackendType.self, forKey: .type)
        switch type {
        case .localShell:
            self = .localShell(try LocalShellConfig(from: decoder))
        case .ssh:
            self = .ssh(try SSHSessionConfig(from: decoder))
        case .tmuxAttach:
            self = .tmuxAttach(try TmuxAttachConfig(from: decoder))
        case .daemonCommand:
            self = .daemonCommand(try DaemonSpawnBackend(from: decoder))
        }
    }
}

// MARK: - Reconnect backend resolution

enum ReconnectBackendResolver {
    static func resolve(
        originalBackend: SessionBackendConfiguration,
        detectedTmuxSession: String?
    ) -> SessionBackendConfiguration {
        guard let sessionName = detectedTmuxSession,
              !sessionName.isEmpty,
              sessionName != "tmux" else {
            return originalBackend
        }

        switch originalBackend {
        case .localShell:
            return .tmuxAttach(TmuxAttachConfig(
                sessionName: sessionName,
                windowIndex: nil,
                isRemote: false,
                sshTarget: nil
            ))
        case .ssh(let config):
            return .tmuxAttach(TmuxAttachConfig(
                sessionName: sessionName,
                windowIndex: nil,
                isRemote: true,
                sshTarget: config.target
            ))
        case .tmuxAttach, .daemonCommand:
            return originalBackend
        }
    }

    static func shellFallback(
        for backend: SessionBackendConfiguration
    ) -> SessionBackendConfiguration {
        guard case .tmuxAttach(let config) = backend else { return backend }
        if config.isRemote, let target = config.sshTarget {
            return .ssh(SSHSessionConfig(target: target, remoteCommand: nil))
        }
        return .localShell(LocalShellConfig.defaultShell())
    }
}
