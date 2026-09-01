import Foundation

enum BlockNode: Hashable {
  indirect case sourceMapped(range: MarkdownSourceRange, block: BlockNode)
  case blockquote(children: [BlockNode])
  case bulletedList(isTight: Bool, items: [RawListItem])
  case numberedList(isTight: Bool, start: Int, items: [RawListItem])
  case taskList(isTight: Bool, items: [RawTaskListItem])
  case codeBlock(fenceInfo: String?, content: String)
  case htmlBlock(content: String)
  case paragraph(content: [InlineNode])
  case heading(level: Int, content: [InlineNode])
  case table(columnAlignments: [RawTableColumnAlignment], rows: [RawTableRow])
  case thematicBreak
}

extension BlockNode {
  static func == (lhs: BlockNode, rhs: BlockNode) -> Bool {
    switch (lhs.unwrapped, rhs.unwrapped) {
    case (.blockquote(let lhsChildren), .blockquote(let rhsChildren)):
      return lhsChildren == rhsChildren
    case (
      .bulletedList(let lhsIsTight, let lhsItems),
      .bulletedList(let rhsIsTight, let rhsItems)
    ):
      return lhsIsTight == rhsIsTight && lhsItems == rhsItems
    case (
      .numberedList(let lhsIsTight, let lhsStart, let lhsItems),
      .numberedList(let rhsIsTight, let rhsStart, let rhsItems)
    ):
      return lhsIsTight == rhsIsTight && lhsStart == rhsStart && lhsItems == rhsItems
    case (
      .taskList(let lhsIsTight, let lhsItems),
      .taskList(let rhsIsTight, let rhsItems)
    ):
      return lhsIsTight == rhsIsTight && lhsItems == rhsItems
    case (.codeBlock(let lhsFenceInfo, let lhsContent), .codeBlock(let rhsFenceInfo, let rhsContent)):
      return lhsFenceInfo == rhsFenceInfo && lhsContent == rhsContent
    case (.htmlBlock(let lhsContent), .htmlBlock(let rhsContent)):
      return lhsContent == rhsContent
    case (.paragraph(let lhsContent), .paragraph(let rhsContent)):
      return lhsContent == rhsContent
    case (
      .heading(let lhsLevel, let lhsContent),
      .heading(let rhsLevel, let rhsContent)
    ):
      return lhsLevel == rhsLevel && lhsContent == rhsContent
    case (.table(let lhsAlignments, let lhsRows), .table(let rhsAlignments, let rhsRows)):
      return lhsAlignments == rhsAlignments && lhsRows == rhsRows
    case (.thematicBreak, .thematicBreak):
      return true
    case (.sourceMapped, _), (_, .sourceMapped), (_, _):
      return false
    }
  }

  func hash(into hasher: inout Hasher) {
    switch self.unwrapped {
    case .blockquote(let children):
      hasher.combine(0)
      hasher.combine(children)
    case .bulletedList(let isTight, let items):
      hasher.combine(1)
      hasher.combine(isTight)
      hasher.combine(items)
    case .numberedList(let isTight, let start, let items):
      hasher.combine(2)
      hasher.combine(isTight)
      hasher.combine(start)
      hasher.combine(items)
    case .taskList(let isTight, let items):
      hasher.combine(3)
      hasher.combine(isTight)
      hasher.combine(items)
    case .codeBlock(let fenceInfo, let content):
      hasher.combine(4)
      hasher.combine(fenceInfo)
      hasher.combine(content)
    case .htmlBlock(let content):
      hasher.combine(5)
      hasher.combine(content)
    case .paragraph(let content):
      hasher.combine(6)
      hasher.combine(content)
    case .heading(let level, let content):
      hasher.combine(7)
      hasher.combine(level)
      hasher.combine(content)
    case .table(let columnAlignments, let rows):
      hasher.combine(8)
      hasher.combine(columnAlignments)
      hasher.combine(rows)
    case .thematicBreak:
      hasher.combine(9)
    case .sourceMapped:
      preconditionFailure("Unwrapped block nodes cannot be source mapped.")
    }
  }

  var sourceRange: MarkdownSourceRange? {
    guard case .sourceMapped(let range, _) = self else { return nil }
    return range
  }

  var unwrapped: BlockNode {
    guard case .sourceMapped(_, let block) = self else { return self }
    return block.unwrapped
  }

  var children: [BlockNode] {
    switch self {
    case .sourceMapped(_, let block):
      return block.children
    case .blockquote(let children):
      return children
    case .bulletedList(_, let items):
      return items.map(\.children).flatMap { $0 }
    case .numberedList(_, _, let items):
      return items.map(\.children).flatMap { $0 }
    case .taskList(_, let items):
      return items.map(\.children).flatMap { $0 }
    default:
      return []
    }
  }

  var isParagraph: Bool {
    guard case .paragraph = self.unwrapped else { return false }
    return true
  }
}

struct RawListItem: Hashable {
  let children: [BlockNode]
}

struct RawTaskListItem: Hashable {
  let isCompleted: Bool
  let children: [BlockNode]
}

enum RawTableColumnAlignment: Character {
  case none = "\0"
  case left = "l"
  case center = "c"
  case right = "r"
}

struct RawTableRow: Hashable {
  let cells: [RawTableCell]
}

struct RawTableCell: Hashable {
  let content: [InlineNode]
}
