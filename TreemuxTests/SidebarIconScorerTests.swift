//
//  SidebarIconScorerTests.swift
//  TreemuxTests
//

import XCTest
@testable import Treemux

final class SidebarIconScorerTests: XCTestCase {

    /// Deterministic generator so failures are reproducible.
    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
    }

    private let realisticSeeds = [
        "treemux", "TL-DRss", "Glimpse", "Paper", "上证", "Beijing-YouFu", "phsyn-ali",
        "tools", "code", "袍江模型校准", "TaskRunner", "HALO-Drag", "CPSTwin.jl", "cfd",
        "root", "halo-sim", "cps-sim.jl", "FlowForge", "dcverse-omni", "CFD_Proj",
        "paojiang_data", "Sim-Engine", "TempPredNet", "mtk-homotopy", "CoreEngines",
        "SystemArchitecture", "ts-data-process", "Multi-Agent-RL_Research",
        "youfu_data", "modelica-OMEdit"
    ]

    private let edgeSeeds = [
        "", "   ", "\n", "API-Server", "web-app", "docs", "k8s-infra", "data-pipeline",
        "auth-gateway", "数据", "  Mixed Case  ", "Repo|feature/x|/path/to/wt"
    ]

    private func randomIcon(_ rng: inout SplitMix64) -> SidebarItemIcon {
        // Include symbols outside the repository catalog (user overrides).
        let pool = SidebarIconCatalog.repositorySymbolNames
            + ["star.fill", "terminal.fill", "circle.fill", "square.fill"]
        return SidebarItemIcon(
            symbolName: pool.randomElement(using: &rng)!,
            palette: SidebarIconPalette.allCases.randomElement(using: &rng)!,
            fillStyle: SidebarIconFillStyle.allCases.randomElement(using: &rng)!
        )
    }

    private func assertEquivalent(
        _ seed: String,
        _ avoiding: [SidebarItemIcon],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let reference = SidebarItemIcon.referenceRandomRepository(preferredSeed: seed, avoiding: avoiding)
        let fast = SidebarIconScorer.bestRepositoryIcon(preferredSeed: seed, avoiding: avoiding)
        XCTAssertEqual(fast, reference, "seed=\(seed.debugDescription) avoiding=\(avoiding.count)",
                       file: file, line: line)
    }

    // MARK: - Equivalence with the reference implementation

    func testMatchesReferenceForRealisticSeedsAndSiblingAvoidLists() {
        let bases = realisticSeeds.map {
            SidebarItemIcon.referenceRandomRepository(preferredSeed: $0, avoiding: [])
        }
        for (index, seed) in realisticSeeds.enumerated() {
            assertEquivalent(seed, [])
            var siblings = bases
            siblings.remove(at: index)
            assertEquivalent(seed, siblings)
        }
    }

    func testMatchesReferenceForEdgeSeeds() {
        var rng = SplitMix64(state: 7)
        for seed in edgeSeeds {
            assertEquivalent(seed, [])
            assertEquivalent(seed, (0..<5).map { _ in randomIcon(&rng) })
        }
    }

    func testMatchesReferenceForRandomSeedsAndAvoidLists() {
        var rng = SplitMix64(state: 42)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz-_ ./|0123456789")
        for _ in 0..<400 {
            let length = Int.random(in: 0...16, using: &rng)
            let seed = String((0..<length).map { _ in alphabet.randomElement(using: &rng)! })
            let avoiding = (0..<Int.random(in: 0...40, using: &rng)).map { _ in randomIcon(&rng) }
            assertEquivalent(seed, avoiding)
        }
    }

    // MARK: - Worktree icon assignment order

    /// The avoid list must follow the sorted-id assignment order, not
    /// Dictionary iteration order (which changes every launch).
    func testGeneratedWorktreeIconsFollowSortedAssignmentOrder() {
        for count in [5, 7, 9] {
            var seedsByID: [String: String] = [:]
            for index in 0..<count {
                let path = "/srv/HALO-Drag/.worktrees/feature-\(index)"
                seedsByID[path] = "HALO-Drag|feature/\(index)|\(path)"
            }
            let icons = SidebarItemIcon.generatedWorktreeIcons(seedSourcesByID: seedsByID)

            var expected: [String: SidebarItemIcon] = [:]
            var assigned: [SidebarItemIcon] = []
            for id in seedsByID.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let icon = SidebarItemIcon.referenceRandomRepository(
                    preferredSeed: seedsByID[id]!, avoiding: assigned
                )
                expected[id] = icon
                assigned.append(icon)
            }
            XCTAssertEqual(icons, expected, "\(count) worktrees")
        }
    }

    func testGeneratedWorktreeIconsHonorOverridesInAssignmentOrder() {
        let override = SidebarItemIcon(symbolName: "star.fill", palette: .gold, fillStyle: .solid)
        let seedsByID = ["/a": "r|a|/a", "/b": "r|b|/b", "/c": "r|c|/c", "/d": "r|d|/d", "/e": "r|e|/e"]
        let icons = SidebarItemIcon.generatedWorktreeIcons(
            seedSourcesByID: seedsByID, overrides: ["/b": override]
        )
        XCTAssertEqual(icons["/b"], override)

        var assigned: [SidebarItemIcon] = []
        for id in ["/a", "/b", "/c", "/d", "/e"] {
            let icon = id == "/b"
                ? override
                : SidebarItemIcon.referenceRandomRepository(preferredSeed: seedsByID[id]!, avoiding: assigned)
            XCTAssertEqual(icons[id], icon, id)
            assigned.append(icon)
        }
    }

    func testPublicEntryPointMatchesReference() {
        let avoiding = [SidebarItemIcon(symbolName: "globe", palette: .sky, fillStyle: .gradient)]
        XCTAssertEqual(
            SidebarItemIcon.randomRepository(preferredSeed: "web-app", avoiding: avoiding),
            SidebarItemIcon.referenceRandomRepository(preferredSeed: "web-app", avoiding: avoiding)
        )
    }
}
