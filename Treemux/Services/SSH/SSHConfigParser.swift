//
//  SSHConfigParser.swift
//  Treemux
//

import Foundation

/// Parses OpenSSH config files into SSHTarget models via `SSHConfigDocument`
/// (supporting whitespace, tabs, and `Key=Value` directive syntax).
enum SSHConfigParser {

    /// Parse an SSH config file at the given path into a list of SSHTarget.
    static func parse(configPath: String) -> [SSHTarget] {
        let expandedPath = (configPath as NSString).expandingTildeInPath
        guard let contents = try? String(contentsOfFile: expandedPath, encoding: .utf8) else {
            return []
        }
        return parse(contents: contents)
    }

    /// Parse SSH config text content into SSHTarget entries.
    static func parse(contents: String) -> [SSHTarget] {
        let normalized = contents
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return SSHConfigDocument(contents: normalized).allEntries().compactMap { entry in
            let alias = entry.draft.alias
            guard !alias.isEmpty, !alias.contains("*"), !alias.contains("?") else { return nil }
            let resolvedHost = entry.draft.hostName.isEmpty ? alias : entry.draft.hostName
            return SSHTarget(
                host: resolvedHost,
                port: entry.draft.port,
                user: entry.draft.user.isEmpty ? nil : entry.draft.user,
                identityFile: entry.draft.identityFile.isEmpty ? nil : entry.draft.identityFile,
                displayName: alias,
                remotePath: nil
            )
        }
    }
}
