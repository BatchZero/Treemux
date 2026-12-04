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

        let start = Self.sentinel(line: 0, y: inset)
        let endY = normalized.reduce(inset) { max($0, $1.maxY) }
        let end = Self.sentinel(line: CGFloat(self.lineCount), y: endY)
        anchors = [start] + Self.canonicalize(normalized) + [end]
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

        let previousIndex = lastAnchorIndex(atOrBeforeRenderY: renderY)
        if let previousIndex, renderY <= anchors[previousIndex].maxY {
            let anchor = anchors[previousIndex]
            return clamp(
                anchor.startLine + ((renderY - anchor.minY) / anchor.visibleHeight) * anchor.sourceSpan,
                lower: 0,
                upper: CGFloat(lineCount)
            )
        }

        return interpolateRenderGap(renderY, previousIndex: previousIndex, startY: startY, endY: endY)
    }

    func renderY(forSourceLine line: CGFloat) -> CGFloat {
        guard let startY = anchors.first?.minY, let endY = anchors.last?.maxY else {
            return 0
        }

        let sourceLine = clamp(
            line.isFinite ? line : (line.sign == .minus ? 0 : CGFloat(lineCount)),
            lower: 0,
            upper: CGFloat(lineCount)
        )
        if sourceLine <= 0 {
            return startY
        }
        if sourceLine >= CGFloat(lineCount) {
            return endY
        }

        let previousIndex = lastAnchorIndex(atOrBeforeSourceLine: sourceLine)
        if let previousIndex, sourceLine <= anchors[previousIndex].endSourceLine {
            let anchor = anchors[previousIndex]
            return clamp(
                anchor.minY + ((sourceLine - anchor.startLine) / anchor.sourceSpan) * anchor.visibleHeight,
                lower: startY,
                upper: endY
            )
        }

        return interpolateSourceGap(sourceLine, previousIndex: previousIndex, startY: startY, endY: endY)
    }

    private static func sentinel(line: CGFloat, y: CGFloat) -> MarkdownRenderAnchor {
        MarkdownRenderAnchor(startLine: line, endLine: line, minY: y, maxY: y)
    }

    private static func canonicalize(_ anchors: [MarkdownRenderAnchor]) -> [MarkdownRenderAnchor] {
        let ordered = anchors.sorted(by: Self.isPreferredBefore)

        var uniqueRanges: [MarkdownRenderAnchor] = []
        uniqueRanges.reserveCapacity(ordered.count)
        for anchor in ordered {
            if let previous = uniqueRanges.last,
               previous.startLine == anchor.startLine,
               previous.endLine == anchor.endLine {
                continue
            }
            uniqueRanges.append(anchor)
        }

        // `uniqueRanges` has strictly ascending `(startLine, endLine)` pairs:
        // a candidate strictly contained in `container` can only appear either
        // earlier with the same `startLine` (smaller `endLine`) or later with
        // `candidate.startLine <= container.endLine`. Scanning only that bounded
        // window avoids O(N^2) comparisons and keeps `canonical` sorted without
        // a redundant second sort.
        var canonical: [MarkdownRenderAnchor] = []
        canonical.reserveCapacity(uniqueRanges.count)
        let count = uniqueRanges.count
        for i in 0..<count {
            let container = uniqueRanges[i]
            var isContainer = false

            // Check preceding anchors with equal `startLine` (their `endLine` is strictly smaller).
            var back = i - 1
            while back >= 0, uniqueRanges[back].startLine == container.startLine {
                if containsGeometry(container, uniqueRanges[back]) {
                    isContainer = true
                    break
                }
                back -= 1
            }

            if !isContainer {
                var forward = i + 1
                while forward < count {
                    let candidate = uniqueRanges[forward]
                    if candidate.startLine > container.endLine {
                        break
                    }
                    if strictlyContainsSource(container, candidate)
                        && containsGeometry(container, candidate) {
                        isContainer = true
                        break
                    }
                    forward += 1
                }
            }

            guard !isContainer else { continue }
            if let previous = canonical.last,
               (container.startLine < previous.endSourceLine || container.minY < previous.maxY) {
                continue
            }
            canonical.append(container)
        }
        return canonical
    }

    private static func isPreferredBefore(_ lhs: MarkdownRenderAnchor, _ rhs: MarkdownRenderAnchor) -> Bool {
        if lhs.startLine != rhs.startLine {
            return lhs.startLine < rhs.startLine
        }
        if lhs.endLine != rhs.endLine {
            return lhs.endLine < rhs.endLine
        }
        if lhs.visibleHeight != rhs.visibleHeight {
            return lhs.visibleHeight < rhs.visibleHeight
        }
        if lhs.minY != rhs.minY {
            return lhs.minY < rhs.minY
        }
        return lhs.maxY < rhs.maxY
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

    private static func strictlyContainsSource(
        _ container: MarkdownRenderAnchor,
        _ candidate: MarkdownRenderAnchor
    ) -> Bool {
        container.startLine <= candidate.startLine
            && container.endLine >= candidate.endLine
            && (container.startLine < candidate.startLine || container.endLine > candidate.endLine)
    }

    private static func containsGeometry(
        _ container: MarkdownRenderAnchor,
        _ candidate: MarkdownRenderAnchor
    ) -> Bool {
        container.minY <= candidate.minY && container.maxY >= candidate.maxY
    }

    private func lastAnchorIndex(atOrBeforeRenderY renderY: CGFloat) -> Int? {
        upperBoundIndex { anchors[$0].minY <= renderY }
    }

    private func lastAnchorIndex(atOrBeforeSourceLine sourceLine: CGFloat) -> Int? {
        upperBoundIndex { anchors[$0].startLine <= sourceLine }
    }

    private func upperBoundIndex(_ isAtOrBefore: (Int) -> Bool) -> Int? {
        let endIndex = anchors.count - 1
        guard endIndex > 1 else { return nil }

        var lowerBound = 1
        var upperBound = endIndex
        while lowerBound < upperBound {
            let middle = lowerBound + (upperBound - lowerBound) / 2
            if isAtOrBefore(middle) {
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }
        return lowerBound > 1 ? lowerBound - 1 : nil
    }

    private func interpolateRenderGap(
        _ renderY: CGFloat,
        previousIndex: Int?,
        startY: CGFloat,
        endY: CGFloat
    ) -> CGFloat {
        let nextIndex = (previousIndex ?? 0) + 1
        let hasNext = nextIndex < anchors.count - 1
        let previous = previousIndex.map { anchors[$0] }
        let next = hasNext ? anchors[nextIndex] : nil
        let lowerY = previous?.maxY ?? startY
        let upperY = next?.minY ?? endY
        let lowerLine = previous?.endSourceLine ?? 0
        let upperLine = next?.startLine ?? CGFloat(lineCount)

        return clamp(
            interpolate(renderY, from: lowerY, to: upperY, outputFrom: lowerLine, outputTo: upperLine),
            lower: 0,
            upper: CGFloat(lineCount)
        )
    }

    private func interpolateSourceGap(
        _ sourceLine: CGFloat,
        previousIndex: Int?,
        startY: CGFloat,
        endY: CGFloat
    ) -> CGFloat {
        let nextIndex = (previousIndex ?? 0) + 1
        let hasNext = nextIndex < anchors.count - 1
        let previous = previousIndex.map { anchors[$0] }
        let next = hasNext ? anchors[nextIndex] : nil
        let lowerLine = previous?.endSourceLine ?? 0
        let upperLine = next?.startLine ?? CGFloat(lineCount)
        let lowerY = previous?.maxY ?? startY
        let upperY = next?.minY ?? endY

        return clamp(
            interpolate(sourceLine, from: lowerLine, to: upperLine, outputFrom: lowerY, outputTo: upperY),
            lower: startY,
            upper: endY
        )
    }

    private func interpolate(
        _ value: CGFloat,
        from lowerInput: CGFloat,
        to upperInput: CGFloat,
        outputFrom lowerOutput: CGFloat,
        outputTo upperOutput: CGFloat
    ) -> CGFloat {
        guard upperInput > lowerInput else { return upperOutput }
        let progress = (value - lowerInput) / (upperInput - lowerInput)
        return lowerOutput + progress * (upperOutput - lowerOutput)
    }

    private func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        min(max(value, lower), upper)
    }
}
