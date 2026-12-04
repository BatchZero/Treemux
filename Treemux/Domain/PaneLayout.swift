//
//  PaneLayout.swift
//  Treemux
//

import CoreGraphics
import Foundation

// MARK: - Split axis

enum SplitAxis: String, Codable {
    case horizontal
    case vertical
}

enum PaneDropZone: Equatable {
    case center
    case left
    case right
    case top
    case bottom

    static func resolve(location: CGPoint, in size: CGSize) -> PaneDropZone {
        guard size.width > 0, size.height > 0 else { return .center }
        let horizontalPosition = (location.x / size.width - 0.5) * 2
        let verticalPosition = (location.y / size.height - 0.5) * 2

        if abs(horizontalPosition) <= 0.5, abs(verticalPosition) <= 0.5 {
            return .center
        }
        if abs(horizontalPosition) > abs(verticalPosition) {
            return horizontalPosition < 0 ? .left : .right
        }
        return verticalPosition < 0 ? .top : .bottom
    }
}

/// Outer edge of the entire split canvas, creating a full-height or full-width
/// root split when a dragged pane is dropped along the canvas perimeter.
enum PaneRootEdge: String, Equatable, CaseIterable {
    case left
    case right
    case top
    case bottom

    var axis: SplitAxis {
        switch self {
        case .left, .right: return .horizontal
        case .top, .bottom: return .vertical
        }
    }

    var placement: PaneSplitPlacement {
        switch self {
        case .left, .top: return .before
        case .right, .bottom: return .after
        }
    }
}

/// Concrete target inside the split canvas for a pane drag operation.
enum PaneCanvasDropTarget: Equatable {
    case pane(paneID: UUID, zone: PaneDropZone)
    case rootEdge(PaneRootEdge)
}

/// Resolved drop target paired with its preview rectangle in canvas coordinates.
struct PaneDropResolution: Equatable {
    let target: PaneCanvasDropTarget
    let previewRect: CGRect
}

// MARK: - Pane leaf

struct PaneLeaf: Codable, Equatable, Hashable {
    let paneID: UUID
}

// MARK: - Split node

struct PaneSplitNode: Codable, Equatable, Hashable {
    var id: UUID
    var axis: SplitAxis
    var fraction: Double
    var first: SessionLayoutNode
    var second: SessionLayoutNode
    /// True once the user has explicitly dragged this divider or resized it via
    /// keyboard. Autobalance preserves manual ratios until reset or balanced.
    var isFractionManual: Bool

    static let minimumFraction: Double = 0.12
    static let maximumFraction: Double = 0.88

    init(
        id: UUID = UUID(),
        axis: SplitAxis,
        fraction: Double = 0.5,
        first: SessionLayoutNode,
        second: SessionLayoutNode,
        isFractionManual: Bool = false
    ) {
        self.id = id
        self.axis = axis
        self.fraction = fraction
        self.first = first
        self.second = second
        self.isFractionManual = isFractionManual
    }

    enum CodingKeys: String, CodingKey {
        case id, axis, fraction, first, second, isFractionManual
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        axis = try container.decode(SplitAxis.self, forKey: .axis)
        fraction = try container.decode(Double.self, forKey: .fraction)
        first = try container.decode(SessionLayoutNode.self, forKey: .first)
        second = try container.decode(SessionLayoutNode.self, forKey: .second)
        isFractionManual = try container.decodeIfPresent(Bool.self, forKey: .isFractionManual) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(axis, forKey: .axis)
        try container.encode(fraction, forKey: .fraction)
        try container.encode(first, forKey: .first)
        try container.encode(second, forKey: .second)
        if isFractionManual {
            try container.encode(isFractionManual, forKey: .isFractionManual)
        }
    }

    var clampedFraction: Double {
        Self.clampFraction(fraction)
    }

    static func clampFraction(_ value: Double) -> Double {
        min(max(value, Self.minimumFraction), Self.maximumFraction)
    }
}

// MARK: - Layout tree

