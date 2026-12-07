//
//  SSHAskpassProtocol.swift
//  Treemux
//
//  Wire contract and prompt classifier shared between `treemux-helper __internal
//  askpass` and the GUI's `SSHAskpassBroker`.
//  Pure Foundation: shared by Treemux, treemux-helper, and TreemuxTests.
//

import Foundation

enum SSHAskpassPromptKind: String, Codable, Equatable, Sendable {
    /// Standard SSH password prompt (`user@host's password:`).
    case password
    /// Private key passphrase (`Enter passphrase for key '...':`).
    case passphrase
    /// 2FA / OTP / TOTP / Duo / keyboard-interactive verification code.
    case verificationCode
    /// First-time host key confirmation (`Are you sure you want to continue connecting (yes/no/[fingerprint])?`).
    case hostKeyConfirm
}

struct SSHAskpassRequest: Codable, Equatable, Sendable {
    var token: String
    var prompt: String
    var hostHint: String?
}

struct SSHAskpassResponse: Codable, Equatable, Sendable {
    var accepted: Bool
    var value: String?
}

enum SSHAskpassClassifier {
    static func classify(prompt: String) -> SSHAskpassPromptKind {
        let lower = prompt.lowercased()
        if lower.contains("continue connecting")
            || lower.contains("authenticity of host")
            || lower.contains("fingerprint")
            || lower.contains("(yes/no") {
            return .hostKeyConfirm
        }
        if lower.contains("passphrase") {
            return .passphrase
        }
        if lower.contains("verification code")
            || lower.contains("one-time")
            || lower.contains("otp")
            || lower.contains("authenticator")
            || lower.contains("2fa")
            || lower.contains("duo")
            || lower.contains("passcode")
            || lower.contains("token code") {
            return .verificationCode
        }
        return .password
    }
}
