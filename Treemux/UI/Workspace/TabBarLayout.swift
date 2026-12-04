//
//  TabBarLayout.swift
//  Treemux
//

import SwiftUI

/// Tab sizing shared by the workspace tab bar and the file sub-tab bar. Pure
/// so the width math is unit-testable.
///
/// Model (user decision 2026-12: tabs are always the same width): every tab
/// takes an equal share of the bar, clamped to `minTabWidth…maxTabWidth`.
/// When the tabs plus their gaps no longer fit, all tabs shrink by the same
/// proportion — never below `minTabWidth`; past that point the bar scrolls
/// horizontally. (A content-adaptive model was tried first; titles of
/// different lengths made the tabs look mismatched.)
enum TabBarLayout {
    /// Smallest a main tab may shrink to before the bar overflows into horizontal scroll.
    static let minTabWidth: CGFloat = 96
    /// Largest a main tab grows to when there is spare room.
    static let maxTabWidth: CGFloat = 240

    /// Equal share of `available` for `count` tabs, clamped to the range.
    static func uniformWidth(
        count: Int,
        available: CGFloat,
        min: CGFloat = minTabWidth,
        max: CGFloat = maxTabWidth
    ) -> CGFloat {
        guard count > 0 else { return max }
        guard available > 0 else { return max }
        return Swift.min(Swift.max(available / CGFloat(count), min), max)
    }
    /// Widest a fill item (the lone-pane cwd label) grows to. Unlike tabs it
    /// only ever takes leftover strip width, never room a tab could use.
    static let maxFillWidth: CGFloat = 280

    /// Resolves the laid-out width of each tab.
    ///
    /// - Parameters:
    ///   - ideals: Each tab's ideal width, already clamped to the min/max range.
    ///   - available: Width the tabs and their gaps may occupy. `<= 0` means
    ///     unmeasured: every tab keeps its ideal width.
    ///   - spacing: Gap between neighbouring items. Gaps are fixed costs and
    ///     are never shrunk.
    ///   - minWidth: Floor for every tab once shrinking starts.
    /// - Returns: One width per ideal, in order. The widths plus gaps exceed
    ///   `available` only once every tab sits at `minWidth` (the scroll case).
    static func resolveWidths(
        ideals: [CGFloat],
        available: CGFloat,
        spacing: CGFloat,
        minWidth: CGFloat = minTabWidth
    ) -> [CGFloat] {
        guard !ideals.isEmpty else { return [] }
        let gaps = spacing * CGFloat(ideals.count - 1)
        let idealSum = ideals.reduce(0, +)
        guard available > gaps, available < idealSum + gaps, idealSum > 0 else {
            return ideals
        }

        // Water-fill: tabs that would drop below the floor are pinned there
        // and the remaining budget is re-divided among the rest, so the bar
        // only starts scrolling once every tab really is at its minimum.
        var widths = [CGFloat](repeating: minWidth, count: ideals.count)
        var flexible = Array(ideals.indices)
        var budget = available - gaps
        while !flexible.isEmpty {
            let flexibleIdealSum = flexible.reduce(0) { $0 + ideals[$1] }
            guard flexibleIdealSum > 0 else { break }
            let scale = budget / flexibleIdealSum
            let pinned = flexible.filter { ideals[$0] * scale < minWidth }
            if pinned.isEmpty {
                for index in flexible { widths[index] = ideals[index] * scale }
                break
            }
            flexible.removeAll { pinned.contains($0) }
            budget -= CGFloat(pinned.count) * minWidth
            if budget <= 0 { break }
        }
        return widths
    }
}

/// Marks which subviews of `AdaptiveTabBarLayout` are tabs (shrinkable) and
/// which are fixed chrome (group icons, hairlines). Everything is a tab unless
/// tagged otherwise with `.layoutValue(key: TabBarItemKey.self, value: false)`.
struct TabBarItemKey: LayoutValueKey {
    static let defaultValue = true
}

/// Marks a strip item that only takes the width left over after the tabs and
/// fixed chrome have been sized (the lone-pane cwd label). It never shrinks a
/// tab and collapses to zero width once the tabs already overflow.
struct TabBarFillItemKey: LayoutValueKey {
    static let defaultValue = false
}