indirect enum SessionLayoutNode: Codable, Equatable, Hashable {
    case pane(PaneLeaf)
    case split(PaneSplitNode)

    /// Number of leaf panes in this layout tree without allocating an array.
    var paneCount: Int {
        switch self {
        case .pane:
            return 1
        case .split(let node):
            return node.first.paneCount + node.second.paneCount
        }
    }

    /// Returns all pane IDs in left-to-right / top-to-bottom order.
    var paneIDs: [UUID] {
        var result: [UUID] = []
        collectPaneIDs(into: &result)
        return result
    }

    private func collectPaneIDs(into result: inout [UUID]) {
        switch self {
        case .pane(let leaf):
            result.append(leaf.paneID)
        case .split(let node):
            node.first.collectPaneIDs(into: &result)
            node.second.collectPaneIDs(into: &result)
        }
    }

    /// Returns the first pane ID in traversal order.
    var firstPaneID: UUID? {
        switch self {
        case .pane(let leaf):
            return leaf.paneID
        case .split(let split):
            return split.first.firstPaneID ?? split.second.firstPaneID
        }
    }

    /// Returns the last pane ID in traversal order.
    var lastPaneID: UUID? {
        switch self {
        case .pane(let leaf):
            return leaf.paneID
        case .split(let split):
            return split.second.lastPaneID ?? split.first.lastPaneID
        }
    }

    /// Chooses the split axis that divides the longer dimension of a pane.
    static func bestFitAxis(for size: CGSize) -> SplitAxis {
        size.width >= size.height ? .horizontal : .vertical
    }

    /// Number of contiguous slots along `axis`. A nested split on the same axis
    /// sums both branches so 3+ panes in one row/column divide space evenly; an
    /// orthogonal split counts as a single block along `axis`.
    func slotCount(along axis: SplitAxis) -> Int {
        switch self {
        case .pane:
            return 1
        case .split(let splitNode):
            guard splitNode.axis == axis else { return 1 }
            return splitNode.first.slotCount(along: axis) + splitNode.second.slotCount(along: axis)
        }
    }

    /// Splits the pane with the given ID, inserting a new pane along the specified axis.
    mutating func split(
        paneID: UUID,
        axis: SplitAxis,
        newPaneID: UUID,
        fraction: Double = 0.5,
        placement: PaneSplitPlacement = .after
    ) -> Bool {
        switch self {
        case .pane(let leaf):
            guard leaf.paneID == paneID else { return false }
            let existing = SessionLayoutNode.pane(PaneLeaf(paneID: paneID))
            let inserted = SessionLayoutNode.pane(PaneLeaf(paneID: newPaneID))
            self = .split(
                PaneSplitNode(
                    axis: axis,
                    fraction: fraction,
                    first: placement == .before ? inserted : existing,
                    second: placement == .before ? existing : inserted
                )
            )
            return true
        case .split(var splitNode):
            if splitNode.first.split(
                paneID: paneID,
                axis: axis,
                newPaneID: newPaneID,
                fraction: fraction,
                placement: placement
            ) {
                self = .split(splitNode)
                return true
            }
            if splitNode.second.split(
                paneID: paneID,
                axis: axis,
                newPaneID: newPaneID,
                fraction: fraction,
                placement: placement
            ) {
                self = .split(splitNode)
                return true
            }
            return false
        }
    }

    /// Updates the fraction of the split node with the given ID.
    mutating func updateFraction(splitID: UUID, fraction: Double, markManual: Bool = true) -> Bool {
        switch self {
        case .pane:
            return false
        case .split(var splitNode):
            if splitNode.id == splitID {
                splitNode.fraction = PaneSplitNode.clampFraction(fraction)
                if markManual {
                    splitNode.isFractionManual = true
                }
                self = .split(splitNode)
                return true
            }
            if splitNode.first.updateFraction(splitID: splitID, fraction: fraction, markManual: markManual) {
                self = .split(splitNode)
                return true
            }
            if splitNode.second.updateFraction(splitID: splitID, fraction: fraction, markManual: markManual) {
                self = .split(splitNode)
                return true
            }
            return false
        }
    }

    /// Clears the manual override on `splitID` and restores its balanced ratio
    /// based on contiguous same-axis slot weights.
    mutating func resetSplitFraction(splitID: UUID) -> Bool {
        switch self {
        case .pane:
            return false
        case .split(var splitNode):
            if splitNode.id == splitID {
                splitNode.isFractionManual = false
                let firstSlots = splitNode.first.slotCount(along: splitNode.axis)
                let secondSlots = splitNode.second.slotCount(along: splitNode.axis)
                splitNode.fraction = PaneSplitNode.clampFraction(
                    Double(firstSlots) / Double(max(firstSlots + secondSlots, 1))
                )
                self = .split(splitNode)
                return true
            }
            if splitNode.first.resetSplitFraction(splitID: splitID) {
                self = .split(splitNode)
                return true
            }
            if splitNode.second.resetSplitFraction(splitID: splitID) {
                self = .split(splitNode)
                return true
            }
            return false
        }
    }

    /// Removes the pane with the given ID, collapsing the parent split.
    mutating func removePane(_ id: UUID) {
        guard let updated = removingPane(id) else { return }
        self = updated
    }

    /// Repositions an existing pane relative to another pane.
    /// A center drop swaps the two leaves; an edge drop removes the source
    /// leaf, collapses its old parent, then splits the target on that edge.
    mutating func rearrangePane(
        _ paneID: UUID,
        relativeTo targetPaneID: UUID,
        dropZone: PaneDropZone
    ) -> Bool {
        guard paneID != targetPaneID else { return false }
        let existingPaneIDs = paneIDs
        guard existingPaneIDs.contains(paneID), existingPaneIDs.contains(targetPaneID) else {
            return false
        }

        if dropZone == .center {
            self = swappingPaneIDs(paneID, targetPaneID)
            return true
        }

        let axis: SplitAxis
        let placement: PaneSplitPlacement
        switch dropZone {
        case .center:
            return false
        case .left:
            axis = .horizontal
            placement = .before
        case .right:
            axis = .horizontal
            placement = .after
        case .top:
            axis = .vertical
            placement = .before
        case .bottom:
            axis = .vertical
            placement = .after
        }

        var updated = self
        updated.removePane(paneID)
        guard updated.split(
            paneID: targetPaneID,
            axis: axis,
            newPaneID: paneID,
            placement: placement
        ) else {
            return false
        }
        self = updated
        return true
    }

    /// Moves an existing pane out of its current position and wraps the remaining
    /// tree in a new root split along `edge`, giving the pane full width or height.
    mutating func rearrangePane(
        _ paneID: UUID,
        toRootEdge edge: PaneRootEdge
    ) -> Bool {
        let existingPaneIDs = paneIDs
        guard existingPaneIDs.count >= 2, existingPaneIDs.contains(paneID) else {
            return false
        }

        guard let remaining = removingPane(paneID) else { return false }
        let movedLeaf = SessionLayoutNode.pane(PaneLeaf(paneID: paneID))
        let remainingSlots = remaining.slotCount(along: edge.axis)
        let fraction: Double
        if edge.placement == .before {
            fraction = PaneSplitNode.clampFraction(1.0 / Double(1 + remainingSlots))
        } else {
            fraction = PaneSplitNode.clampFraction(Double(remainingSlots) / Double(1 + remainingSlots))
        }

        self = .split(
            PaneSplitNode(
                axis: edge.axis,
                fraction: fraction,
                first: edge.placement == .before ? movedLeaf : remaining,
                second: edge.placement == .before ? remaining : movedLeaf
            )
        )
        return true
    }

    /// Rebalances split fractions along each axis using slot weights so N panes
    /// in a row or column divide space into 1/N shares. When `respectingManual`
    /// is true, dividers explicitly dragged by the user keep their proportions.
    mutating func autobalance(respectingManual: Bool) {
        switch self {
        case .pane:
            return
        case .split(var splitNode):
            splitNode.first.autobalance(respectingManual: respectingManual)
            splitNode.second.autobalance(respectingManual: respectingManual)

            if !respectingManual {
                splitNode.isFractionManual = false
            }

            if !respectingManual || !splitNode.isFractionManual {
                let firstSlots = splitNode.first.slotCount(along: splitNode.axis)
                let secondSlots = splitNode.second.slotCount(along: splitNode.axis)
                splitNode.fraction = PaneSplitNode.clampFraction(
                    Double(firstSlots) / Double(max(firstSlots + secondSlots, 1))
                )
            }
            self = .split(splitNode)
        }
    }

    /// Equalizes all split fractions across the entire layout tree and clears
    /// manual divider overrides.
    mutating func equalizeSplits() {
        autobalance(respectingManual: false)
    }

    /// Resizes the nearest split containing the pane in the given direction.
    mutating func resizeSplit(containing paneID: UUID, toward direction: PaneFocusDirection, amount: UInt16) -> Bool {
        let axis: SplitAxis = switch direction {
        case .left, .right: .horizontal
        case .up, .down: .vertical
        }
        guard let splitID = nearestSplitID(containing: paneID, axis: axis) else { return false }
        let rawDelta = max(Double(amount), 1) / 320
        let delta = min(max(rawDelta, 0.02), 0.16)
        switch direction {
        case .left, .up:
            return adjustFraction(splitID: splitID, delta: -delta)
        case .right, .down:
            return adjustFraction(splitID: splitID, delta: delta)
        }
    }

    /// Navigate to the next or previous pane from the current pane.
    func paneID(in direction: SplitDirection, from currentID: UUID) -> UUID? {
        let ids = paneIDs
        guard let index = ids.firstIndex(of: currentID) else { return nil }
        switch direction {
        case .next:
            let nextIndex = (index + 1) % ids.count
            return ids[nextIndex]
        case .previous:
            let prevIndex = (index - 1 + ids.count) % ids.count
            return ids[prevIndex]
        }
    }

    /// Navigate to the pane in a specific direction (left/right/up/down).
    func paneID(in direction: PaneFocusDirection, from paneID: UUID) -> UUID? {
        guard let path = pathToPane(paneID) else { return nil }
        for step in path.reversed() {
            switch direction {
            case .left:
                if step.axis == .horizontal, step.side == .second {
                    return step.sibling.lastPaneID
                }
            case .right:
                if step.axis == .horizontal, step.side == .first {
                    return step.sibling.firstPaneID
                }
            case .up:
                if step.axis == .vertical, step.side == .second {
                    return step.sibling.lastPaneID
                }
            case .down:
                if step.axis == .vertical, step.side == .first {
                    return step.sibling.firstPaneID
                }
            }
        }
        return nil
    }

    // MARK: - Private helpers

    fileprivate func removingPane(_ paneID: UUID) -> SessionLayoutNode? {
        switch self {
        case .pane(let leaf):
            return leaf.paneID == paneID ? nil : self
        case .split(let split):
            let first = split.first.removingPane(paneID)
            let second = split.second.removingPane(paneID)

            switch (first, second) {
            case (nil, nil):
                return nil
            case (.some(let remaining), nil):
                return remaining
            case (nil, .some(let remaining)):
                return remaining
            case (.some(let firstNode), .some(let secondNode)):
                return .split(
                    PaneSplitNode(
                        id: split.id,
                        axis: split.axis,
                        fraction: split.fraction,
                        first: firstNode,
                        second: secondNode,
                        isFractionManual: split.isFractionManual
                    )
                )
            }
        }
    }

    private func swappingPaneIDs(_ firstPaneID: UUID, _ secondPaneID: UUID) -> SessionLayoutNode {
        switch self {
        case .pane(let leaf):
            if leaf.paneID == firstPaneID {
                return .pane(PaneLeaf(paneID: secondPaneID))
            }
            if leaf.paneID == secondPaneID {
                return .pane(PaneLeaf(paneID: firstPaneID))
            }
            return self
        case .split(let split):
            return .split(PaneSplitNode(
                id: split.id,
                axis: split.axis,
                fraction: split.fraction,
                first: split.first.swappingPaneIDs(firstPaneID, secondPaneID),
                second: split.second.swappingPaneIDs(firstPaneID, secondPaneID),
                isFractionManual: split.isFractionManual
            ))
        }
    }

    private enum PathSide {
        case first
        case second
    }

    private struct PathStep {
        var splitID: UUID
        var axis: SplitAxis
        var side: PathSide
        var sibling: SessionLayoutNode
    }

    private func pathToPane(_ paneID: UUID) -> [PathStep]? {
        switch self {
        case .pane(let leaf):
            return leaf.paneID == paneID ? [] : nil
        case .split(let split):
            if let nested = split.first.pathToPane(paneID) {
                return [PathStep(splitID: split.id, axis: split.axis, side: .first, sibling: split.second)] + nested
            }
            if let nested = split.second.pathToPane(paneID) {
                return [PathStep(splitID: split.id, axis: split.axis, side: .second, sibling: split.first)] + nested
            }
            return nil
        }
    }

    private mutating func adjustFraction(splitID: UUID, delta: Double) -> Bool {
        switch self {
        case .pane:
            return false
        case .split(var splitNode):
            if splitNode.id == splitID {
                splitNode.fraction = PaneSplitNode.clampFraction(splitNode.fraction + delta)
                splitNode.isFractionManual = true
                self = .split(splitNode)
                return true
            }
            if splitNode.first.adjustFraction(splitID: splitID, delta: delta) {
                self = .split(splitNode)
                return true
            }
            if splitNode.second.adjustFraction(splitID: splitID, delta: delta) {
                self = .split(splitNode)
                return true
            }
            return false
        }
    }

    private func nearestSplitID(containing paneID: UUID, axis: SplitAxis) -> UUID? {
        pathToPane(paneID)?
            .reversed()
            .first(where: { $0.axis == axis })?
            .splitID
    }
}

