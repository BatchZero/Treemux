//
//  ProgramCatalog.swift
//  Treemux
//

import Foundation

/// AI coding tools treemux can recognise, in descending order of "specificity"
/// for the rule table (the order only matters for the per-rule passes, every
/// rule below is unambiguous across tools).
enum AgentTool: String, CaseIterable, Codable, Equatable, Sendable {
    case antigravity
    case claudeCode
    case codex
    case opencode
    case pi
    case gemini
    case amp
    case aider
    case cursorAgent
    case copilot
    case goose
    case qwenCode
    case kiroCLI
    /// Fallback for "some agent is driving this pane" without a known identity.
    case genericAgent
}

/// Static description of a tool: identity rules plus UI metadata.
struct AgentToolDescriptor: Equatable, Sendable {
    let tool: AgentTool
    /// Stable identifier shared with OSC 7501 `app=` values (e.g. "claude-code").
    let appID: String
    let displayName: String
    /// SF Symbol name (must exist on macOS 15).
    let symbolName: String
    /// Executable basenames, lowercased (matched against the process name).
    let processNames: [String]
    /// Substrings matched (case-insensitively) against any argv element,
    /// e.g. "@anthropic-ai/claude-code", "/gemini", "opencode-ai", "@openai/codex".
    let argvNeedles: [String]
    /// Exact environment `key=value` pairs. Any single pair matching identifies the tool.
    let environmentMarkers: [String: String]
}

extension AgentTool {
    /// Convenience: `ProgramCatalog.descriptor(for:)`.
    var descriptor: AgentToolDescriptor { ProgramCatalog.descriptor(for: self) }
}

/// Rule table mapping a foreground process (name / argv / environment) to an
/// `AgentTool`. Pure data + pure functions so it can be reused unchanged by the
/// session daemon. Rules come from the research report, appendix A.6.
enum ProgramCatalog {

    // MARK: - Public API

    /// Identifies the AI tool behind a process.
    ///
    /// Priority: environment markers (exact key + value) > process names > argv
    /// needles > aider script path > generic `AI_AGENT` marker. Returns `nil`
    /// when the process is not a known agent.
    static func identify(processName: String, arguments: [String], environment: [String: String]) -> AgentTool? {
        // 1. Environment markers. cursor-agent is the one marker that is only
        //    trusted together with its `index.js` script: it is really
        //    `node index.js` and `CURSOR_AGENT=1` is inherited by every child.
        if !environment.isEmpty {
            for descriptor in envMarkerDescriptors {
                let markerMatches = descriptor.environmentMarkers.contains { key, value in
                    environment[key] == value
                }
                guard markerMatches else { continue }
                if descriptor.tool == .cursorAgent, !arguments.contains(where: isIndexScript) { continue }
                return descriptor.tool
            }
        }

        // 2. Executable basename (`comm`).
        let name = normalize(processName)
        if let tool = processNameLookup[name] {
            return tool
        }

        if !arguments.isEmpty {
            // 3. argv needles (npx / node script paths).
            let loweredArguments = arguments.map { $0.lowercased() }
            for descriptor in argvNeedleDescriptors {
                let needleMatches = loweredArguments.contains { argument in
                    descriptor.argvNeedles.contains { argument.contains($0) }
                }
                if needleMatches { return descriptor.tool }
            }

            // 4. aider is a Python script: `python3 …/aider` or `python3 -m aider`.
            if arguments.contains(where: { $0 == "aider" || $0.hasSuffix("/aider") }) {
                return .aider
            }
        }

        // 5. Generic convention: pi (and other agents) export `AI_AGENT=<name>`
        //    for their children. An unknown name still means "some agent".
        if !environment.isEmpty,
           let agent = environment[Self.genericAgentEnvironmentKey], !agent.isEmpty {
            return agent == "pi" ? .pi : .genericAgent
        }

        return nil
    }

    /// Convenience overload for a foreground snapshot.
    static func identify(_ process: ForegroundProcessSnapshot) -> AgentTool? {
        identify(processName: process.name,
                 arguments: process.arguments,
                 environment: process.environmentMarkers)
    }

