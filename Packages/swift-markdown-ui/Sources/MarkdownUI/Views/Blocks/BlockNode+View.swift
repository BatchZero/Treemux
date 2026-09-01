import SwiftUI

extension BlockNode: View {
  var body: some View {
    switch self {
    case .sourceMapped(let range, let block):
      SourceMappedBlockView(range: range, content: AnyView(block))
    case .blockquote(let children):
      BlockquoteView(children: children)
    case .bulletedList(let isTight, let items):
      BulletedListView(isTight: isTight, items: items)
    case .numberedList(let isTight, let start, let items):
      NumberedListView(isTight: isTight, start: start, items: items)
    case .taskList(let isTight, let items):
      TaskListView(isTight: isTight, items: items)
    case .codeBlock(let fenceInfo, let content):
      CodeBlockView(fenceInfo: fenceInfo, content: content)
    case .htmlBlock(let content):
      ParagraphView(content: content)
    case .paragraph(let content):
      ParagraphView(content: content)
    case .heading(let level, let content):
      HeadingView(level: level, content: content)
    case .table(let columnAlignments, let rows):
      if #available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) {
        TableView(columnAlignments: columnAlignments, rows: rows)
      }
    case .thematicBreak:
      ThematicBreakView()
    }
  }
}

private struct SourceMappedBlockView: View {
  let range: MarkdownSourceRange
  let content: AnyView

  var body: some View {
    self.content.background {
      GeometryReader { proxy in
        Color.clear.preference(
          key: MarkdownSourcePositionPreferenceKey.self,
          value: [
            MarkdownSourcePosition(
              range: self.range,
              bounds: proxy.frame(in: .named(MarkdownSourcePositionCoordinateSpace.name))
            )
          ]
        )
      }
    }
  }
}