// MARK: - Layout geometry & canvas-level drop resolution

/// Pure geometry helpers shared between `SplitNodeView` rendering, best-fit
/// split orientation, and canvas-level drag-and-drop hit testing.
enum PaneLayoutGeometry {
    static let minimumHorizontalPaneLength: CGFloat = 120
    static let minimumVerticalPaneLength: CGFloat = 90
    static let defaultDividerThickness: CGFloat = 8
    static let rootEdgeBandWidth: CGFloat = 20
    static let previewInset: CGFloat = 4

    /// Computes child lengths along one axis for a split node, matching the
    /// exact allocation rendered by `SplitNodeBranchView`.
    static func splitChildLengths(
        availableLength: CGFloat,
        fraction: Double,
        minimumChildLength: CGFloat
    ) -> (first: CGFloat, second: CGFloat) {
        let clampedAvailable = max(availableLength, 1)
        let clampedFraction = PaneSplitNode.clampFraction(fraction)
        if clampedAvailable <= minimumChildLength * 2 {
            let first = clampedAvailable * clampedFraction
            return (first, max(clampedAvailable - first, 0))
        }
        let rawFirst = clampedAvailable * clampedFraction
        let first = min(max(rawFirst, minimumChildLength), clampedAvailable - minimumChildLength)
        return (first, clampedAvailable - first)
    }

