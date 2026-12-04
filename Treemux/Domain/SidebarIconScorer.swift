//
//  SidebarIconScorer.swift
//  Treemux
//

import Foundation

/// Allocation-light scorer behind `SidebarItemIcon.randomRepository(preferredSeed:avoiding:)`.
///
/// Produces exactly the same icon as `referenceRandomRepository(preferredSeed:avoiding:)`:
/// same scoring rules (`SidebarIconCatalog.repositoryScore`) and the same tie-break
/// (lowest `seededCandidateRank` among the best-scoring candidates). Strings are
/// mapped to integer indices once, so each call is a single pass over the
/// candidate grid with array lookups instead of per-candidate string work.
nonisolated enum SidebarIconScorer {
    private static let symbolNames = SidebarIconCatalog.repositorySymbolNames
    private static let palettes = SidebarIconPalette.allCases
    private static let fills = SidebarIconFillStyle.allCases
    private static let symbolCount = symbolNames.count
    private static let paletteCount = palettes.count
    private static let fillCount = fills.count

    // First index wins on duplicates, so a repeated catalog entry cannot trap.
    private static let symbolIndex: [String: Int] = Dictionary(
        symbolNames.enumerated().map { ($1, $0) },
        uniquingKeysWith: { first, _ in first }
    )
    private static let paletteIndex: [SidebarIconPalette: Int] = Dictionary(
        palettes.enumerated().map { ($1, $0) },
        uniquingKeysWith: { first, _ in first }
    )
    private static let symbolHashes = symbolNames.map { SidebarIconCatalog.stableHash($0) }
    private static let paletteHashes = palettes.map { SidebarIconCatalog.stableHash($0.rawValue) }

    /// `stableHash("symbol|palette|fill")` per candidate, laid out as
    /// `(symbol * paletteCount + palette) * fillCount + fill` — the same order
    /// as `SidebarIconCatalog.repositoryCandidates`.
    private static let candidateHashes: [UInt64] = {
        var hashes: [UInt64] = []
        hashes.reserveCapacity(symbolCount * paletteCount * fillCount)
        for symbol in symbolNames {
            for palette in palettes {
                for fill in fills {
                    hashes.append(SidebarIconCatalog.stableHash("\(symbol)|\(palette.rawValue)|\(fill.rawValue)"))
                }
            }
        }
        return hashes
    }()

    private struct SemanticCategory {
        let keywords: [String]
        let symbols: [String]
        let palettes: [SidebarIconPalette]
        let fill: SidebarIconFillStyle
    }

    /// Mirrors `SidebarIconCatalog.semanticProfile(for:)`; order matters for merging.
    private static let semanticCategories: [SemanticCategory] = [
        SemanticCategory(
            keywords: ["api", "backend", "server", "service", "worker", "daemon", "rpc", "gateway"],
            symbols: ["server.rack", "cpu.fill", "network", "antenna.radiowaves.left.and.right"],
            palettes: [.navy, .steel, .cyan, .indigo],
            fill: .gradient
        ),
        SemanticCategory(
            keywords: ["web", "site", "ui", "frontend", "client", "app", "landing", "portal"],
            symbols: ["globe", "sparkles", "wand.and.stars", "paintpalette.fill"],
            palettes: [.aqua, .sky, .orchid, .violet],
            fill: .gradient
        ),
        SemanticCategory(
            keywords: ["docs", "doc", "blog", "wiki", "guide", "manual", "notes"],
            symbols: ["doc.text.fill", "doc.richtext.fill", "books.vertical.fill", "archivebox.fill"],
            palettes: [.sand, .amber, .bronze, .gold],
            fill: .solid
        ),
        SemanticCategory(
            keywords: ["infra", "ops", "deploy", "release", "terraform", "k8s", "kubernetes", "devops", "cluster", "platform"],
            symbols: ["wrench.and.screwdriver.fill", "shippingbox.fill", "bolt.shield.fill", "shield.fill"],
            palettes: [.charcoal, .steel, .graphite, .copper],
            fill: .solid
        ),
        SemanticCategory(
            keywords: ["data", "db", "database", "cache", "queue", "search", "index", "storage"],
            symbols: ["externaldrive.fill", "internaldrive.fill", "memorychip.fill", "chart.bar.fill"],
            palettes: [.aqua, .teal, .blue, .navy],
            fill: .gradient
        ),
        SemanticCategory(
            keywords: ["auth", "secure", "security", "secret", "crypto", "vault", "token", "key"],
            symbols: ["shield.fill", "key.fill", "lock.doc.fill", "bolt.shield.fill"],
            palettes: [.ruby, .crimson, .navy, .charcoal],
            fill: .solid
        )
    ]

    private static let fallbackIcon = SidebarItemIcon(symbolName: "arrow.triangle.branch", palette: .blue)

    static func bestRepositoryIcon(
        preferredSeed: String,
        avoiding existingIcons: [SidebarItemIcon]
    ) -> SidebarItemIcon {
        // Usage: frequencies over every existing icon, "recent" = last three.
        var symbolFrequency = [Int](repeating: 0, count: symbolCount)
        var paletteFrequency = [Int](repeating: 0, count: paletteCount)
        var pairFrequency = [Int](repeating: 0, count: symbolCount * paletteCount)
        var recentSymbol = [Bool](repeating: false, count: symbolCount)
        var recentPalette = [Bool](repeating: false, count: paletteCount)
        var recentPair = [Bool](repeating: false, count: symbolCount * paletteCount)
        for icon in existingIcons {
            guard let palette = paletteIndex[icon.palette] else { continue }
            paletteFrequency[palette] += 1
            // Symbols outside the catalog can never match a candidate, so they
            // only contribute to palette frequency (same as the reference).
            if let symbol = symbolIndex[icon.symbolName] {
                symbolFrequency[symbol] += 1
                pairFrequency[symbol * paletteCount + palette] += 1
            }
        }
        for icon in existingIcons.suffix(3) {
            guard let palette = paletteIndex[icon.palette] else { continue }
            recentPalette[palette] = true
            if let symbol = symbolIndex[icon.symbolName] {
                recentSymbol[symbol] = true
                recentPair[symbol * paletteCount + palette] = true
            }
        }

        // Preferences: same derivation as `RepositoryStylePreferences`.
        let normalizedSeed = preferredSeed
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let seed = SidebarIconCatalog.stableHash(normalizedSeed.nilIfEmpty ?? "repository")
        let (primarySymbol, secondarySymbol) = twoLowest(
            symbolHashes, seed: seed, salt: 0x3c79ac492ba7b653
        )
        let (primaryPalette, secondaryPalette) = twoLowest(
            paletteHashes, seed: seed, salt: 0x1c69b3f74ac4ae35
        )
        let preferredFillStyle: SidebarIconFillStyle =
            SidebarIconCatalog.mix64(seed ^ 0x51ed270b29a1c53d).isMultiple(of: 3) ? .solid : .gradient
        let preferredFill = fills.firstIndex(of: preferredFillStyle)

        // Semantic profile: keyword categories merged in table order.
        var semanticSymbolBonus = [Int](repeating: 0, count: symbolCount)
        var semanticPaletteBonus = [Int](repeating: 0, count: paletteCount)
        var semanticFill: Int?
        if !normalizedSeed.isEmpty {
            var matchedSymbols: [String] = []
            var matchedPalettes: [SidebarIconPalette] = []
            var matchedFill: SidebarIconFillStyle?
            for category in semanticCategories
            where category.keywords.contains(where: { normalizedSeed.contains($0) }) {
                for symbol in category.symbols where !matchedSymbols.contains(symbol) {
                    matchedSymbols.append(symbol)
                }
                for palette in category.palettes where !matchedPalettes.contains(palette) {
                    matchedPalettes.append(palette)
                }
                matchedFill = matchedFill ?? category.fill
            }
            let symbolBonuses = [42, 28, 16]
            let paletteBonuses = [14, 9, 5]
            for (rank, name) in matchedSymbols.enumerated() {
                if let symbol = symbolIndex[name] {
                    semanticSymbolBonus[symbol] = rank < symbolBonuses.count ? symbolBonuses[rank] : 8
                }
            }
            for (rank, palette) in matchedPalettes.enumerated() {
                if let index = paletteIndex[palette] {
                    semanticPaletteBonus[index] = rank < paletteBonuses.count ? paletteBonuses[rank] : 3
                }
            }
            semanticFill = matchedFill.flatMap { fills.firstIndex(of: $0) }
        }

        // Per-axis terms of `repositoryScore`.
        var symbolTerm = [Int](repeating: 0, count: symbolCount)
        for symbol in 0..<symbolCount {
            var term = -symbolFrequency[symbol] * 4 + semanticSymbolBonus[symbol]
            if recentSymbol[symbol] { term -= 10 }
            if symbol == primarySymbol {
                term += 18
            } else if symbol == secondarySymbol {
                term += 9
            }
            symbolTerm[symbol] = term
        }
        var paletteTerm = [Int](repeating: 0, count: paletteCount)
        for palette in 0..<paletteCount {
            var term = -paletteFrequency[palette] * 3 + semanticPaletteBonus[palette]
            if recentPalette[palette] { term -= 8 }
            if palette == primaryPalette {
                term += 14
            } else if palette == secondaryPalette {
                term += 7
            }
            paletteTerm[palette] = term
        }
        var fillTerm = [Int](repeating: 0, count: fillCount)
        for fill in 0..<fillCount {
            fillTerm[fill] = (fill == semanticFill ? 3 : 0) + (fill == preferredFill ? 4 : 0)
        }

        // `preferredFill` adds +4 while `semanticFill` adds at most +3, so
        // `preferredFill` always strictly dominates the other fill style.
        let winningFill = preferredFill ?? 0
        let winningFillBonus = fillTerm[winningFill]

        // Single pass: highest score wins, ties go to the lowest seeded rank.
        var bestIndex = -1
        var bestScore = Int.min
        var bestRank = UInt64.max
        for symbol in 0..<symbolCount {
            let symbolBase = symbolTerm[symbol] + winningFillBonus
            let rowOffset = symbol * paletteCount
            for palette in 0..<paletteCount {
                let pair = rowOffset + palette
                var score = symbolBase + paletteTerm[palette] - pairFrequency[pair] * 12
                if recentPair[pair] { score -= 16 }
                if score < bestScore { continue }
                let candidate = pair * fillCount + winningFill
                let rank = SidebarIconCatalog.mix64(seed ^ candidateHashes[candidate])
                if score > bestScore || rank < bestRank {
                    bestScore = score
                    bestRank = rank
                    bestIndex = candidate
                }
            }
        }
        guard bestIndex >= 0 else { return fallbackIcon }
        let pair = bestIndex / fillCount
        return SidebarItemIcon(
            symbolName: symbolNames[pair / paletteCount],
            palette: palettes[pair % paletteCount],
            fillStyle: fills[bestIndex % fillCount]
        )
    }

    /// Integer-table version of `SidebarItemIcon.randomRepository(avoiding:)`
    /// with no seed preferences: identical scoring semantics without allocating
    /// per-candidate pair strings.
    static func randomBestRepositoryIcon(avoiding existingIcons: [SidebarItemIcon]) -> SidebarItemIcon {
        var symbolFrequency = [Int](repeating: 0, count: symbolCount)
        var paletteFrequency = [Int](repeating: 0, count: paletteCount)
        var pairFrequency = [Int](repeating: 0, count: symbolCount * paletteCount)
        var recentSymbol = [Bool](repeating: false, count: symbolCount)
        var recentPalette = [Bool](repeating: false, count: paletteCount)
        var recentPair = [Bool](repeating: false, count: symbolCount * paletteCount)

        for icon in existingIcons {
            guard let palette = paletteIndex[icon.palette] else { continue }
            paletteFrequency[palette] += 1
            if let symbol = symbolIndex[icon.symbolName] {
                symbolFrequency[symbol] += 1
                pairFrequency[symbol * paletteCount + palette] += 1
            }
        }
        for icon in existingIcons.suffix(3) {
            guard let palette = paletteIndex[icon.palette] else { continue }
            recentPalette[palette] = true
            if let symbol = symbolIndex[icon.symbolName] {
                recentSymbol[symbol] = true
                recentPair[symbol * paletteCount + palette] = true
            }
        }

        var symbolTerm = [Int](repeating: 0, count: symbolCount)
        for symbol in 0..<symbolCount {
            symbolTerm[symbol] = -symbolFrequency[symbol] * 4 - (recentSymbol[symbol] ? 10 : 0)
        }
        var paletteTerm = [Int](repeating: 0, count: paletteCount)
        for palette in 0..<paletteCount {
            paletteTerm[palette] = -paletteFrequency[palette] * 3 - (recentPalette[palette] ? 8 : 0)
        }

        var bestScore = Int.min
        var bestPairs: [Int] = []
        for symbol in 0..<symbolCount {
            let sTerm = symbolTerm[symbol]
            let rowOffset = symbol * paletteCount
            for palette in 0..<paletteCount {
                let pair = rowOffset + palette
                let score = sTerm + paletteTerm[palette] - pairFrequency[pair] * 12 - (recentPair[pair] ? 16 : 0)
                if score > bestScore {
                    bestScore = score
                    bestPairs.removeAll(keepingCapacity: true)
                    bestPairs.append(pair)
                } else if score == bestScore {
                    bestPairs.append(pair)
                }
            }
        }

        guard let pair = bestPairs.randomElement(),
              let fill = fills.randomElement() else {
            return fallbackIcon
        }
        return SidebarItemIcon(
            symbolName: symbolNames[pair / paletteCount],
            palette: palettes[pair % paletteCount],
            fillStyle: fill
        )
    }

    /// Indices of the two smallest `mix64(seed ^ hash ^ salt)` keys — the first
    /// two entries of the reference's seeded sort.
    private static func twoLowest(_ hashes: [UInt64], seed: UInt64, salt: UInt64) -> (Int, Int) {
        var best = -1
        var second = -1
        var bestKey = UInt64.max
        var secondKey = UInt64.max
        for index in hashes.indices {
            let key = SidebarIconCatalog.mix64(seed ^ hashes[index] ^ salt)
            if best < 0 || key < bestKey {
                second = best
                secondKey = bestKey
                best = index
                bestKey = key
            } else if second < 0 || key < secondKey {
                second = index
                secondKey = key
            }
        }
        return (best, second < 0 ? best : second)
    }
}
