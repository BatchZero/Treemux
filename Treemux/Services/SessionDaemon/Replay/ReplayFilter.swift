//
//  ReplayFilter.swift
//  Treemux
//
//  Decides, per `ControlSequenceToken`, what a freshly attached client should
//  receive and where the "full redraw" checkpoints of a byte log are. Pure and
//  unit-testable; the daemon drives it in two modes:
//  - replay mode (`isReplay == true`): filtering a stored log for an attaching
//    client. Terminal queries and side-effect sequences are dropped, OSC 9 /
//    777 / 99 / BEL become offline events, OSC 7501 is parsed but not replayed
//    and OSC 7577 is skipped.
//  - live mode (`isReplay == false`): forwarding to attached clients. Everything
//    that is not a notification sequence is replayed; 7501 / 7577 are still
//    surfaced as decisions so the daemon can track them.
//
//  This file is shared by the GUI app, the `treemux-helper` executable and the
//  test bundle. It must stay free of UI frameworks and of any other app code.
//

import Foundation

/// What the daemon should do with a token.
enum ReplayDecision: Equatable, Sendable {
    /// Forward these exact bytes to the client.
    case replay(Data)
    /// Do not forward.
    case drop
    /// OSC 7501 `?` feature probe. In live mode the daemon must answer it on the
    /// PTY (before any DA1 response); in replay mode it must not be answered.
    case probe
    /// An event that happened while nobody was attached (replay mode only).
    case offlineEvent(DaemonEventType, title: String?, body: String?)
    /// A parsed OSC 7501 report (both modes; replay mode does not also replay it).
    case programStatus(ProgramStatusReport)
    /// A parsed OSC 7577 report (live mode only).
    case programResume(ProgramResumeReport)
}

/// Full-redraw points of a byte log. When the log has been truncated, replay
/// starts at the most recent checkpoint.
enum ReplayCheckpoint: Equatable, Sendable {
    case alternateScreenEnter
    case alternateScreenExit
    case clearScreen
    case promptStart
}

/// Decomposed `ESC [ … final` sequence.
struct ParsedCSI: Equatable, Sendable {
    /// Leading private marker (`<`, `=`, `>`, `?`) if any.
    var marker: UInt8?
    /// Parameter bytes after the marker (digits, `;`, `:`), plus any stray bytes.
    var parameters: [UInt8]
    var intermediates: [UInt8]
    /// Final byte (0x40–0x7E for well-formed sequences).
    var final: UInt8

    /// Parameters split on `;`; empty parameters are `nil`, defaults are not applied.
    /// Parses ASCII decimal digits directly without per-slice String allocations.
    var numbers: [Int?] {
        guard !parameters.isEmpty else { return [] }
        var result: [Int?] = []
        var value = 0
        var hasDigits = false
        var invalid = false
        for byte in parameters {
            if byte == 0x3B { // ';'
                result.append((hasDigits && !invalid) ? value : nil)
                value = 0
                hasDigits = false
                invalid = false
            } else if byte >= 0x30 && byte <= 0x39 {
                let digit = Int(byte - 0x30)
                if value <= (Int.max - digit) / 10 {
                    value = value * 10 + digit
                } else {
                    invalid = true
                }
                hasDigits = true
            } else {
                invalid = true
            }
        }
        result.append((hasDigits && !invalid) ? value : nil)
        return result
    }

    /// First numeric parameter (`nil` when absent or empty).
    var firstNumber: Int? {
        guard !parameters.isEmpty else { return nil }
        var value = 0
        var hasDigits = false
        for byte in parameters {
            if byte == 0x3B { break }
            guard byte >= 0x30 && byte <= 0x39 else { return nil }
            let digit = Int(byte - 0x30)
            guard value <= (Int.max - digit) / 10 else { return nil }
            value = value * 10 + digit
            hasDigits = true
        }
        return hasDigits ? value : nil
    }
}

/// OSC 9;4 progress report: `state` 0 = removed, 1 = normal, 2 = error, 3 = indeterminate, 4 = warning;
/// `percent` 0...100 when known.
struct OSC9Progress: Equatable, Sendable {
    var state: Int
    var percent: Double?
}

struct ReplayFilter: Sendable {

    /// `true` while filtering a stored log for an attaching client.
    let isReplay: Bool

    private(set) var lastCheckpoint: ReplayCheckpoint?
    /// Byte offset of the end of the last checkpoint token in the stream fed so far.
    private(set) var lastCheckpointOffset: UInt64 = 0
    private(set) var fedBytes: UInt64 = 0
    /// Whether the session is currently on the alternate screen (`?47`/`?1047`/`?1049`).
    private(set) var inAlternateScreen = false

