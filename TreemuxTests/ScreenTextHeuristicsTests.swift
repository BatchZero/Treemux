import XCTest
@testable import Treemux

final class ScreenTextHeuristicsTests: XCTestCase {

    func testBlockedPatterns() {
        let patterns = [
            "Do you want to proceed? ❯ 1. Yes",
            "✋ Action Required",
            "△ Permission required",
            "(Y)es/(N)o/(D)on't ask again",
            "Allow once",
            "Trust this folder?",
            "No, and tell Claude what to do differently",
            "Yes, allow once",
            "Do you trust the files in this folder?",
        ]
        for pattern in patterns {
            XCTAssertEqual(ScreenTextHeuristics.classify(lines: ["$ claude", pattern]), .blocked, pattern)
        }
    }

    func testWorkingPatterns() {
        let patterns = [
            "Working (12s • esc to interrupt)",
            "esc again to interrupt",
            "Thinking",
            "Retrying (1/3) in 2s... (esc to cancel)",
            "esc cancel",
            "(esc to cancel, 12s)",
            "Reconnecting to server…",
            "Compacting context... (esc to cancel)",
        ]
        for pattern in patterns {
            XCTAssertEqual(ScreenTextHeuristics.classify(lines: [pattern]), .working, pattern)
        }
    }

    func testBlockedBeatsWorking() {
        XCTAssertEqual(ScreenTextHeuristics.classify(lines: ["Working (3s • esc to interrupt)", "Do you want to proceed?"]),
                       .blocked)
        XCTAssertEqual(ScreenTextHeuristics.classify(lines: ["Do you want to proceed?", "Working (3s • esc to interrupt)"]),
                       .blocked)
    }

    func testCaseInsensitivityAndWhitespace() {
        XCTAssertEqual(ScreenTextHeuristics.classify(lines: ["  ESC TO INTERRUPT  "]), .working)
        XCTAssertEqual(ScreenTextHeuristics.classify(lines: ["  ACTION REQUIRED  "]), .blocked)
        XCTAssertEqual(ScreenTextHeuristics.classify(lines: ["  thinking about it  "]), .working)
    }

    func testOnlyLastThirtyNonEmptyLinesAreInspected() {
        let plain = Array(repeating: "output line", count: 29)
        XCTAssertEqual(ScreenTextHeuristics.classify(lines: ["esc to interrupt"] + plain),
                       .working,
                       "the 30th line from the end still counts")
        XCTAssertNil(ScreenTextHeuristics.classify(lines: ["esc to interrupt"] + plain + ["one more"]),
                     "the 31st line from the end is ignored")

        // Empty lines do not count towards the window.
        let blanks = Array(repeating: "", count: 50)
        XCTAssertEqual(ScreenTextHeuristics.classify(lines: ["Do you want to proceed?"] + blanks), .blocked)
        XCTAssertEqual(ScreenTextHeuristics.classify(lines: blanks + ["esc to interrupt"]), .working)
    }

    func testPlainShellOutputYieldsNil() {
        XCTAssertNil(ScreenTextHeuristics.classify(lines: ["user@host ~ % ls", "file1  file2", "user@host ~ %"]))
        XCTAssertNil(ScreenTextHeuristics.classify(lines: []))
        XCTAssertNil(ScreenTextHeuristics.classify(lines: ["", "  "]))
    }
}
