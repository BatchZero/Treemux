import MarkdownUI
import SwiftUI

struct MarkdownRenderAnchor: Equatable {
    let startLine: CGFloat
    let endLine: CGFloat
    let minY: CGFloat
    let maxY: CGFloat

    var sourceSpan: CGFloat {
        max(1, endLine - startLine + 1)
    }

    var endSourceLine: CGFloat {
        startLine + sourceSpan
    }

    var visibleHeight: CGFloat {
        maxY - minY
    }
}

struct MarkdownRenderSourceMap: Equatable {
    let anchors: [MarkdownRenderAnchor]
    let lineCount: Int

    var isUsable: Bool {
        lineCount > 0 && anchors.count >= 3 && anchors.contains { $0.visibleHeight > 0 }
    }

    init(positions: [MarkdownSourcePosition], lineCount: Int, topInset: CGFloat) {
        self.lineCount = max(0, lineCount)

        let inset = topInset.isFinite ? max(0, topInset) : 0
        let normalized = positions.compactMap { position -> MarkdownRenderAnchor? in
            let bounds = position.bounds
            guard bounds.origin.x.isFinite,
                  bounds.origin.y.isFinite,
                  bounds.size.width.isFinite,
                  bounds.size.height.isFinite,
                  bounds.size.width > 0,
                  bounds.size.height > 0 else {
                return nil
            }

            let minY = bounds.minY + inset
            let maxY = bounds.maxY + inset
            guard minY.isFinite, maxY.isFinite, minY >= inset, minY < maxY else {
                return nil
            }

            return MarkdownRenderAnchor(
                startLine: CGFloat(position.range.startLine),
                endLine: CGFloat(position.range.endLine),
                minY: minY,
                maxY: maxY
            )
        }
        .sorted(by: Self.isOrderedBefore)

        let start = Self.sentinel(line: 0, y: inset)
        let endY = normalized.map(\.maxY).max() ?? inset
        let end = Self.sentinel(line: CGFloat(self.lineCount), y: endY)
        anchors = [start] + normalized + [end]
    }

    func sourceLine(forRenderY y: CGFloat) -> CGFloat {
        guard lineCount > 0, let startY = anchors.first?.minY, let endY = anchors.last?.maxY else {
            return 0
        }

        let renderY = clamp(y.isFinite ? y : (y.sign == .minus ? startY : endY), lower: startY, upper: endY)
        if renderY <= startY {
            return 0
        }
        if renderY >= endY {
            return CGFloat(lineCount)
        }

        let visible = anchors.filter { $0.visibleHeight > 0 }
        if let anchor = preferred(visible.filter { $0.minY <= renderY && renderY <= $0.maxY }) {
            return clamp(
                anchor.startLine + ((renderY - anchor.minY) / anchor.visibleHeight) * anchor.sourceSpan,
                lower: 0,
                upper: CGFloat(lineCount)
            )
        }

        let previous = visible
            .filter { $0.maxY < renderY }
            .max(by: { $0.maxY < $1.maxY })
        let next = visible
            .filter { $0.minY > renderY }
            .min(by: { $0.minY < $1.minY })

        return interpolateRenderGap(renderY, previous: previous, next: next)
    }

    func renderY(forSourceLine line: CGFloat) -> CGFloat {
        guard let startY = anchors.first?.minY, let endY = anchors.last?.maxY else {
            return 0
        }

        let sourceLine = clamp(line.isFinite ? line : (line.sign == .minus ? 0 : CGFloat(lineCount)), lower: 0, upper: CGFloat(lineCount))
        if sourceLine <= 0 {
            return startY
        }
        if sourceLine >= CGFloat(lineCount) {
            return endY
        }

        let visible = anchors.filter { $0.visibleHeight > 0 }
        let exactMatches = visible.filter { $0.startLine <= sourceLine && sourceLine <= $0.endLine }
        let extendedMatches = visible.filter { $0.startLine <= sourceLine && sourceLine <= $0.endSourceLine }
        if let anchor = preferred(exactMatches.isEmpty ? extendedMatches : exactMatches) {
            return clamp(
                anchor.minY + ((sourceLine - anchor.startLine) / anchor.sourceSpan) * anchor.visibleHeight,
                lower: startY,
                upper: endY
            )
        }

        let previous = visible
            .filter { $0.endSourceLine < sourceLine }
            .max(by: { $0.endSourceLine < $1.endSourceLine })
        let next = visible
            .filter { $0.startLine > sourceLine }
            .min(by: { $0.startLine < $1.startLine })

        return interpolateSourceGap(sourceLine, previous: previous, next: next, startY: startY, endY: endY)
    }

    private static func sentinel(line: CGFloat, y: CGFloat) -> MarkdownRenderAnchor {
        MarkdownRenderAnchor(startLine: line, endLine: line, minY: y, maxY: y)
    }

    private static func isOrderedBefore(_ lhs: MarkdownRenderAnchor, _ rhs: MarkdownRenderAnchor) -> Bool {
        if lhs.startLine != rhs.startLine {
            return lhs.startLine < rhs.startLine
        }
        if lhs.endLine != rhs.endLine {
            return lhs.endLine < rhs.endLine
        }
        if lhs.minY != rhs.minY {
            return lhs.minY < rhs.minY
        }
        return lhs.maxY < rhs.maxY
    }

    private func preferred(_ candidates: [MarkdownRenderAnchor]) -> MarkdownRenderAnchor? {
        candidates.min { lhs, rhs in
            if lhs.sourceSpan != rhs.sourceSpan {
                return lhs.sourceSpan < rhs.sourceSpan
            }
            if lhs.visibleHeight != rhs.visibleHeight {
                return lhs.visibleHeight < rhs.visibleHeight
            }
            if lhs.startLine != rhs.startLine {
                return lhs.startLine < rhs.startLine
            }
            return lhs.minY < rhs.minY
        }
    }

    private func interpolateRenderGap(
        _ renderY: CGFloat,
        previous: MarkdownRenderAnchor?,
        next: MarkdownRenderAnchor?
    ) -> CGFloat {
        switch (previous, next) {
        case let (previous?, next?):
            let progress = (renderY - previous.maxY) / (next.minY - previous.maxY)
            return clamp(
                previous.endSourceLine + progress * (next.startLine - previous.endSourceLine),
                lower: 0,
                upper: CGFloat(lineCount)
            )
        case let (previous?, nil):
            return clamp(previous.endSourceLine, lower: 0, upper: CGFloat(lineCount))
        case let (nil, next?):
            return clamp(next.startLine, lower: 0, upper: CGFloat(lineCount))
        case (nil, nil):
            return 0
        }
    }

    private func interpolateSourceGap(
        _ sourceLine: CGFloat,
        previous: MarkdownRenderAnchor?,
        next: MarkdownRenderAnchor?,
        startY: CGFloat,
        endY: CGFloat
    ) -> CGFloat {
        switch (previous, next) {
        case let (previous?, next?):
            let progress = (sourceLine - previous.endSourceLine) / (next.startLine - previous.endSourceLine)
            return clamp(previous.maxY + progress * (next.minY - previous.maxY), lower: startY, upper: endY)
        case let (previous?, nil):
            return previous.maxY
        case let (nil, next?):
            return next.minY
        case (nil, nil):
            return startY
        }
    }

    private func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}