    init(isReplay: Bool) {
        self.isReplay = isReplay
    }

    /// Processes one token and returns what to do with it.
    mutating func process(_ token: ControlSequenceToken) -> [ReplayDecision] {
        fedBytes += UInt64(token.raw.count)
        switch token.kind {
        case .text, .escape:
            return [.replay(token.raw)]
        case .control: // BEL
            return isReplay ? [.offlineEvent(.bell, title: nil, body: nil)] : [.drop]
        case .csi:
            return processCSI(token)
        case .osc:
            return processOSC(token)
        case .dcs:
            if isReplay, let body = Self.stringBody(token), Self.isDCSQuery(body) {
                return [.drop]
            }
            return [.replay(token.raw)]
        case .apc:
            // Kitty graphics (APC form) and theme sequences are idempotent; only queries are dropped.
            if isReplay, let body = Self.stringBody(token), Self.isKittyGraphicsQuery(body) {
                return [.drop]
            }
            return [.replay(token.raw)]
        case .pm, .sos:
            return [.replay(token.raw)]
        }
    }

    // MARK: - CSI

    private mutating func processCSI(_ token: ControlSequenceToken) -> [ReplayDecision] {
        let raw = token.raw
        guard raw.count >= 3 else { return [.replay(raw)] }
        // Fast path: check the final byte before allocating/parsing `ParsedCSI`.
        // >95% of terminal CSI traffic (SGR color `m`, cursor movement, erase)
        // cannot be a checkpoint (`h/l/J/H/f`) or a query (`c/n/q/t/p/u`).
        let finalByte = raw[raw.index(before: raw.endIndex)]
        let couldBeCheckpoint = finalByte == 0x68 || finalByte == 0x6C
            || finalByte == 0x4A || finalByte == 0x48 || finalByte == 0x66
        let couldBeQuery = isReplay && (
            finalByte == 0x63 || finalByte == 0x6E || finalByte == 0x71
            || finalByte == 0x74 || finalByte == 0x70 || finalByte == 0x75
        )
        guard couldBeCheckpoint || couldBeQuery else {
            return [.replay(raw)]
        }

        if let csi = Self.parseCSI(raw) {
            if couldBeCheckpoint, let checkpoint = Self.checkpoint(for: csi) {
                record(checkpoint)
            }
            if couldBeQuery, Self.isQuery(csi) {
                return [.drop]
            }
        }
        return [.replay(raw)]
    }

    /// `ESC [ … final` → components, or `nil` when `raw` is not a CSI.
    static func parseCSI(_ raw: Data) -> ParsedCSI? {
        raw.withUnsafeBytes { bytes -> ParsedCSI? in
            let count = bytes.count
            guard count >= 3, bytes[0] == 0x1B, bytes[1] == 0x5B else { return nil }
            let final = bytes[count - 1]
            var index = 2
            var marker: UInt8?
            let first = bytes[index]
            if first >= 0x3C && first <= 0x3F {
                marker = first
                index += 1
            }
            var parameters: [UInt8] = []
            while index < count - 1 {
                let b = bytes[index]
                guard b >= 0x30 && b <= 0x3F else { break }
                parameters.append(b)
                index += 1
            }
            var intermediates: [UInt8] = []
            while index < count - 1 {
                let b = bytes[index]
                guard b >= 0x20 && b <= 0x2F else { break }
                intermediates.append(b)
                index += 1
            }
            // Anything unexpected before the final byte (embedded C0, 8-bit garbage) stays with the parameters.
            if index < count - 1 {
                while index < count - 1 {
                    parameters.append(bytes[index])
                    index += 1
                }
            }
            return ParsedCSI(marker: marker, parameters: parameters, intermediates: intermediates, final: final)
        }
    }

    /// Checkpoints (recorded in both modes):
    /// `CSI ? 47/1047/1049 h|l` (alternate screen), `CSI 2 J`, and a cursor home
    /// `CSI H` / `CSI 1;1 H` (optionally followed by `CSI 0 J`).
    static func checkpoint(for csi: ParsedCSI) -> ReplayCheckpoint? {
        if csi.marker == 0x3F, csi.final == 0x68 || csi.final == 0x6C, // ? … h / l
           csi.numbers.contains(where: { $0 == 47 || $0 == 1047 || $0 == 1049 }) {
            return csi.final == 0x68 ? .alternateScreenEnter : .alternateScreenExit
        }
        if csi.marker == nil {
            if csi.final == 0x4A, csi.parameters == [0x32] { // CSI 2 J
                return .clearScreen
            }
            if csi.final == 0x48 || csi.final == 0x66, isHome(csi) { // CSI H / CSI f
                return .clearScreen
            }
        }
        return nil
    }

