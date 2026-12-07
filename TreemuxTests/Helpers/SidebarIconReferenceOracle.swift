//
//  SidebarIconReferenceOracle.swift
//  TreemuxTests
//

import Foundation
@testable import Treemux

extension SidebarItemIcon {
    /// Original string-based implementation, kept as the test oracle for
    /// `SidebarIconScorerTests` and `WorkspaceStoreIconTableTests`.
    static func referenceRandomRepository(
        preferredSeed: String,
        avoiding existingIcons: [SidebarItemIcon]
    ) -> SidebarItemIcon {
        let usage = SidebarIconCatalog.RepositoryUsage(existingIcons: existingIcons)
        let preferences = SidebarIconCatalog.RepositoryStylePreferences(seedSource: preferredSeed)
        let scored = SidebarIconCatalog.repositoryCandidates.map { icon in
            (icon, SidebarIconCatalog.repositoryScore(for: icon, usage: usage, preferences: preferences))
        }

        guard let bestScore = scored.map(\.1).max() else {
            return SidebarItemIcon(symbolName: "arrow.triangle.branch", palette: .blue)
        }

        let bestCandidates = scored
            .filter { $0.1 == bestScore }
            .sorted {
                SidebarIconCatalog.seededCandidateRank(for: $0.0, seed: preferences.seed)
                    < SidebarIconCatalog.seededCandidateRank(for: $1.0, seed: preferences.seed)
            }
            .map(\.0)

        return bestCandidates.first ?? SidebarItemIcon(symbolName: "arrow.triangle.branch", palette: .blue)
    }
}

extension SidebarIconCatalog {
    struct RepositorySemanticProfile {
        let preferredSymbolNames: [String]
        let preferredPalettes: [SidebarIconPalette]
        let preferredFillStyle: SidebarIconFillStyle?
    }

    struct RepositoryUsage {
        let recentSymbolNames: Set<String>
        let recentPalettes: Set<SidebarIconPalette>
        let recentPairs: Set<String>
        let symbolFrequency: [String: Int]
        let paletteFrequency: [SidebarIconPalette: Int]
        let pairFrequency: [String: Int]

        init(existingIcons: [SidebarItemIcon]) {
            let recentIcons = Array(existingIcons.suffix(3))

            recentSymbolNames = Set(recentIcons.map(\.symbolName))
            recentPalettes = Set(recentIcons.map(\.palette))
            recentPairs = Set(recentIcons.map { $0.repositoryPairKey })

            var symbolFrequency: [String: Int] = [:]
            var paletteFrequency: [SidebarIconPalette: Int] = [:]
            var pairFrequency: [String: Int] = [:]

            for icon in existingIcons {
                symbolFrequency[icon.symbolName, default: 0] += 1
                paletteFrequency[icon.palette, default: 0] += 1
                pairFrequency[icon.repositoryPairKey, default: 0] += 1
            }

            self.symbolFrequency = symbolFrequency
            self.paletteFrequency = paletteFrequency
            self.pairFrequency = pairFrequency
        }
    }

    struct RepositoryStylePreferences {
        let seed: UInt64
        let primarySymbolName: String
        let secondarySymbolName: String
        let primaryPalette: SidebarIconPalette
        let secondaryPalette: SidebarIconPalette
        let preferredFillStyle: SidebarIconFillStyle
        let semanticProfile: RepositorySemanticProfile?

        init(seedSource: String) {
            let normalizedSeedSource = seedSource
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let seed = SidebarIconCatalog.stableHash(normalizedSeedSource.nilIfEmpty ?? "repository")
            self.seed = seed

            let orderedSymbols = SidebarIconCatalog.seededSymbolNames(seed: seed)
            primarySymbolName = orderedSymbols.first ?? "arrow.triangle.branch"
            secondarySymbolName = orderedSymbols.dropFirst().first ?? primarySymbolName

            let orderedPalettes = SidebarIconCatalog.seededPalettes(seed: seed)
            primaryPalette = orderedPalettes.first ?? .blue
            secondaryPalette = orderedPalettes.dropFirst().first ?? primaryPalette

            preferredFillStyle = SidebarIconCatalog.mix64(seed ^ 0x51ed270b29a1c53d).isMultiple(of: 3) ? .solid : .gradient
            semanticProfile = SidebarIconCatalog.semanticProfile(for: normalizedSeedSource)
        }
    }

    static let repositoryCandidates: [SidebarItemIcon] = repositorySymbolNames.flatMap { symbolName in
        SidebarIconPalette.allCases.flatMap { palette in
            SidebarIconFillStyle.allCases.map { fillStyle in
                SidebarItemIcon(
                    symbolName: symbolName,
                    palette: palette,
                    fillStyle: fillStyle
                )
            }
        }
    }

