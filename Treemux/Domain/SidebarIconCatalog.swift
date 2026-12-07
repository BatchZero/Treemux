//
//  SidebarIconCatalog.swift
//  Treemux
//

import Foundation

enum SidebarIconCatalog {
    struct Symbol: Hashable, Identifiable {
        let title: String
        let systemName: String

        var id: String { systemName }
    }

    static let symbols: [Symbol] = [
        Symbol(title: "Branch", systemName: "arrow.triangle.branch"),
        Symbol(title: "Terminal", systemName: "terminal.fill"),
        Symbol(title: "Folder", systemName: "folder.fill"),
        Symbol(title: "Tray", systemName: "tray.full.fill"),
        Symbol(title: "Double Tray", systemName: "tray.2.fill"),
        Symbol(title: "Shipping Box", systemName: "shippingbox.fill"),
        Symbol(title: "Shipping Ring", systemName: "shippingbox.circle.fill"),
        Symbol(title: "Cube", systemName: "cube.fill"),
        Symbol(title: "Transparent Cube", systemName: "cube.transparent.fill"),
        Symbol(title: "Server", systemName: "server.rack"),
        Symbol(title: "Cloud", systemName: "cloud.fill"),
        Symbol(title: "Network", systemName: "network"),
        Symbol(title: "Globe", systemName: "globe"),
        Symbol(title: "Display", systemName: "display.2"),
        Symbol(title: "Laptop", systemName: "laptopcomputer"),
        Symbol(title: "Desktop", systemName: "desktopcomputer"),
        Symbol(title: "Hammer", systemName: "hammer.fill"),
        Symbol(title: "Bolt", systemName: "bolt.fill"),
        Symbol(title: "Bolt Shield", systemName: "bolt.shield.fill"),
        Symbol(title: "Sparkles", systemName: "sparkles"),
        Symbol(title: "Wand", systemName: "wand.and.stars"),
        Symbol(title: "Scope", systemName: "scope"),
        Symbol(title: "Target", systemName: "target"),
        Symbol(title: "Circle", systemName: "circle.fill"),
        Symbol(title: "Square", systemName: "square.fill"),
        Symbol(title: "Grid", systemName: "square.grid.3x3.fill"),
        Symbol(title: "Hexagon", systemName: "hexagon.fill"),
        Symbol(title: "Capsule", systemName: "capsule.fill"),
        Symbol(title: "Briefcase", systemName: "briefcase.fill"),
        Symbol(title: "Building", systemName: "building.2.fill"),
        Symbol(title: "Books", systemName: "books.vertical.fill"),
        Symbol(title: "Bookmark", systemName: "bookmark.fill"),
        Symbol(title: "Archive Box", systemName: "archivebox.fill"),
        Symbol(title: "Archive Ring", systemName: "archivebox.circle.fill"),
        Symbol(title: "Document", systemName: "doc.text.fill"),
        Symbol(title: "Rich Text", systemName: "doc.richtext.fill"),
        Symbol(title: "Copy Document", systemName: "doc.on.doc.fill"),
        Symbol(title: "Lock Document", systemName: "lock.doc.fill"),
        Symbol(title: "Chart Document", systemName: "chart.bar.doc.horizontal.fill"),
        Symbol(title: "Paper Plane", systemName: "paperplane.fill"),
        Symbol(title: "Antenna", systemName: "antenna.radiowaves.left.and.right"),
        Symbol(title: "CPU", systemName: "cpu.fill"),
        Symbol(title: "Memory", systemName: "memorychip.fill"),
        Symbol(title: "External Drive", systemName: "externaldrive.fill"),
        Symbol(title: "Internal Drive", systemName: "internaldrive.fill"),
        Symbol(title: "Shield", systemName: "shield.fill"),
        Symbol(title: "Key", systemName: "key.fill"),
        Symbol(title: "Wrench", systemName: "wrench.and.screwdriver.fill"),
        Symbol(title: "Pencil & Ruler", systemName: "pencil.and.ruler.fill"),
        Symbol(title: "Paint Palette", systemName: "paintpalette.fill"),
        Symbol(title: "Puzzle", systemName: "puzzlepiece.extension.fill"),
        Symbol(title: "Compass", systemName: "location.north.line.fill"),
        Symbol(title: "Binoculars", systemName: "binoculars.fill"),
        Symbol(title: "Chart Bar", systemName: "chart.bar.fill"),
        Symbol(title: "Chart Pie", systemName: "chart.pie.fill"),
        Symbol(title: "Newspaper", systemName: "newspaper.fill"),
        Symbol(title: "Scroll", systemName: "scroll.fill"),
        Symbol(title: "Megaphone", systemName: "megaphone.fill"),
        Symbol(title: "Link", systemName: "link.circle.fill"),
        Symbol(title: "People", systemName: "person.3.fill"),
        Symbol(title: "Panels", systemName: "rectangle.3.group.fill"),
        Symbol(title: "Crossed Flags", systemName: "flag.2.crossed.fill"),
        Symbol(title: "Aperture", systemName: "camera.aperture")
    ]