    /// Computes each pane leaf's frame within `bounds` (in the same coordinate
    /// space as `bounds`).
    static func paneFrames(
        for node: SessionLayoutNode,
        in bounds: CGRect,
        dividerThickness: CGFloat = defaultDividerThickness
    ) -> [UUID: CGRect] {
        var result: [UUID: CGRect] = [:]
        collectPaneFrames(for: node, in: bounds, dividerThickness: dividerThickness, into: &result)
        return result
    }

    /// Resolves a canvas-coordinate drag point to either a perimeter root-edge
    /// drop or a target pane's 5-zone drop, along with its 1:1 preview frame.
    static func resolveDropTarget(
        at point: CGPoint,
        in canvasBounds: CGRect,
        layout: SessionLayoutNode,
        draggedPaneID: UUID,
        dividerThickness: CGFloat = defaultDividerThickness,
        rootEdgeMargin: CGFloat = rootEdgeBandWidth
    ) -> PaneDropResolution? {
        guard canvasBounds.width > 0, canvasBounds.height > 0 else { return nil }
        let ids = layout.paneIDs
        guard ids.count >= 2, ids.contains(draggedPaneID) else { return nil }

        // Allow a slight 4pt forgiveness outside the canvas border so dragging
        // right to the edge of the window still hits the root edge cleanly.
        let hitBounds = canvasBounds.insetBy(dx: -4, dy: -4)
        guard hitBounds.contains(point) else { return nil }

        // 1. Perimeter root-edge band (full-height / full-width root split).
        if let rootEdge = resolveRootEdge(
            at: point,
            in: canvasBounds,
            layout: layout,
            draggedPaneID: draggedPaneID,
            margin: rootEdgeMargin
        ) {
            let preview = rootEdgePreviewRect(
                edge: rootEdge,
                in: canvasBounds,
                layout: layout,
                draggedPaneID: draggedPaneID,
                dividerThickness: dividerThickness
            )
            return PaneDropResolution(target: .rootEdge(rootEdge), previewRect: preview)
        }

        // 2. Per-pane 5-zone hit test (center = swap, edges = 50% split).
        let frames = paneFrames(for: layout, in: canvasBounds, dividerThickness: dividerThickness)
        let clampedPoint = CGPoint(
            x: min(max(point.x, canvasBounds.minX), canvasBounds.maxX - 0.5),
            y: min(max(point.y, canvasBounds.minY), canvasBounds.maxY - 0.5)
        )

        guard let (targetPaneID, targetFrame) = frames.first(where: { $0.value.contains(clampedPoint) })
            ?? nearestPane(to: clampedPoint, in: frames) else {
            return nil
        }

        // Hovering over the dragged pane itself cancels the drop preview.
        guard targetPaneID != draggedPaneID else { return nil }

        let localPoint = CGPoint(
            x: clampedPoint.x - targetFrame.minX,
            y: clampedPoint.y - targetFrame.minY
        )
        let zone = PaneDropZone.resolve(location: localPoint, in: targetFrame.size)
        let preview = panePreviewRect(for: zone, in: targetFrame, dividerThickness: dividerThickness)
        return PaneDropResolution(
            target: .pane(paneID: targetPaneID, zone: zone),
            previewRect: preview
        )
    }