    /// Cursor addressed to the top-left corner (`CSI H`, `CSI 1;1 H`, `CSI 0;0 H`, `CSI ; H`, …).
    private static func isHome(_ csi: ParsedCSI) -> Bool {
        let numbers = csi.numbers
        let row = numbers.count > 0 ? (numbers[0] ?? 1) : 1
        let column = numbers.count > 1 ? (numbers[1] ?? 1) : 1
        return row <= 1 && column <= 1
    }

    /// Queries that only trigger a fresh reply with no visual value:
    /// DA1/DA2/DA3 (`CSI c`, `CSI > c`, `CSI = c`), DSR/CPR (`CSI 5 n`, `CSI 6 n`, `CSI ? 6 n`),
    /// XTVERSION (`CSI > q`), window/cell size reports (`CSI 14/16/18/19/21 t`, `CSI ? … t`),
    /// DECRQM (`CSI ? … $ p`), kitty keyboard query (`CSI ? u`).
    static func isQuery(_ csi: ParsedCSI) -> Bool {
        switch csi.final {
        case 0x63: // c — device attributes
            return true
        case 0x6E: // n — device status report
            return true
        case 0x71: // q
            return csi.marker == 0x3E // > … q — XTVERSION
        case 0x74: // t — window operations
            if csi.marker == 0x3F { return true }
            return [14, 16, 18, 19, 21].contains(csi.firstNumber ?? -1)
        case 0x70: // p — DECRQM (intermediate `$`)
            return csi.intermediates.contains(0x24)
        case 0x75: // u — kitty keyboard query
            return csi.marker == 0x3F
        default:
            return false
        }
    }

    // MARK: - OSC

    private mutating func processOSC(_ token: ControlSequenceToken) -> [ReplayDecision] {
        guard let body = Self.oscBody(token), let number = Self.oscNumber(body) else {
            return [.replay(token.raw)]
        }
        switch number {
        case 7501:
            guard let payload = Self.oscPayload(after: 7501, in: body) else { return [.replay(token.raw)] }
            if ProgramStatusParser.isProbe(payload) {
                return [.probe]
            }
            guard let report = ProgramStatusParser.parse(payload: payload) else {
                return isReplay ? [.drop] : [.replay(token.raw)]
            }
            return isReplay ? [.programStatus(report)] : [.replay(token.raw), .programStatus(report)]

        case 7577:
            // Resume reports are only accepted live; the time check would reject stale ones anyway.
            guard !isReplay else { return [.drop] }
            if let payload = Self.oscPayload(after: 7577, in: body),
               let report = ProgramResumeParser.parse(payload: payload) {
                return [.replay(token.raw), .programResume(report)]
            }
            return [.replay(token.raw)]

        case 9:
            guard let payload = Self.oscPayload(after: 9, in: body) else { return [.replay(token.raw)] }
            if Self.osc9Progress(in: payload) != nil {
                // Progress is tracked by the daemon (see `OSC9Progress`); stale reports are not replayed.
                return isReplay ? [.drop] : [.replay(token.raw)]
            }
            return isReplay ? [.offlineEvent(.notify, title: nil, body: Self.text(payload))] : [.drop]

        case 52, 50:
            // Clipboard write / read, font change: side effects with no replay value.
            return isReplay ? [.drop] : [.replay(token.raw)]

        case 133:
            if let payload = Self.oscPayload(after: 133, in: body), Self.isPromptStart(payload) {
                record(.promptStart)
            }
            // Prompt / command markers are replayed in both modes; `commandFinished` events are
            // emitted live by the daemon from the token (see `commandExitCode(in:)`).
            return [.replay(token.raw)]

        case 777:
            if let (title, message) = Self.osc777Notification(in: body) {
                return isReplay ? [.offlineEvent(.notify, title: title, body: message)] : [.drop]
            }
            return [.replay(token.raw)]

        case 99:
            if let message = Self.osc99Notification(in: body) {
                return isReplay ? [.offlineEvent(.notify, title: nil, body: message)] : [.drop]
            }
            return [.replay(token.raw)]

        case 4, 10, 11, 12, 21, 110...119:
            // Color set / reset / query: drop the `?` queries, keep explicit values.
            if isReplay, let payload = Self.oscPayload(after: number, in: body), Self.isColorQuery(payload) {
                return [.drop]
            }
            return [.replay(token.raw)]

        default:
            return [.replay(token.raw)]
        }
    }

