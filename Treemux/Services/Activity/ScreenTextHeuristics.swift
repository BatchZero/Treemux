//
//  ScreenTextHeuristics.swift
//  Treemux
//

import Foundation

/// Last-resort state inference from the text visible in the viewport. This is the
/// only state signal available for tmux / remote sessions without OSC 7501, so
/// the rules mirror the literal strings observed in the AI CLIs (appendix A.6).
/// Results must be debounced by the caller (`SessionActivityEngine` does).
enum ScreenTextHeuristics {

    /// Number of trailing non-empty lines taken into account.
    static let inspectedLineCount = 30

    /// Case-insensitive substrings meaning "waiting for the user".
    static let blockedPatterns: [String] = [
        "Do you want to proceed?",
        "Action Required",
        "Permission required",
        "(Y)es/(N)o",
        "Allow once",
        "Trust this folder?",
        "tell Claude what to do",
        "No, and tell Claude what to do differently",
        "Yes, allow once",
        "Do you trust the files in this folder",
    ]

    /// Case-insensitive substrings meaning "the agent is busy".
    static let workingPatterns: [String] = [
        "esc to interrupt",
        "esc again to interrupt",
        "Working (",
        "Thinking",
        "esc to cancel",
        "esc cancel",
        "(esc to cancel",
        "Reconnecting to server",
        "Compacting context",
    ]

    /// Same patterns, lowercased once for matching.
    private static let blockedPatternsLowercased = blockedPatterns.map { $0.lowercased() }
    private static let workingPatternsLowercased = workingPatterns.map { $0.lowercased() }

    /// Classifies the last lines of the viewport. Returns `nil` when nothing matches.
    /// `blocked` wins over `working` when both appear. Only the last
    /// `inspectedLineCount` non-empty lines are inspected; matching is case-insensitive.
    static func classify(lines: [String]) -> AgentState? {
        let tail = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(inspectedLineCount)
            .map { $0.lowercased() }
        guard !tail.isEmpty else { return nil }
        if tail.contains(where: { line in blockedPatternsLowercased.contains { line.contains($0) } }) {
            return .blocked
        }
        if tail.contains(where: { line in workingPatternsLowercased.contains { line.contains($0) } }) {
            return .working
        }
        return nil
    }
}