    // MARK: - Private geometry helpers

    private static func collectPaneFrames(
        for node: SessionLayoutNode,
        in bounds: CGRect,
        dividerThickness: CGFloat,
        into result: inout [UUID: CGRect]
    ) {
        switch node {
        case .pane(let leaf):
            result[leaf.paneID] = bounds
        case .split(let split):
            switch split.axis {
            case .horizontal:
                let available = max(bounds.width - dividerThickness, 1)
                let (firstWidth, secondWidth) = splitChildLengths(
                    availableLength: available,
                    fraction: split.clampedFraction,
                    minimumChildLength: minimumHorizontalPaneLength
                )
                let firstRect = CGRect(
                    x: bounds.minX,
                    y: bounds.minY,
                    width: firstWidth,
                    height: bounds.height
                )
                let secondRect = CGRect(
                    x: bounds.minX + firstWidth + dividerThickness,
                    y: bounds.minY,
                    width: secondWidth,
                    height: bounds.height
                )
                collectPaneFrames(for: split.first, in: firstRect, dividerThickness: dividerThickness, into: &result)
                collectPaneFrames(for: split.second, in: secondRect, dividerThickness: dividerThickness, into: &result)
            case .vertical:
                let available = max(bounds.height - dividerThickness, 1)
                let (firstHeight, secondHeight) = splitChildLengths(
                    availableLength: available,
                    fraction: split.clampedFraction,
                    minimumChildLength: minimumVerticalPaneLength
                )
                let firstRect = CGRect(
                    x: bounds.minX,
                    y: bounds.minY,
                    width: bounds.width,
                    height: firstHeight
                )
                let secondRect = CGRect(
                    x: bounds.minX,
                    y: bounds.minY + firstHeight + dividerThickness,
                    width: bounds.width,
                    height: secondHeight
                )
                collectPaneFrames(for: split.first, in: firstRect, dividerThickness: dividerThickness, into: &result)
                collectPaneFrames(for: split.second, in: secondRect, dividerThickness: dividerThickness, into: &result)
            }
        }
    }