    private mutating func record(_ checkpoint: ReplayCheckpoint) {
        lastCheckpoint = checkpoint
        lastCheckpointOffset = fedBytes
        switch checkpoint {
        case .alternateScreenEnter:
            inAlternateScreen = true
        case .alternateScreenExit:
            inAlternateScreen = false
        case .clearScreen, .promptStart:
            break
        }
    }

    // MARK: - Sequence introspection helpers (for the daemon)

    /// Content between `ESC ]` and the terminator of an OSC token.
    static func oscBody(_ token: ControlSequenceToken) -> Data? {
        guard token.kind == .osc else { return nil }
        return introducerContent(token)
    }

    /// Content between the two-byte introducer and the terminator of a DCS / APC / PM / SOS token.
    static func stringBody(_ token: ControlSequenceToken) -> Data? {
        switch token.kind {
        case .dcs, .apc, .pm, .sos: return introducerContent(token)
        default: return nil
        }
    }

    private static func introducerContent(_ token: ControlSequenceToken) -> Data? {
        let raw = token.raw
        guard raw.count >= 2, raw[raw.startIndex] == 0x1B else { return nil }
        let terminatorLength: Int
        switch token.terminator {
        case 0x07: terminatorLength = 1
        case 0x1B: terminatorLength = 2
        default: terminatorLength = 0
        }
        let start = raw.startIndex + 2
        let end = raw.endIndex - terminatorLength
        guard start <= end else { return Data() }
        return raw[start..<end]
    }

    /// Leading integer code of an OSC body (`7501;…` → `7501`); `nil` when the
    /// body does not start with digits followed by `;` or the end.
    static func oscNumber(_ body: Data) -> Int? {
        var value = 0
        var index = body.startIndex
        var digits = 0
        while index < body.endIndex, let digit = Self.digitValue(body[index]) {
            value = value * 10 + digit
            digits += 1
            index += 1
            if digits > 7 { return nil }
        }
        guard digits > 0, index == body.endIndex || body[index] == 0x3B else { return nil }
        return value
    }

    /// Bytes after `<number>;`; `nil` when the OSC is not that number. An OSC
    /// with no payload at all (`ESC ] 7501 ST`) yields empty data.
    static func oscPayload(after number: Int, in body: Data) -> Data? {
        guard oscNumber(body) == number else { return nil }
        guard let semicolon = body.firstIndex(of: 0x3B) else { return Data() }
        return body[body.index(after: semicolon)...]
    }

    /// OSC 9;4 → progress (`OSC 9 ; 4 ; state [; progress]`), `nil` for plain notifications.
    static func osc9Progress(in payload: Data) -> OSC9Progress? {
        let parts = payload.split(separator: 0x3B, omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0] == Data([0x34]), let state = Int(text(parts[1])) else { return nil }
        let percent = parts.count > 2 ? Double(text(parts[2])) : nil
        return OSC9Progress(state: state, percent: percent.flatMap { $0.isFinite ? $0 : nil })
    }

    /// OSC 133 marker: command letter (`A`, `B`, `C`, `D`) and the `;`-separated parameters.
    static func osc133Marker(in body: Data) -> (command: Character, params: [String])? {
        guard let payload = oscPayload(after: 133, in: body), let first = payload.first else { return nil }
        let command = Character(UnicodeScalar(first))
        let remainder = payload.dropFirst()
        guard !remainder.isEmpty else { return (command, []) }
        guard remainder.first == 0x3B else { return nil }
        let params = text(remainder.dropFirst()).split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        return (command, params)
    }

    /// Exit code carried by `OSC 133;D;<exit>`, `nil` for other markers or `D` without a code.
    static func commandExitCode(in body: Data) -> Int32? {
        guard let marker = osc133Marker(in: body), marker.command == "D" else { return nil }
        return marker.params.first.flatMap { Int32($0) }
    }

    /// OSC 0 / OSC 2 title (`nil` for OSC 1, which only sets the icon).
    static func oscTitle(in body: Data) -> String? {
        guard let number = oscNumber(body), number == 0 || number == 2, let payload = oscPayload(after: number, in: body) else {
            return nil
        }
        return text(payload)
    }