/// Horizontal strip layout that applies `TabBarLayout`: tabs at their ideal
/// width, shrunk proportionally once the strip overflows `availableWidth`,
/// with chrome kept at its natural width. Lives inside a horizontal
/// `ScrollView`, which proposes an unbounded width, so the caller passes the
/// measured viewport width in `availableWidth` to drive the shrink decision.
struct AdaptiveTabBarLayout: Layout {
    /// Width the items may fill; `<= 0` means unmeasured (everything ideal).
    var availableWidth: CGFloat
    var minTabWidth: CGFloat = TabBarLayout.minTabWidth
    var maxTabWidth: CGFloat = TabBarLayout.maxTabWidth
    var spacing: CGFloat = Spacing.p2
    /// Every tab the same width (an equal share of the bar). Content-adaptive
    /// sizing is kept for callers that opt out.
    var uniform: Bool = true

    struct Cache {
        var widths: [CGFloat] = []
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        // Recomputed every pass in a single subview measurement sweep so each
        // subview's `sizeThatFits(.unspecified)` is queried at most once.
        let (widths, height) = measureLayout(subviews)
        cache.widths = widths
        cache.height = height
        let width = widths.reduce(0, +) + spacing * CGFloat(max(widths.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let widths = cache.widths.count == subviews.count ? cache.widths : measureLayout(subviews).widths
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: widths[index], height: bounds.height)
            )
            x += widths[index] + spacing
        }
    }

    /// One width per subview plus the max subview height in a single measurement pass:
    /// chrome at its natural width, tabs through `TabBarLayout.resolveWidths` with the
    /// chrome and gaps taken out first, fill items with whatever is left (up to `TabBarLayout.maxFillWidth`).
    private func measureLayout(_ subviews: Subviews) -> (widths: [CGFloat], height: CGFloat) {
        var ideals: [CGFloat] = []
        ideals.reserveCapacity(subviews.count)
        var fixed: [Int: CGFloat] = [:]
        var fills: [Int: CGFloat] = [:]
        var maxHeight: CGFloat = 0

        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if size.height > maxHeight { maxHeight = size.height }
            if subviews[index][TabBarFillItemKey.self] {
                fills[index] = min(size.width, TabBarLayout.maxFillWidth)
            } else if subviews[index][TabBarItemKey.self] {
                ideals.append(min(max(size.width, minTabWidth), maxTabWidth))
            } else {
                fixed[index] = size.width
            }
        }

        // Tabs are sized as if the fill items took no room; only the remainder
        // goes to them, in strip order.
        let gaps = spacing * CGFloat(max(subviews.count - 1, 0))
        let fixedWidth = fixed.values.reduce(0, +)
        if uniform, !ideals.isEmpty {
            let width = TabBarLayout.uniformWidth(
                count: ideals.count,
                available: availableWidth - fixedWidth - gaps,
                min: minTabWidth,
                max: maxTabWidth
            )
            ideals = Array(repeating: width, count: ideals.count)
        }
        let resolved = TabBarLayout.resolveWidths(
            ideals: ideals,
            available: availableWidth - fixedWidth - gaps,
            spacing: 0,
            minWidth: minTabWidth
        )
        let measured = availableWidth > 0
        var leftover = max(0, availableWidth - fixedWidth - gaps - resolved.reduce(0, +))

        var widths: [CGFloat] = []
        widths.reserveCapacity(subviews.count)
        var tabIndex = 0
        for index in subviews.indices {
            if let width = fixed[index] {
                widths.append(width)
            } else if let ideal = fills[index] {
                let width = measured ? min(leftover, ideal) : ideal
                leftover -= width
                widths.append(width)
            } else {
                widths.append(resolved[tabIndex])
                tabIndex += 1
            }
        }
        return (widths, maxHeight)
    }
}

/// Reports the natural width of a bar's tab content (the inner strip plus its
/// insets) so the bar can compute how far it can scroll horizontally.
struct TabBarContentWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Reports the scroll viewport width of a tab bar.
struct TabBarViewportWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
