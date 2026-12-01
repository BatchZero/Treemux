//
//  SidebarRowView.swift
//  Treemux

import AppKit

/// Row view for the sidebar outline. It deliberately draws nothing: the
/// selection and hover highlights are SwiftUI layers inside the cell content
/// (see `SidebarRowHighlight` in SidebarNodeRow.swift) and the outline view
/// runs with `selectionHighlightStyle = .none`. The subclass is kept so the
/// coordinator's `rowViewForItem` can still hand AppKit a dedicated row type.
final class SidebarRowView: NSTableRowView {}
