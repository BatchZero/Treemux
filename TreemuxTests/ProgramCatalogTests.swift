import XCTest
@testable import Treemux

final class ProgramCatalogTests: XCTestCase {

    // MARK: - Process names

    func testIdentifiesEveryToolByProcessName() {
        let expectations: [(name: String, tool: AgentTool)] = [
            ("agy", .antigravity), ("antigravity", .antigravity),
            ("claude", .claudeCode), ("codex", .codex), ("opencode", .opencode), ("pi", .pi),
            ("amp", .amp), ("aider", .aider), ("cursor-agent", .cursorAgent), ("copilot", .copilot),
            ("goose", .goose), ("qwen", .qwenCode), ("qwen-code", .qwenCode),
            ("kiro", .kiroCLI), ("kiro-cli", .kiroCLI),
        ]
        for expectation in expectations {
            XCTAssertEqual(ProgramCatalog.identify(processName: expectation.name,
                                                   arguments: [expectation.name],
                                                   environment: [:]),
                           expectation.tool,
                           expectation.name)
            // Process names are matched case-insensitively.
            XCTAssertEqual(ProgramCatalog.identify(processName: expectation.name.uppercased(),
                                                   arguments: [],
                                                   environment: [:]),
                           expectation.tool,
                           expectation.name.uppercased())
        }
    }

    func testUnrelatedProcessesAreNotIdentified() {
        for name in ["zsh", "node", "python3", "vim", "agent", "amp-music", "claude-code-helper"] {
            XCTAssertNil(ProgramCatalog.identify(processName: name, arguments: [name], environment: [:]), name)
        }
    }

    // MARK: - argv needles

    func testIdentifiesNodeWrappersByArgvNeedles() {
        // gemini: `node …/gemini`
        XCTAssertEqual(ProgramCatalog.identify(processName: "node",
                                               arguments: ["node", "/opt/homebrew/bin/gemini", "--version"],
                                               environment: [:]),
                       .gemini)
        XCTAssertEqual(ProgramCatalog.identify(processName: "node",
                                               arguments: ["/opt/homebrew/opt/node/bin/node",
                                                           "/opt/homebrew/lib/node_modules/@google/gemini-cli/dist/index.js"],
                                               environment: [:]),
                       .gemini)
        // claude via npx
        XCTAssertEqual(ProgramCatalog.identify(processName: "node",
                                               arguments: ["node", "/Users/me/.npm/_npx/abc/node_modules/@anthropic-ai/claude-code/cli.js"],
                                               environment: [:]),
                       .claudeCode)
        // codex via npx
        XCTAssertEqual(ProgramCatalog.identify(processName: "node",
                                               arguments: ["node", "/Users/me/.npm/_npx/abc/node_modules/@openai/codex/bin/codex.js"],
                                               environment: [:]),
                       .codex)
        // opencode via npx
        XCTAssertEqual(ProgramCatalog.identify(processName: "node",
                                               arguments: ["node", "/x/opencode-ai/dist/index.js"],
                                               environment: [:]),
                       .opencode)
        // unrelated node script
        XCTAssertNil(ProgramCatalog.identify(processName: "node", arguments: ["node", "/x/index.js"], environment: [:]))
    }

    func testIdentifiesAiderPythonScript() {
        XCTAssertEqual(ProgramCatalog.identify(processName: "python3.12",
                                               arguments: ["python3.12", "/opt/homebrew/bin/aider", "--model", "gpt"],
                                               environment: [:]),
                       .aider)
        XCTAssertEqual(ProgramCatalog.identify(processName: "python3",
                                               arguments: ["python3", "-m", "aider"],
                                               environment: [:]),
                       .aider)
        // Only `aider` or `…/aider` count, not `aider.py` or `aiderx`.
        XCTAssertNil(ProgramCatalog.identify(processName: "python3",
                                             arguments: ["python3", "/opt/homebrew/bin/aider.py"],
                                             environment: [:]))
        XCTAssertNil(ProgramCatalog.identify(processName: "python3",
                                             arguments: ["python3", "/opt/homebrew/bin/aiderx"],
                                             environment: [:]))
    }

    // MARK: - environment markers

    func testEnvironmentMarkers() {
        XCTAssertEqual(ProgramCatalog.identify(processName: "node", arguments: ["node", "x.js"],
                                               environment: ["CLAUDECODE": "1"]),
                       .claudeCode)
        XCTAssertEqual(ProgramCatalog.identify(processName: "node", arguments: ["node", "index.js"],
                                               environment: ["CURSOR_AGENT": "1"]),
                       .cursorAgent)
        XCTAssertEqual(ProgramCatalog.identify(processName: "node",
                                               arguments: ["node", "/Users/me/.cursor/bin/index.js"],
                                               environment: ["CURSOR_AGENT": "1"]),
                       .cursorAgent)
        XCTAssertEqual(ProgramCatalog.identify(processName: "node", arguments: ["node", "x.js"],
                                               environment: ["PI_CODING_AGENT": "true"]),
                       .pi)
        XCTAssertEqual(ProgramCatalog.identify(processName: "node", arguments: ["node", "x.js"],
                                               environment: ["AI_AGENT": "pi"]),
                       .pi)
        // Exact value match: other values do not count.
        XCTAssertNil(ProgramCatalog.identify(processName: "node", arguments: ["node", "x.js"],
                                             environment: ["CLAUDECODE": "0"]))
    }