    private static func resolveRootEdge(
        at point: CGPoint,
        in bounds: CGRect,
        layout: SessionLayoutNode,
        draggedPaneID: UUID,
        margin: CGFloat
    ) -> PaneRootEdge? {
        // Root-edge drops shine with 3+ panes (creating a full-width / full-height
        // column or row across nested splits). With 2 panes, only offer the
        // orthogonal perimeter edges so dragging onto the sibling's outer edge
        // stays predictable.
        let effectiveHorizontalMargin = min(margin, bounds.width * 0.10)
        let effectiveVerticalMargin = min(margin, bounds.height * 0.10)

        let distances: [(PaneRootEdge, CGFloat, CGFloat)] = [
            (.left, point.x - bounds.minX, effectiveHorizontalMargin),
            (.right, bounds.maxX - point.x, effectiveHorizontalMargin),
            (.top, point.y - bounds.minY, effectiveVerticalMargin),
            (.bottom, bounds.maxY - point.y, effectiveVerticalMargin),
        ]

        guard let closest = distances
            .filter({ $0.1 <= $0.2 })
            .min(by: { $0.1 < $1.1 }) else {
            return nil
        }

        let edge = closest.0
        if layout.paneIDs.count == 2 {
            // For 2 panes, a root edge along the same axis as the sole split is
            // identical to a normal pane edge drop; only trigger root edge on
            // the orthogonal axis (e.g., dragging top/bottom in a side-by-side layout).
            if case .split(let rootSplit) = layout, rootSplit.axis == edge.axis {
                return nil
            }
        }

        // Avoid triggering a root edge if the dragged pane already occupies that
        // exact full edge at the root of the tree.
        if case .split(let rootSplit) = layout, rootSplit.axis == edge.axis {
            let matchingBranch = edge.placement == .before ? rootSplit.first : rootSplit.second
            if case .pane(let leaf) = matchingBranch, leaf.paneID == draggedPaneID {
                return nil
            }
        }

        return edge
    }

