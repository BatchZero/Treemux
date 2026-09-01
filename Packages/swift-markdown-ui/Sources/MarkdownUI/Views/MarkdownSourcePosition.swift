import SwiftUI

public struct MarkdownSourceRange: Hashable, Sendable {
  public let startLine: Int
  public let endLine: Int

  public init(startLine: Int, endLine: Int) {
    self.startLine = max(0, startLine)
    self.endLine = max(self.startLine, endLine)
  }
}

public struct MarkdownSourcePosition: Equatable {
  public let range: MarkdownSourceRange
  public let bounds: CGRect

  public init(range: MarkdownSourceRange, bounds: CGRect) {
    self.range = range
    self.bounds = bounds
  }
}

public struct MarkdownSourcePositionPreferenceKey: PreferenceKey {
  public static let defaultValue: [MarkdownSourcePosition] = []

  public static func reduce(
    value: inout [MarkdownSourcePosition],
    nextValue: () -> [MarkdownSourcePosition]
  ) {
    value.append(contentsOf: nextValue())
  }
}

enum MarkdownSourcePositionCoordinateSpace {
  static let name = "MarkdownSourcePosition"
}