    func testCursorAgentMarkerRequiresIndexScript() {
        XCTAssertNil(ProgramCatalog.identify(processName: "node", arguments: ["node", "x.js"],
                                             environment: ["CURSOR_AGENT": "1"]),
                     "CURSOR_AGENT is inherited by cursor-agent's children; only trust it with index.js")
        XCTAssertEqual(ProgramCatalog.identify(processName: "cursor-agent", arguments: [], environment: [:]),
                       .cursorAgent)
    }

    func testGenericAgentMarker() {
        XCTAssertEqual(ProgramCatalog.identify(processName: "bash", arguments: ["bash", "-c", "npm test"],
                                               environment: ["AI_AGENT": "claude"]),
                       .genericAgent)
        XCTAssertNil(ProgramCatalog.identify(processName: "bash", arguments: ["bash"], environment: ["AI_AGENT": ""]))
        // Process identity wins over the generic marker.
        XCTAssertEqual(ProgramCatalog.identify(processName: "gemini", arguments: [], environment: ["AI_AGENT": "claude"]),
                       .gemini)
    }

    func testEnvironmentMarkersBeatProcessNames() {
        XCTAssertEqual(ProgramCatalog.identify(processName: "opencode", arguments: ["opencode"],
                                               environment: ["CLAUDECODE": "1"]),
                       .claudeCode)
    }

    func testIdentifyForegroundProcessSnapshot() {
        let snapshot = ForegroundProcessSnapshot(pid: 42,
                                                 name: "node",
                                                 executablePath: "/opt/homebrew/bin/node",
                                                 arguments: ["node", "/opt/homebrew/bin/gemini"],
                                                 environmentMarkers: ["AI_AGENT": "pi"])
        XCTAssertEqual(ProgramCatalog.identify(snapshot), .pi, "env marker wins over the argv needle")
    }

    // MARK: - shells & app IDs

    func testIsShell() {
        for shell in ["zsh", "bash", "fish", "sh", "dash", "tcsh", "nu", "elvish", "xonsh"] {
            XCTAssertTrue(ProgramCatalog.isShell(processName: shell), shell)
        }
        XCTAssertTrue(ProgramCatalog.isShell(processName: "ZSH"))
        for name in ["claude", "node", "python3", "vim", "zshrc", "bashful"] {
            XCTAssertFalse(ProgramCatalog.isShell(processName: name), name)
        }
    }

    func testToolForAppIDIsCaseInsensitive() {
        XCTAssertEqual(ProgramCatalog.tool(forAppID: "claude-code"), .claudeCode)
        XCTAssertEqual(ProgramCatalog.tool(forAppID: "Claude-Code"), .claudeCode)
        XCTAssertEqual(ProgramCatalog.tool(forAppID: "CODEX"), .codex)
        XCTAssertEqual(ProgramCatalog.tool(forAppID: "Kiro-CLI"), .kiroCLI)
        XCTAssertEqual(ProgramCatalog.tool(forAppID: "agent"), .genericAgent)
        XCTAssertNil(ProgramCatalog.tool(forAppID: "nope"))
        XCTAssertNil(ProgramCatalog.tool(forAppID: ""))
    }

    // MARK: - descriptors

    func testDescriptorsAreCompleteAndUnique() {
        let descriptors = AgentTool.allCases.map { ProgramCatalog.descriptor(for: $0) }
        XCTAssertEqual(descriptors.count, AgentTool.allCases.count)
        XCTAssertEqual(Set(descriptors.map(\.appID)).count, descriptors.count, "appIDs must be unique")
        XCTAssertEqual(Set(descriptors.map(\.symbolName)).count, descriptors.count, "symbolNames must be unique")
        XCTAssertEqual(Set(descriptors.map(\.displayName)).count, descriptors.count, "displayNames must be unique")
        for descriptor in descriptors {
            XCTAssertEqual(descriptor.tool.descriptor, descriptor, "AgentTool.descriptor round-trips")
            XCTAssertFalse(descriptor.displayName.isEmpty)
            XCTAssertFalse(descriptor.appID.isEmpty)
            XCTAssertFalse(descriptor.symbolName.isEmpty)
            XCTAssertTrue(descriptor.processNames.allSatisfy { $0 == $0.lowercased() },
                          "\(descriptor.tool) process names must be lowercase")
            // Every appID round-trips through tool(forAppID:).
            XCTAssertEqual(ProgramCatalog.tool(forAppID: descriptor.appID), descriptor.tool)
        }
    }

    func testKnownDescriptors() {
        XCTAssertEqual(AgentTool.claudeCode.descriptor.appID, "claude-code")
        XCTAssertEqual(AgentTool.claudeCode.descriptor.symbolName, "sparkle")
        XCTAssertEqual(AgentTool.pi.descriptor.displayName, "pi")
        XCTAssertEqual(AgentTool.gemini.descriptor.argvNeedles, ["/gemini"])
        XCTAssertEqual(AgentTool.cursorAgent.descriptor.environmentMarkers, ["CURSOR_AGENT": "1"])
        XCTAssertEqual(AgentTool.genericAgent.descriptor.processNames, [])
        XCTAssertEqual(AgentTool.genericAgent.descriptor.appID, "agent")
    }
}