    static func descriptor(for tool: AgentTool) -> AgentToolDescriptor {
        switch tool {
        case .antigravity:
            AgentToolDescriptor(
                tool: .antigravity,
                appID: "antigravity",
                displayName: "Antigravity",
                symbolName: "pyramid",
                processNames: ["agy", "antigravity"],
                argvNeedles: ["antigravity"],
                environmentMarkers: [:]
            )
        case .claudeCode:
            AgentToolDescriptor(
                tool: .claudeCode,
                appID: "claude-code",
                displayName: "Claude Code",
                symbolName: "sparkle",
                processNames: ["claude"],
                argvNeedles: ["@anthropic-ai/claude-code"],
                environmentMarkers: ["CLAUDECODE": "1"]
            )
        case .codex:
            AgentToolDescriptor(
                tool: .codex,
                appID: "codex",
                displayName: "Codex",
                symbolName: "chevron.left.forwardslash.chevron.right",
                processNames: ["codex"],
                argvNeedles: ["@openai/codex"],
                environmentMarkers: [:]
            )
        case .opencode:
            AgentToolDescriptor(
                tool: .opencode,
                appID: "opencode",
                displayName: "OpenCode",
                symbolName: "curlybraces.square",
                processNames: ["opencode"],
                argvNeedles: ["opencode-ai"],
                environmentMarkers: [:]
            )
        case .pi:
            AgentToolDescriptor(
                tool: .pi,
                appID: "pi",
                displayName: "pi",
                symbolName: "pi",
                processNames: ["pi"],
                argvNeedles: [],
                environmentMarkers: ["PI_CODING_AGENT": "true", "AI_AGENT": "pi"]
            )
        case .gemini:
            AgentToolDescriptor(
                tool: .gemini,
                appID: "gemini",
                displayName: "Gemini CLI",
                symbolName: "wand.and.stars",
                processNames: ["gemini"],
                argvNeedles: ["/gemini"],
                environmentMarkers: [:]
            )
        case .amp:
            AgentToolDescriptor(
                tool: .amp,
                appID: "amp",
                displayName: "Amp",
                symbolName: "bolt",
                processNames: ["amp"],
                argvNeedles: [],
                environmentMarkers: [:]
            )
        case .aider:
            AgentToolDescriptor(
                tool: .aider,
                appID: "aider",
                displayName: "Aider",
                symbolName: "text.bubble",
                processNames: ["aider"],
                argvNeedles: [],
                environmentMarkers: [:]
            )
        case .cursorAgent:
            AgentToolDescriptor(
                tool: .cursorAgent,
                appID: "cursor-agent",
                displayName: "Cursor Agent",
                symbolName: "cursorarrow",
                processNames: ["cursor-agent"],
                argvNeedles: [],
                environmentMarkers: ["CURSOR_AGENT": "1"]
            )
        case .copilot:
            AgentToolDescriptor(
                tool: .copilot,
                appID: "copilot",
                displayName: "GitHub Copilot",
                symbolName: "person.crop.circle.dashed",
                processNames: ["copilot"],
                argvNeedles: [],
                environmentMarkers: [:]
            )
        case .goose:
            AgentToolDescriptor(
                tool: .goose,
                appID: "goose",
                displayName: "Goose",
                symbolName: "bird",
                processNames: ["goose"],
                argvNeedles: [],
                environmentMarkers: [:]
            )
        case .qwenCode:
            AgentToolDescriptor(
                tool: .qwenCode,
                appID: "qwen-code",
                displayName: "Qwen Code",
                symbolName: "q.circle",
                processNames: ["qwen", "qwen-code"],
                argvNeedles: [],
                environmentMarkers: [:]
            )
        case .kiroCLI:
            AgentToolDescriptor(
                tool: .kiroCLI,
                appID: "kiro-cli",
                displayName: "Kiro CLI",
                symbolName: "k.circle",
                processNames: ["kiro", "kiro-cli"],
                argvNeedles: [],
                environmentMarkers: [:]
            )
        case .genericAgent:
            AgentToolDescriptor(
                tool: .genericAgent,
                appID: "agent",
                displayName: "Agent",
                symbolName: "brain",
                processNames: [],
                argvNeedles: [],
                environmentMarkers: [:]
            )
        }
    }

    /// Looks a tool up by its stable app identifier (OSC 7501 `app=`), case-insensitive.
    static func tool(forAppID id: String) -> AgentTool? {
        appIDLookup[id.lowercased()]
    }

    /// `true` for the shells treemux expects to sit at the bottom of a pane.
    static func isShell(processName: String) -> Bool {
        shellNames.contains(normalize(processName))
    }

    // MARK: - Internals

    /// Environment variable used as the generic "an agent owns this subtree" marker.
    static let genericAgentEnvironmentKey = "AI_AGENT"

    private static let shellNames: Set<String> = [
        "zsh", "bash", "fish", "sh", "dash", "tcsh", "nu", "elvish", "xonsh",
    ]

    /// All descriptors in `AgentTool.allCases` order.
    static let allDescriptors: [AgentToolDescriptor] = AgentTool.allCases.map(descriptor(for:))

    private static let envMarkerDescriptors: [AgentToolDescriptor] = allDescriptors.filter { !$0.environmentMarkers.isEmpty }
    private static let argvNeedleDescriptors: [AgentToolDescriptor] = allDescriptors.filter { !$0.argvNeedles.isEmpty }

    private static let processNameLookup: [String: AgentTool] = {
        var map: [String: AgentTool] = [:]
        for descriptor in allDescriptors {
            for processName in descriptor.processNames where map[processName] == nil {
                map[processName] = descriptor.tool
            }
        }
        return map
    }()

    private static let appIDLookup: [String: AgentTool] = {
        var map: [String: AgentTool] = [:]
        for descriptor in allDescriptors {
            let key = descriptor.appID.lowercased()
            if map[key] == nil { map[key] = descriptor.tool }
        }
        return map
    }()

    /// Lowercases the executable basename; also tolerates login-shell names ("-zsh").
    private static func normalize(_ processName: String) -> String {
        var slice = Substring(processName)
        while slice.count > 1, slice.last == "/" {
            slice = slice.dropLast()
        }
        if let slash = slice.lastIndex(of: "/") {
            let after = slice.index(after: slash)
            if after < slice.endIndex {
                slice = slice[after...]
            }
        }
        if slice.first == "-" {
            slice = slice.dropFirst()
        }
        return slice.lowercased()
    }

    /// `index.js` or `…/index.js` — the cursor-agent entry script.
    private static func isIndexScript(_ argument: String) -> Bool {
        argument == "index.js" || argument.hasSuffix("/index.js")
    }
}
