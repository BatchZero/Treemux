//
//  PathFormatting.swift
//  Treemux
//

import Foundation

extension String {
    /// Returns a shell-safe single-quoted version of the string.
    nonisolated var shellQuoted: String {
        "'" + replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
