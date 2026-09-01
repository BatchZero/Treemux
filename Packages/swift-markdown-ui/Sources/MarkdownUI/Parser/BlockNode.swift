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
