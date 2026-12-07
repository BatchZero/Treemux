import XCTest
@testable import Treemux

final class TitleNormalizerTests: XCTestCase {

    private static let codexSpinnerGlyphs = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]

    // MARK: - displayTitle

    func testStripsClaudeCodePrefixes() {
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "◐ Implementing feature"), "Implementing feature")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "◑ Implementing feature"), "Implementing feature")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "✳ Welcome to Claude Code"), "Welcome to Claude Code")
    }

    func testStripsQwenPrefix() {
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "◐ Qwen - treemux"), "Qwen - treemux")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "✳ Qwen - treemux"), "Qwen - treemux")
    }

    func testFallsBackToOriginalWhenEverythingIsStripped() {
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "◐"), "◐")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "  ✳  "), "✳")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "⏲  Working…"), "⏲  Working…")
    }

    func testStripsCodexSpinnerAndMarkers() {
        for glyph in Self.codexSpinnerGlyphs {
            XCTAssertEqual(TitleNormalizer.displayTitle(for: "\(glyph) Work on title"), "Work on title", glyph)
            XCTAssertEqual(TitleNormalizer.displayTitle(for: "\(glyph)Work on title"), "Work on title", glyph)
        }
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "[ ! ] Action Required"), "Action Required")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "[ . ] Action Required"), "Action Required")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "│ my-thread │ treemux"), "my-thread │ treemux")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "⠋ │ my-thread │ treemux"), "my-thread │ treemux")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "[ ! ] Action Required │ my-thread │ treemux"),
                       "Action Required │ my-thread │ treemux")
    }

    func testGeminiStatusIsStrippedToRemainder() {
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "✦  Working… (treemux)"), "(treemux)")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "⏲  Working… (treemux)"), "(treemux)")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "✋  Action Required (treemux)"), "(treemux)")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "◇  Ready (treemux)"), "(treemux)")
        // `ui.showStatusInTitle` replaces "Working…" with the current thought; keep it.
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "✦  Fix the bug (treemux)"), "Fix the bug (treemux)")
        // Gemini pads its title to 80 columns.
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "⏲  Working… (treemux)" + String(repeating: " ", count: 40)),
                       "(treemux)")
    }

    func testTmuxSetTitleYieldsInnerTitle() {
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "7:0:claude - \"✳ foo\""), "foo")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "dev:1:vim - \"file.txt\""), "file.txt")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "0:0:node - \"◐ bar\""), "bar")
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "main:2:zsh - \"user@host: ~/src\""), "user@host: ~/src")
    }

    func testTmuxParseRequiresIntegerWindowSeparatorAndQuotes() {
        XCTAssertNil(TitleNormalizer.parseTmuxTitle("12:30 - foo"), "window must be an integer")
        XCTAssertNil(TitleNormalizer.parseTmuxTitle("Note: 1 - \"hello\""), "program must not be empty")
        XCTAssertNil(TitleNormalizer.parseTmuxTitle("0:0:vim - file.txt"), "quotes are required")
        XCTAssertNil(TitleNormalizer.parseTmuxTitle("0:0:vim - \"file.txt"), "closing quote is required")
        XCTAssertNil(TitleNormalizer.parseTmuxTitle("vim file.txt"), "no session:window prefix")
        XCTAssertEqual(TitleNormalizer.parseTmuxTitle("dev:1:vim - \"file.txt\""),
                       TmuxTitle(session: "dev", window: 1, program: "vim", title: "file.txt"))
    }

    func testNonMatchingTitlesAreUnchanged() {
        let titles = [
            "π - my session - treemux",
            "OpenCode",
            "OC | my session",
            "vim foo.rs",
            "Cursor Agent (main)",
            "Build parser - fix bug - GitHub Copilot",
        ]
        for title in titles {
            XCTAssertEqual(TitleNormalizer.displayTitle(for: title), title)
        }
        XCTAssertEqual(TitleNormalizer.displayTitle(for: "  spaced   "), "spaced")
    }

    // MARK: - classify

    func testClassifiesClaudeCodePrefixes() {
        XCTAssertEqual(TitleNormalizer.classify(raw: "◐ Fix bug"), TitleClassification(tool: .claudeCode, state: .working))
        XCTAssertEqual(TitleNormalizer.classify(raw: "◑ Fix bug"), TitleClassification(tool: .claudeCode, state: .working))
        XCTAssertEqual(TitleNormalizer.classify(raw: "✳ Welcome to Claude Code"), TitleClassification(tool: .claudeCode, state: .idle))
    }

    func testClassifiesQwenPrefixes() {
        XCTAssertEqual(TitleNormalizer.classify(raw: "◐ Qwen - treemux"), TitleClassification(tool: .qwenCode, state: .working))
        XCTAssertEqual(TitleNormalizer.classify(raw: "✳ Qwen - treemux"), TitleClassification(tool: .qwenCode, state: .idle))
    }

    func testClassifiesCodexTitles() {
        for glyph in Self.codexSpinnerGlyphs {
            XCTAssertEqual(TitleNormalizer.classify(raw: "\(glyph) my-thread │ treemux"),
                           TitleClassification(tool: .codex, state: .working), glyph)
            XCTAssertEqual(TitleNormalizer.classify(raw: "\(glyph)my-thread"), TitleClassification(tool: .codex, state: .working), glyph)
        }
        XCTAssertEqual(TitleNormalizer.classify(raw: "[ ! ] Action Required │ my-thread"),
                       TitleClassification(tool: .codex, state: .blocked))
        XCTAssertEqual(TitleNormalizer.classify(raw: "[ . ] Action Required │ my-thread"),
                       TitleClassification(tool: .codex, state: .blocked))
        XCTAssertEqual(TitleNormalizer.classify(raw: "my-thread │ Codex"), TitleClassification(tool: .codex, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "my-thread │ treemux"), TitleClassification(tool: nil, state: nil))
    }

    func testClassifiesGeminiTitles() {
        XCTAssertEqual(TitleNormalizer.classify(raw: "✦  Working… (treemux)"), TitleClassification(tool: .gemini, state: .working))
        XCTAssertEqual(TitleNormalizer.classify(raw: "⏲  Working… (treemux)"), TitleClassification(tool: .gemini, state: .working))
        XCTAssertEqual(TitleNormalizer.classify(raw: "✋  Action Required (treemux)"), TitleClassification(tool: .gemini, state: .blocked))
        XCTAssertEqual(TitleNormalizer.classify(raw: "◇  Ready (treemux)"), TitleClassification(tool: .gemini, state: .idle))
    }

    func testClassifiesStaticToolTitles() {
        XCTAssertEqual(TitleNormalizer.classify(raw: "π - my session - treemux"), TitleClassification(tool: .pi, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "OpenCode"), TitleClassification(tool: .opencode, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "OC | my session"), TitleClassification(tool: .opencode, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "Build parser - fix bug - GitHub Copilot"),
                       TitleClassification(tool: .copilot, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "Cursor Agent (main)"), TitleClassification(tool: .cursorAgent, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "Antigravity"), TitleClassification(tool: .antigravity, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "agy"), TitleClassification(tool: .antigravity, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "agy --dangerously-skip-permissions"), TitleClassification(tool: .antigravity, state: nil))
    }

    func testClassifiesThroughTmuxFormat() {
        XCTAssertEqual(TitleNormalizer.classify(raw: "7:0:claude - \"✳ foo\""),
                       TitleClassification(tool: .claudeCode, state: .idle))
        XCTAssertEqual(TitleNormalizer.classify(raw: "0:0:claude - \"◐ foo\""),
                       TitleClassification(tool: .claudeCode, state: .working))
        XCTAssertEqual(TitleNormalizer.classify(raw: "dev:1:node - \"✦  Working… (x)\""),
                       TitleClassification(tool: .gemini, state: .working))
        // Inner title carries no tool → fall back to the program field.
        XCTAssertEqual(TitleNormalizer.classify(raw: "0:0:codex - \"foo\""), TitleClassification(tool: .codex, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "0:0:goose - \"🪿 treemux\""), TitleClassification(tool: .goose, state: nil))
        XCTAssertEqual(TitleNormalizer.classify(raw: "0:0:vim - \"foo\""), TitleClassification(tool: nil, state: nil))
    }
}
