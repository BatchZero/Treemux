//
//  FileSubTabBarView.swift
//  Treemux

import SwiftUI

/// Horizontal bar of sub-tabs inside a file-browser tab. Each entry corresponds
/// to a `SubTabRuntime` on the controller. Tabs are chips (design spec §5.2):
/// transparent by default, a `hover` fill while hovered, and a `selected` fill
/// on the active tab — no underline. Preview (unpinned) tabs render their title
/// in italic. Hover reveals a close affordance; right-click exposes copy-path
/// and close-set commands; drag reorders.
///
/// The 1pt bottom hairline is applied by the host (`FileViewerPanelView`).
struct FileSubTabBarView: View {
    @Environment(ThemeManager.self) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let controller: FileBrowserTabController
    @State private var hoveredID: UUID?
    @State private var draggedID: UUID?
    @Namespace private var subTabSliderNamespace
    @State private var viewportWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var scrollPosition = ScrollPosition()
    @State private var liveScrollX: CGFloat = 0

    /// Chips may shrink further than main tabs (design spec §5.2: 22pt chips).
    static let minChipWidth: CGFloat = 88

    private var maxScrollX: CGFloat { max(0, contentWidth - viewportWidth) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            // Same content-adaptive mechanism as the main tab bar: chips at
            // their ideal width, shrunk proportionally (never under the
            // minimum) once the bar overflows, then horizontal scroll.
            AdaptiveTabBarLayout(
                availableWidth: viewportWidth - Spacing.p8 * 2,
                minTabWidth: Self.minChipWidth,
                maxTabWidth: TabBarLayout.maxTabWidth,
                spacing: Spacing.p2
            ) {
                ForEach(controller.subTabs) { tab in
                    SubTabButton(
                        tab: tab,
                        isActive: tab.id == controller.activeSubTabID,
                        isHovered: hoveredID == tab.id,
                        isDirty: dirtyState(for: tab),
                        sliderNamespace: subTabSliderNamespace,
                        onSelect: {
                            withAnimation(Motion.adaptive(Motion.indicator, reduceMotion: reduceMotion)) {
                                controller.activateSubTab(tab.id)
                            }
                        },
                        onClose: { controller.closeSubTab(tab.id) },
                        onCopyAbsolute: {
                            controller.copyPath(tab.path, mode: .absolute)
                            TreemuxToastCenter.shared.show(String(localized: "Copied absolute path", bundle: L10n.bundle))
                        },
                        onCopyRelative: {
                            controller.copyPath(tab.path, mode: .relative)
                            TreemuxToastCenter.shared.show(String(localized: "Copied relative path", bundle: L10n.bundle))
                        },
                        onPin: { controller.pinActiveSubTab() },
                        onCloseOthers: { closeAllExcept(tab.id) },
                        onCloseAll: { closeAll() }
                    )
                    .onHover { hoveredID = $0 ? tab.id : nil }
                    .onDrag {
                        draggedID = tab.id
                        return NSItemProvider(object: tab.id.uuidString as NSString)
                    }
                    .onDrop(of: [.text], delegate: SubTabDropDelegate(
                        targetID: tab.id,
                        controller: controller,
                        draggedID: $draggedID,
                        animatesReorder: !reduceMotion
                    ))
                }
            }
            .padding(.horizontal, Spacing.p8)
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: TabBarContentWidthKey.self, value: g.size.width)
                }
            )
        }
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
            liveScrollX = x
        }
        .background(
            GeometryReader { g in
                Color.clear.preference(key: TabBarViewportWidthKey.self, value: g.size.width)
            }
        )
        .onPreferenceChange(TabBarViewportWidthKey.self) { viewportWidth = $0 }
        .onPreferenceChange(TabBarContentWidthKey.self) { contentWidth = $0 }
        .overlay(
            ScrollWheelHorizontalRedirect { deltaY in
                // Wheel down scrolls toward the trailing edge. Sign/step
                // calibrated during GUI smoke; flip the sign if inverted.
                let target = min(max(liveScrollX - deltaY * 3, 0), maxScrollX)
                scrollPosition.scrollTo(x: target)
            }
        )
        .frame(height: 32)
        .background(theme.paneBackground)
    }

    private func dirtyState(for tab: SubTabRuntime) -> Bool {
        if case .text(_, _, _, let dirty) = tab.openFile { return dirty }
        return false
    }

    private func closeAllExcept(_ id: UUID) {
        let toClose = controller.subTabs.filter { $0.id != id }.map(\.id)
        toClose.forEach(controller.closeSubTab)
    }

    private func closeAll() {
        controller.subTabs.map(\.id).forEach(controller.closeSubTab)
    }
}

// MARK: - Drop delegate