    static func repositoryScore(
        for icon: SidebarItemIcon,
        usage: RepositoryUsage,
        preferences: RepositoryStylePreferences?
    ) -> Int {
        var score = 0

        score -= usage.pairFrequency[icon.repositoryPairKey, default: 0] * 12
        score -= usage.symbolFrequency[icon.symbolName, default: 0] * 4
        score -= usage.paletteFrequency[icon.palette, default: 0] * 3

        if usage.recentPairs.contains(icon.repositoryPairKey) {
            score -= 16
        }
        if usage.recentSymbolNames.contains(icon.symbolName) {
            score -= 10
        }
        if usage.recentPalettes.contains(icon.palette) {
            score -= 8
        }

        if let preferences {
            if let semanticProfile = preferences.semanticProfile {
                if let symbolIndex = semanticProfile.preferredSymbolNames.firstIndex(of: icon.symbolName) {
                    switch symbolIndex {
                    case 0:
                        score += 42
                    case 1:
                        score += 28
                    case 2:
                        score += 16
                    default:
                        score += 8
                    }
                }

                if let paletteIndex = semanticProfile.preferredPalettes.firstIndex(of: icon.palette) {
                    switch paletteIndex {
                    case 0:
                        score += 14
                    case 1:
                        score += 9
                    case 2:
                        score += 5
                    default:
                        score += 3
                    }
                }

                if icon.fillStyle == semanticProfile.preferredFillStyle {
                    score += 3
                }
            }

            if icon.symbolName == preferences.primarySymbolName {
                score += 18
            } else if icon.symbolName == preferences.secondarySymbolName {
                score += 9
            }

            if icon.palette == preferences.primaryPalette {
                score += 14
            } else if icon.palette == preferences.secondaryPalette {
                score += 7
            }

            if icon.fillStyle == preferences.preferredFillStyle {
                score += 4
            }
        } else if icon.fillStyle == .gradient {
            score += 2
        }

        return score
    }

    static func seededCandidateRank(for icon: SidebarItemIcon, seed: UInt64) -> UInt64 {
        mix64(seed ^ stableHash("\(icon.symbolName)|\(icon.palette.rawValue)|\(icon.fillStyle.rawValue)"))
    }

    private static func seededSymbolNames(seed: UInt64) -> [String] {
        repositorySymbolNames.sorted {
            mix64(seed ^ stableHash($0) ^ 0x3c79ac492ba7b653)
                < mix64(seed ^ stableHash($1) ^ 0x3c79ac492ba7b653)
        }
    }

    private static func seededPalettes(seed: UInt64) -> [SidebarIconPalette] {
        SidebarIconPalette.allCases.sorted {
            mix64(seed ^ stableHash($0.rawValue) ^ 0x1c69b3f74ac4ae35)
                < mix64(seed ^ stableHash($1.rawValue) ^ 0x1c69b3f74ac4ae35)
        }
    }

    private static func semanticProfile(for normalizedName: String) -> RepositorySemanticProfile? {
        guard !normalizedName.isEmpty else { return nil }

        let categoryProfiles: [([String], RepositorySemanticProfile)] = [
            (
                ["api", "backend", "server", "service", "worker", "daemon", "rpc", "gateway"],
                RepositorySemanticProfile(
                    preferredSymbolNames: ["server.rack", "cpu.fill", "network", "antenna.radiowaves.left.and.right"],
                    preferredPalettes: [.navy, .steel, .cyan, .indigo],
                    preferredFillStyle: .gradient
                )
            ),
            (
                ["web", "site", "ui", "frontend", "client", "app", "landing", "portal"],
                RepositorySemanticProfile(
                    preferredSymbolNames: ["globe", "sparkles", "wand.and.stars", "paintpalette.fill"],
                    preferredPalettes: [.aqua, .sky, .orchid, .violet],
                    preferredFillStyle: .gradient
                )
            ),
            (
                ["docs", "doc", "blog", "wiki", "guide", "manual", "notes"],
                RepositorySemanticProfile(
                    preferredSymbolNames: ["doc.text.fill", "doc.richtext.fill", "books.vertical.fill", "archivebox.fill"],
                    preferredPalettes: [.sand, .amber, .bronze, .gold],
                    preferredFillStyle: .solid
                )
            ),
            (
                ["infra", "ops", "deploy", "release", "terraform", "k8s", "kubernetes", "devops", "cluster", "platform"],
                RepositorySemanticProfile(
                    preferredSymbolNames: ["wrench.and.screwdriver.fill", "shippingbox.fill", "bolt.shield.fill", "shield.fill"],
                    preferredPalettes: [.charcoal, .steel, .graphite, .copper],
                    preferredFillStyle: .solid
                )
            ),
            (
                ["data", "db", "database", "cache", "queue", "search", "index", "storage"],
                RepositorySemanticProfile(
                    preferredSymbolNames: ["externaldrive.fill", "internaldrive.fill", "memorychip.fill", "chart.bar.fill"],
                    preferredPalettes: [.aqua, .teal, .blue, .navy],
                    preferredFillStyle: .gradient
                )
            ),
            (
                ["auth", "secure", "security", "secret", "crypto", "vault", "token", "key"],
                RepositorySemanticProfile(
                    preferredSymbolNames: ["shield.fill", "key.fill", "lock.doc.fill", "bolt.shield.fill"],
                    preferredPalettes: [.ruby, .crimson, .navy, .charcoal],
                    preferredFillStyle: .solid
                )
            )
        ]

        var matchedSymbols: [String] = []
        var matchedPalettes: [SidebarIconPalette] = []
        var preferredFillStyle: SidebarIconFillStyle?

        for (keywords, profile) in categoryProfiles {
            guard keywords.contains(where: { keyword in normalizedName.contains(keyword) }) else {
                continue
            }

            for symbolName in profile.preferredSymbolNames where !matchedSymbols.contains(symbolName) {
                matchedSymbols.append(symbolName)
            }
            for palette in profile.preferredPalettes where !matchedPalettes.contains(palette) {
                matchedPalettes.append(palette)
            }
            preferredFillStyle = preferredFillStyle ?? profile.preferredFillStyle
        }

        guard !matchedSymbols.isEmpty || !matchedPalettes.isEmpty || preferredFillStyle != nil else {
            return nil
        }

        return RepositorySemanticProfile(
            preferredSymbolNames: matchedSymbols,
            preferredPalettes: matchedPalettes,
            preferredFillStyle: preferredFillStyle
        )
    }
}

private extension SidebarItemIcon {
    var repositoryPairKey: String {
        "\(symbolName)|\(palette.rawValue)"
    }
}