    static let repositorySymbolNames: [String] = symbols
        .map(\.systemName)
        .filter { !["terminal.fill", "circle.fill", "square.fill"].contains($0) }
}

extension SidebarItemIcon {
    static func random() -> SidebarItemIcon {
        SidebarItemIcon(
            symbolName: SidebarIconCatalog.symbols.randomElement()?.systemName ?? "arrow.triangle.branch",
            palette: SidebarIconPalette.allCases.randomElement() ?? .blue,
            fillStyle: SidebarIconFillStyle.allCases.randomElement() ?? .gradient
        )
    }

    static func randomRepository() -> SidebarItemIcon {
        randomRepository(avoiding: [])
    }

    static func randomRepository(avoiding existingIcons: [SidebarItemIcon]) -> SidebarItemIcon {
        SidebarIconScorer.randomBestRepositoryIcon(avoiding: existingIcons)
    }

    /// Picks the best repository icon for `preferredSeed`, steering away from
    /// `existingIcons`. Backed by `SidebarIconScorer`.
    static func randomRepository(
        preferredSeed: String,
        avoiding existingIcons: [SidebarItemIcon]
    ) -> SidebarItemIcon {
        SidebarIconScorer.bestRepositoryIcon(preferredSeed: preferredSeed, avoiding: existingIcons)
    }

    static func generatedWorktreeIcons(
        seedSourcesByID: [String: String],
        overrides: [String: SidebarItemIcon] = [:]
    ) -> [String: SidebarItemIcon] {
        // Byte-wise tiebreak: `localizedStandardCompare` treats e.g. case
        // variants as equal, which would leave their order to the Dictionary.
        let orderedIDs = seedSourcesByID.keys.sorted {
            switch $0.localizedStandardCompare($1) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return $0 < $1
            }
        }

        var iconsByID: [String: SidebarItemIcon] = [:]
        // Avoid list in assignment order. `Array(iconsByID.values)` made the
        // "recent three" penalty depend on Dictionary iteration order, which
        // is randomized per process, so icons changed across launches.
        var assignedIcons: [SidebarItemIcon] = []
        for id in orderedIDs {
            let icon = overrides[id] ?? randomRepository(
                preferredSeed: seedSourcesByID[id] ?? id,
                avoiding: assignedIcons
            )
            iconsByID[id] = icon
            assignedIcons.append(icon)
        }

        return iconsByID
    }
}

extension SidebarIconCatalog {
    static func stableHash(_ value: String) -> UInt64 {
        let offsetBasis: UInt64 = 1469598103934665603
        let prime: UInt64 = 1099511628211

        return value.utf8.reduce(offsetBasis) { partialResult, byte in
            (partialResult ^ UInt64(byte)) &* prime
        }
    }

    static func mix64(_ value: UInt64) -> UInt64 {
        var state = value &+ 0x9e3779b97f4a7c15
        state = (state ^ (state >> 30)) &* 0xbf58476d1ce4e5b9
        state = (state ^ (state >> 27)) &* 0x94d049bb133111eb
        return state ^ (state >> 31)
    }
}
