//
//  SidebarContainerView.swift
//  Treemux

import AppKit
import SwiftUI

/// Container that holds the NSScrollView + NSOutlineView.
final class SidebarContainerView: NSView {
    let outlineView = SidebarOutlineView()
    private let scrollView = NSScrollView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        outlineView.headerView = nil
        outlineView.rowSizeStyle = .default
        outlineView.rowHeight = 28
        outlineView.indentationPerLevel = 16
        outlineView.floatsGroupRows = false
        // Selection is painted by the SwiftUI row content (raised face, see
        // SidebarNodeRow.swift); AppKit must not draw its own highlight.
        outlineView.selectionHighlightStyle = .none
        outlineView.focusRingType = .none
        outlineView.backgroundColor = .clear
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        // Rows touch: the selection face is inset 2pt vertically inside its
        // row (see `SidebarRowHighlight`), which is the visual gap. A non-zero
        // intercell spacing would add a second gap on top of it.
        outlineView.intercellSpacing = NSSize(width: 0, height: 0)
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        // Keep the drag session alive after the pointer leaves Treemux so the
        // table-view delegate receives the drag-ended callback for a desktop
        // drop and can turn it into a detached window.
        outlineView.setDraggingSourceOperationMask(.move, forLocal: false)
        outlineView.draggingDestinationFeedbackStyle = .gap

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column

        scrollView.documentView = outlineView
        addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func reloadOutlineData() { outlineView.reloadData() }
}