    /// OSC 7 `file://<host>/<path>` → percent-decoded path. Any host is accepted.
    static func oscDirectory(in body: Data) -> String? {
        guard let payload = oscPayload(after: 7, in: body), payload.count >= 8,
              payload.prefix(7).elementsEqual("file://".utf8) else { return nil }
        let afterScheme = payload.dropFirst(7)
        // Skip the authority (host) up to the path separator.
        var path = afterScheme
        if let slash = afterScheme.firstIndex(of: 0x2F) {
            path = afterScheme[slash...]
        } else {
            return nil
        }
        let decoded = percentDecoded(path)
        return decoded.isEmpty ? nil : decoded
    }

    /// OSC 777;notify;<title>;<body> → `(title, body)`; `nil` for other commands.
    static func osc777Notification(in body: Data) -> (String?, String?)? {
        guard let payload = oscPayload(after: 777, in: body) else { return nil }
        let parts = payload.split(separator: 0x3B, maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0].elementsEqual("notify".utf8) else { return nil }
        let title = parts.count > 1 ? text(parts[1]) : ""
        let message = parts.count > 2 ? text(parts[2]) : nil
        return (title.isEmpty ? nil : title, message)
    }

    /// OSC 99;<metadata>;<message> → message; `nil` for `99;c` (close) and malformed bodies.
    static func osc99Notification(in body: Data) -> String? {
        guard let payload = oscPayload(after: 99, in: body) else { return nil }
        let parts = payload.split(separator: 0x3B, maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        return text(parts[1])
    }

    /// OSC 4/10/11/12/… with a `?` in any slot is a color query.
    static func isColorQuery(_ payload: Data) -> Bool {
        payload.split(separator: 0x3B, omittingEmptySubsequences: false)
            .contains { $0.count == 1 && $0[$0.startIndex] == 0x3F }
    }

    /// DCS queries: XTGETTCAP (`DCS + q …`), DECRQSS (`DCS $ q …`) and kitty graphics queries.
    static func isDCSQuery(_ body: Data) -> Bool {
        let head = body.prefix(3).filter { $0 != 0x20 }
        if head.starts(with: [0x2B, 0x71]) || head.starts(with: [0x24, 0x71]) { return true } // "+q", "$q"
        return isKittyGraphicsQuery(body)
    }

    /// Kitty graphics control keys that request a response / transmit image data.
    static let kittyQueryKeys: Set<String> = ["a=q", "a=I", "t=i", "t=T"]

    /// `true` for kitty graphics sequences (`DCS @ …` / `APC G …`) whose control data carries a query key.
    static func isKittyGraphicsQuery(_ body: Data) -> Bool {
        guard let first = body.first, first == 0x40 || first == 0x47 else { return false } // "@" or "G"
        var control: [UInt8] = []
        for byte in body.dropFirst() {
            if byte == 0x3B { break } // the payload follows
            control.append(byte)
        }
        // Control keys are separated by "," (kitty) or ";" (some emulators).
        let pieces = control.split(separator: 0x2C, omittingEmptySubsequences: false)
            .flatMap { $0.split(separator: 0x3B, omittingEmptySubsequences: false) }
        return pieces.contains { kittyQueryKeys.contains(text($0)) }
    }

    private static func isPromptStart(_ payload: Data) -> Bool {
        guard let first = payload.first, first == 0x41 else { return false } // "A"
        return payload.count == 1 || payload[payload.index(after: payload.startIndex)] == 0x3B
    }

    // MARK: - Small utilities

    private static func digitValue(_ byte: UInt8) -> Int? {
        (0x30...0x39).contains(byte) ? Int(byte - 0x30) : nil
    }

    private static func text<S: Collection>(_ bytes: S) -> String where S.Element == UInt8 {
        String(decoding: bytes, as: UTF8.self)
    }

    private static func percentDecoded<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        let array = Array(bytes)
        var decoded: [UInt8] = []
        decoded.reserveCapacity(array.count)
        var index = 0
        while index < array.count {
            if array[index] == 0x25, index + 2 < array.count,
               let high = hexValue(array[index + 1]), let low = hexValue(array[index + 2]) {
                decoded.append(high << 4 | low)
                index += 3
            } else {
                decoded.append(array[index])
                index += 1
            }
        }
        return String(decoding: decoded, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }
}

extension ProgramStatusTracker {

    /// Applies an OSC 9;4 report: state 0 clears the progress-derived root
    /// record, any other state maps to a root `working` record.
    mutating func apply(_ progress: OSC9Progress, at now: Date) {
        if progress.state == 0 {
            progressCleared(at: now)
        } else {
            progressReport(state: progress.percent, at: now)
        }
    }
}