private struct SubTabDropDelegate: DropDelegate {
    let targetID: UUID
    let controller: FileBrowserTabController
    @Binding var draggedID: UUID?
    /// false under Reduce Motion: the reorder applies without the spring.
    var animatesReorder = true

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let from = draggedID,
              from != targetID,
              let i = controller.subTabs.firstIndex(where: { $0.id == from }),
              let j = controller.subTabs.firstIndex(where: { $0.id == targetID }) else { return }
        withAnimation(animatesReorder ? Motion.reorder : nil) {
            controller.reorderSubTabs(
                from: IndexSet(integer: i),
                to: j > i ? j + 1 : j
            )
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

// MARK: - Sub-tab button

/// A 22pt chip (r6 continuous). Selected = `selected` fill + medium `textPrimary`
/// title; hover = `hover` fill; no accent stripe. Width is content-adaptive
/// within `FileSubTabBarView.minChipWidth…TabBarLayout.maxTabWidth`.
private struct SubTabButton: View {
    @Environment(ThemeManager.self) private var theme
    let tab: SubTabRuntime
    let isActive: Bool
    let isHovered: Bool
    let isDirty: Bool
    let sliderNamespace: Namespace.ID
    let onSelect: () -> Void
    let onClose: () -> Void
    let onCopyAbsolute: () -> Void
    let onCopyRelative: () -> Void
    let onPin: () -> Void
    let onCloseOthers: () -> Void
    let onCloseAll: () -> Void

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Radius.sm, style: .continuous) }

    /// Close affordance is revealed on hover and stays visible on the active chip.
    private var showsClose: Bool { isHovered || isActive }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: Spacing.p4) {
                Image(systemName: iconName)
                    .font(DesignFonts.glyph(11))
                    .foregroundStyle(isActive ? theme.textPrimary : theme.textSecondary)
                Text(URL(fileURLWithPath: tab.path).lastPathComponent)
                    .font(isActive ? DesignFonts.dataRowMedium : DesignFonts.dataRow)
                    .italic(!tab.isPinned)
                    .foregroundStyle(isActive ? theme.textPrimary : theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // Dirty dot morphs cleanly into the close × on hover.
                ZStack {
                    if isDirty && !isHovered {
                        Circle()
                            .fill(theme.accentColor)
                            .frame(width: 6, height: 6)
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(DesignFonts.glyph(10, weight: .semibold))
                                .foregroundStyle(theme.textSecondary)
                                .frame(width: 14, height: 14)
                                .contentShape(Rectangle().inset(by: -2))
                        }
                        .buttonStyle(.plain)
                        .opacity(showsClose ? 1 : 0)
                        .allowsHitTesting(showsClose)
                    }
                }
                .frame(width: 14, height: 14)
                .animation(Motion.hoverAnimation(showsClose), value: showsClose)
                .animation(Motion.hover, value: isDirty)
            }
            .padding(.horizontal, Spacing.p8)
            .frame(height: 24)
            .background {
                ZStack {
                    shape
                        .fill(theme.hoverColor)
                        .opacity(isHovered && !isActive ? 1 : 0)
                        .animation(Motion.hoverAnimation(isHovered), value: isHovered)
                    if isActive {
                        shape
                            .fill(theme.raisedColor)
                            .overlay(
                                TopSpecularHighlight(
                                    cornerRadius: Radius.sm,
                                    highlightColor: theme.innerHighlightColor
                                )
                            )
                            .overlay(shape.strokeBorder(theme.hairlineColor, lineWidth: 0.75))
                            .shadow(
                                color: theme.isDarkAppearance ? .clear : Shadow.selection.color,
                                radius: theme.isDarkAppearance ? 0 : Shadow.selection.radius,
                                y: theme.isDarkAppearance ? 0 : Shadow.selection.y
                            )
                            .matchedGeometryEffect(id: "active-subtab-chip", in: sliderNamespace)
                    }
                }
            }
            .clipShape(shape)
        }
        .buttonStyle(.plain)
        .frame(minWidth: FileSubTabBarView.minChipWidth, maxWidth: TabBarLayout.maxTabWidth)
        .contextMenu {
            Button(LocalizedStringKey("Copy Absolute Path")) { onCopyAbsolute() }
            Button(LocalizedStringKey("Copy Relative Path")) { onCopyRelative() }
            Divider()
            if !tab.isPinned {
                Button(LocalizedStringKey("Pin Tab")) { onPin() }
            }
            Button(LocalizedStringKey("Close Tab")) { onClose() }
            Button(LocalizedStringKey("Close Other Tabs")) { onCloseOthers() }
            Button(LocalizedStringKey("Close All Tabs")) { onCloseAll() }
        }
    }

    private var iconName: String {
        switch FileTypeClassifier.classifyByName(tab.path) {
        case .text: return "doc.text"
        case .image: return "photo"
        case .quickLook: return "doc.richtext"
        case .binary, .unknown: return "doc"
        }
    }
}