    private static func rootEdgePreviewRect(
        edge: PaneRootEdge,
        in bounds: CGRect,
        layout: SessionLayoutNode,
        draggedPaneID: UUID,
        dividerThickness: CGFloat
    ) -> CGRect {
        let remainingSlots = layout.removingPane(draggedPaneID)?.slotCount(along: edge.axis) ?? 1
        let share = min(max(1.0 / CGFloat(1 + remainingSlots), 0.22), 0.48)
        let inset = previewInset

        switch edge {
        case .left:
            let width = max((bounds.width - dividerThickness) * share, 48)
            return CGRect(x: bounds.minX, y: bounds.minY, width: width, height: bounds.height)
                .insetBy(dx: inset, dy: inset)
        case .right:
            let width = max((bounds.width - dividerThickness) * share, 48)
            return CGRect(x: bounds.maxX - width, y: bounds.minY, width: width, height: bounds.height)
                .insetBy(dx: inset, dy: inset)
        case .top:
            let height = max((bounds.height - dividerThickness) * share, 48)
            return CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: height)
                .insetBy(dx: inset, dy: inset)
        case .bottom:
            let height = max((bounds.height - dividerThickness) * share, 48)
            return CGRect(x: bounds.minX, y: bounds.maxY - height, width: bounds.width, height: height)
                .insetBy(dx: inset, dy: inset)
        }
    }

    private static func panePreviewRect(
        for zone: PaneDropZone,
        in targetFrame: CGRect,
        dividerThickness: CGFloat
    ) -> CGRect {
        let inset = previewInset

        switch zone {
        case .center:
            return targetFrame.insetBy(dx: inset, dy: inset)
        case .left:
            let width = max((targetFrame.width - dividerThickness) * 0.5, 24)
            return CGRect(
                x: targetFrame.minX,
                y: targetFrame.minY,
                width: width,
                height: targetFrame.height
            ).insetBy(dx: inset, dy: inset)
        case .right:
            let width = max((targetFrame.width - dividerThickness) * 0.5, 24)
            return CGRect(
                x: targetFrame.maxX - width,
                y: targetFrame.minY,
                width: width,
                height: targetFrame.height
            ).insetBy(dx: inset, dy: inset)
        case .top:
            let height = max((targetFrame.height - dividerThickness) * 0.5, 24)
            return CGRect(
                x: targetFrame.minX,
                y: targetFrame.minY,
                width: targetFrame.width,
                height: height
            ).insetBy(dx: inset, dy: inset)
        case .bottom:
            let height = max((targetFrame.height - dividerThickness) * 0.5, 24)
            return CGRect(
                x: targetFrame.minX,
                y: targetFrame.maxY - height,
                width: targetFrame.width,
                height: height
            ).insetBy(dx: inset, dy: inset)
        }
    }

    private static func nearestPane(to point: CGPoint, in frames: [UUID: CGRect]) -> (UUID, CGRect)? {
        frames.min { lhs, rhs in
            squaredDistance(from: point, to: lhs.value) < squaredDistance(from: point, to: rhs.value)
        }
    }

    private static func squaredDistance(from point: CGPoint, to rect: CGRect) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx * dx + dy * dy
    }
}

// MARK: - Direction

enum SplitDirection {
    case next
    case previous
}
