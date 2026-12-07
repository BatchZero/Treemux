//
//  VTEmulator.swift
//  Treemux
//
//  Headless VT100/VT220/xterm-256color/truecolor/Kitty-keyboard terminal state
//  machine embedded in `treemux-helper server`.
//
//  Responsibilities:
//  - Maintains authoritative primary + alternate screen grids, scrollback,
//    cursor, SGR brush, scroll region, tab stops, dynamic palette, and modes.
//  - Generates exact offline responses to terminal queries (DA1/DA2, DSR/CPR,
//    DECRQM, XTVERSION, OSC 10/11/12/4, Kitty keyboard ?u, CSI 14/16/18t,
//    DECRQSS) when no client is attached so TUIs never time out offline.
//  - Serializes deterministic, lossless ANSI replay streams on client attach,
//    eliminating ring-buffer truncation and mode drift.
//  - Encodes and decodes compact binary `.snap` snapshots for disk persistence
//    across server and OS restarts.
//

import Foundation

/// Incremental UTF-8 decoder that safely bridges multi-byte sequences split
/// across arbitrary PTY read chunks.
struct VTUTF8StreamDecoder: Equatable, Sendable {
    private var pending: [UInt8] = []

    mutating func decode(_ bytes: Data, emit: (UnicodeScalar) -> Void) {
        if bytes.isEmpty { return }
        if !pending.isEmpty {
            pending.append(contentsOf: bytes)
            let combined = pending
            pending.removeAll(keepingCapacity: true)
            decodeSlice(combined, emit: emit)
        } else {
            bytes.withUnsafeBytes { raw in
                guard let buf = raw.bindMemory(to: UInt8.self).baseAddress else { return }
                decodeBuffer(buf, count: raw.count, emit: emit)
            }
        }
    }

    mutating func flush(emit: (UnicodeScalar) -> Void) {
        if !pending.isEmpty {
            emit("\u{FFFD}")
            pending.removeAll(keepingCapacity: true)
        }
    }

    private mutating func decodeSlice(_ bytes: [UInt8], emit: (UnicodeScalar) -> Void) {
        bytes.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            decodeBuffer(base, count: ptr.count, emit: emit)
        }
    }

    private mutating func decodeBuffer(_ base: UnsafePointer<UInt8>, count: Int, emit: (UnicodeScalar) -> Void) {
        var i = 0
        while i < count {
            let b0 = base[i]
            if b0 < 0x80 {
                emit(UnicodeScalar(b0))
                i += 1
                continue
            }

            let expectedLen: Int
            if (b0 & 0xE0) == 0xC0 {
                expectedLen = 2
            } else if (b0 & 0xF0) == 0xE0 {
                expectedLen = 3
            } else if (b0 & 0xF8) == 0xF0 {
                expectedLen = 4
            } else {
                emit("\u{FFFD}")
                i += 1
                continue
            }

            if i + expectedLen > count {
                // Incomplete sequence at chunk tail: buffer for the next read.
                pending.append(contentsOf: UnsafeBufferPointer(start: base + i, count: count - i))
                return
            }

            var valid = true
            for k in 1..<expectedLen {
                if (base[i + k] & 0xC0) != 0x80 {
                    valid = false
                    break
                }
            }
            if !valid {
                emit("\u{FFFD}")
                i += 1
                continue
            }

            var codepoint: UInt32 = 0
            switch expectedLen {
            case 2:
                codepoint = (UInt32(b0 & 0x1F) << 6) | UInt32(base[i + 1] & 0x3F)
                if codepoint < 0x80 { valid = false }
            case 3:
                codepoint = (UInt32(b0 & 0x0F) << 12)
                    | (UInt32(base[i + 1] & 0x3F) << 6)
                    | UInt32(base[i + 2] & 0x3F)
                if codepoint < 0x800 || (codepoint >= 0xD800 && codepoint <= 0xDFFF) { valid = false }
            case 4:
                codepoint = (UInt32(b0 & 0x07) << 18)
                    | (UInt32(base[i + 1] & 0x3F) << 12)
                    | (UInt32(base[i + 2] & 0x3F) << 6)
                    | UInt32(base[i + 3] & 0x3F)
                if codepoint < 0x10000 || codepoint > 0x10FFFF { valid = false }
            default:
                valid = false
            }

            if valid, let scalar = UnicodeScalar(codepoint) {
                emit(scalar)
                i += expectedLen
            } else {
                emit("\u{FFFD}")
                i += 1
            }
        }
    }
}

/// Complete headless terminal emulator owned by `DaemonSession`.
final class VTEmulator {
    /// Snapshot binary magic + format version (`"TMXS"`).
    static let snapshotMagic: [UInt8] = [0x54, 0x4D, 0x58, 0x53]
    static let snapshotVersion: UInt16 = 1

    private(set) var rows: Int
    private(set) var cols: Int
    let maxScrollback: Int

    private(set) var primary: VTScreenBuffer
    private(set) var alternate: VTScreenBuffer
    private(set) var modes = VTModes()
    private(set) var currentStyle = VTCellStyle.default
    private(set) var currentHyperlinkID: UInt32 = 0
    private(set) var hyperlinks: [UInt32: String] = [:]
    private var hyperlinkByURL: [String: UInt32] = [:]
    private var nextHyperlinkID: UInt32 = 1

    private(set) var palette = VTPaletteOverrides()
    private(set) var title: String?
    private(set) var workingDirectory: String?

    private var savedPrimaryCursor = VTSavedCursor()
    private var savedAlternateCursor = VTSavedCursor()
    private var tabStops: Set<Int> = []
    private var lastGraphicScalar: UnicodeScalar?
    private var utf8Decoder = VTUTF8StreamDecoder()
    private var tokenizer = ControlSequenceTokenizer()

    /// Tracks whether any visible/mode state changed since the last snapshot save.
    private(set) var dirtyRevision: UInt64 = 0

    /// Optional G0/G1 DEC Special Graphics (line drawing) charset flags.
    private var g0LineDrawing = false
    private var g1LineDrawing = false
    private var activeCharsetG1 = false

    init(rows: Int, cols: Int, maxScrollback: Int = VTScreenBuffer.defaultMaxScrollback) {
        let r = max(1, rows)
        let c = max(1, cols)
        self.rows = r
        self.cols = c
        self.maxScrollback = max(0, maxScrollback)
        self.primary = VTScreenBuffer(rows: r, cols: c, maxScrollback: maxScrollback)
        self.alternate = VTScreenBuffer(rows: r, cols: c, maxScrollback: 0)
        self.tabStops = Self.defaultTabStops(cols: c)
    }

    var activeScreen: VTScreenBuffer {
        modes.inAlternateScreen ? alternate : primary
    }

    private func withActiveScreen<T>(_ body: (inout VTScreenBuffer) -> T) -> T {
        if modes.inAlternateScreen {
            return body(&alternate)
        } else {
            return body(&primary)
        }
    }

    var cursorRow: Int { activeScreen.cursorRow }
    var cursorCol: Int { activeScreen.cursorCol }
    var inAlternateScreen: Bool { modes.inAlternateScreen }

    // MARK: - Feeding data & tokens

    /// Feeds raw PTY bytes through the internal tokenizer and updates VT state.
    /// Returns any offline query reply payloads that should be written back to the PTY
    /// when `generateOfflineReplies` is true (i.e. no client is attached).
    @discardableResult
    func feed(_ data: Data, generateOfflineReplies: Bool = false) -> [Data] {
        guard !data.isEmpty else { return [] }
        var replies: [Data] = []
        tokenizer.feed(data) { token in
            apply(token, generateOfflineReplies: generateOfflineReplies, replies: &replies)
        }
        return replies
    }

    /// Feeds an already-tokenized `ControlSequenceToken` (avoiding double tokenization
    /// inside `DaemonSession.ingest`).
    func apply(
        _ token: ControlSequenceToken,
        generateOfflineReplies: Bool,
        replies: inout [Data]
    ) {
        dirtyRevision &+= 1
        switch token.kind {
        case .text:
            processText(token.raw)
        case .control:
            // BEL (0x07) has no grid mutation; handled as an event by DaemonSession.
            break
        case .escape:
            processEscape(token.raw)
        case .csi:
            processCSI(token.raw, generateOfflineReplies: generateOfflineReplies, replies: &replies)
        case .osc:
            processOSC(token.raw, terminator: token.terminator, generateOfflineReplies: generateOfflineReplies, replies: &replies)
        case .dcs:
            processDCS(token.raw, generateOfflineReplies: generateOfflineReplies, replies: &replies)
        case .apc, .pm, .sos:
            break
        }
    }

    /// Resizes both primary and alternate screens and refreshes default tab stops.
    func resize(rows newRows: Int, cols newCols: Int) {
        let r = max(1, newRows)
        let c = max(1, newCols)
        guard r != rows || c != cols else { return }
        primary.resize(rows: r, cols: c)
        alternate.resize(rows: r, cols: c)
        rows = r
        cols = c
        tabStops = tabStops.filter { $0 < c }
        var col = 8
        while col < c {
            if !tabStops.contains(col) && col >= 8 {
                tabStops.insert(col)
            }
            col += 8
        }
        dirtyRevision &+= 1
    }

    /// Full reset (`RIS` / `ESC c`).
    func hardReset() {
        primary = VTScreenBuffer(rows: rows, cols: cols, maxScrollback: maxScrollback)
        alternate = VTScreenBuffer(rows: rows, cols: cols, maxScrollback: 0)
        modes = VTModes()
        currentStyle = .default
        currentHyperlinkID = 0
        hyperlinks.removeAll()
        hyperlinkByURL.removeAll()
        nextHyperlinkID = 1
        palette = VTPaletteOverrides()
        savedPrimaryCursor = VTSavedCursor()
        savedAlternateCursor = VTSavedCursor()
        tabStops = Self.defaultTabStops(cols: cols)
        lastGraphicScalar = nil
        g0LineDrawing = false
        g1LineDrawing = false
        activeCharsetG1 = false
        utf8Decoder = VTUTF8StreamDecoder()
        dirtyRevision &+= 1
    }

    /// Soft reset (`DECSTR` / `CSI ! p`).
    func softReset() {
        currentStyle = .default
        modes.insertMode = false
        modes.originMode = false
        modes.autoWrap = true
        modes.cursorVisible = true
        modes.applicationCursorKeys = false
        modes.applicationKeypad = false
        modes.cursorShape = .default
        withActiveScreen { screen in
            screen.scrollTop = 0
            screen.scrollBottom = rows - 1
            screen.pendingWrap = false
        }
        savedPrimaryCursor = VTSavedCursor()
        savedAlternateCursor = VTSavedCursor()
        g0LineDrawing = false
        g1LineDrawing = false
        activeCharsetG1 = false
        dirtyRevision &+= 1
    }

    /// Injects restored historical lines (e.g. from a previous `.snap` before a
    /// server or OS restart) into the primary screen scrollback/grid along with
    /// an optional visual divider banner.
    func seedFromRestoredSnapshot(_ previous: VTEmulator, dividerLabel: String? = nil) {
        var combined: [VTLine] = previous.primary.scrollbackLines
        // Trim trailing completely empty rows from the previous visible screen.
        var lastNonEmpty = previous.primary.lines.count - 1
        while lastNonEmpty >= 0 && previous.primary.lines[lastNonEmpty].trimmedLength() == 0 {
            lastNonEmpty -= 1
        }
        if lastNonEmpty >= 0 {
            combined.append(contentsOf: previous.primary.lines[0...lastNonEmpty])
        }
        if let dividerLabel, !dividerLabel.isEmpty {
            var line = VTLine(cols: cols)
            var dimStyle = VTCellStyle.default
            dimStyle.flags.insert(.dim)
            var col = 0
            for scalar in dividerLabel.unicodeScalars where col < cols {
                let w = VTCharWidth.width(of: scalar)
                if w == 0 { continue }
                if Int(w) == 2 && col + 1 >= cols { break }
                line.cells[col] = VTCell(text: String(scalar), width: w, style: dimStyle, hyperlinkID: 0)
                if w == 2 && col + 1 < cols {
                    line.cells[col + 1] = VTCell.wideContinuation(style: dimStyle)
                }
                col += Int(w)
            }
            combined.append(line)
        }
        guard !combined.isEmpty else { return }

        // Put the tail on the active screen (up to `rows - 1` so the new shell
        // prompt starts cleanly on the next row) and everything above into scrollback.
        let keepVisible = min(combined.count, max(0, rows - 1))
        let scrollCount = combined.count - keepVisible
        if scrollCount > 0 {
            primary.replaceScrollback(Array(combined[0..<scrollCount]))
        }
        for i in 0..<keepVisible {
            var line = combined[scrollCount + i]
            line.resize(to: cols)
            primary.lines[i] = line
        }
        primary.cursorRow = min(keepVisible, rows - 1)
        primary.cursorCol = 0
        primary.pendingWrap = false
        if title == nil { title = previous.title }
        if workingDirectory == nil { workingDirectory = previous.workingDirectory }
        dirtyRevision &+= 1
    }

    // MARK: - Text & C0 control processing

    private func processText(_ data: Data) {
        utf8Decoder.decode(data) { scalar in
            handleScalar(scalar)
        }
    }

    private func handleScalar(_ scalar: UnicodeScalar) {
        let v = scalar.value
        if v < 0x20 {
            switch v {
            case 0x08: // BS
                withActiveScreen { screen in
                    screen.pendingWrap = false
                    if screen.cursorCol > 0 { screen.cursorCol -= 1 }
                }
            case 0x09: // HT (Tab)
                withActiveScreen { screen in
                    screen.pendingWrap = false
                    let next = nextTabStop(after: screen.cursorCol)
                    screen.cursorCol = min(next, cols - 1)
                }
            case 0x0A, 0x0B, 0x0C: // LF, VT, FF
                let style = currentStyle
                let lnm = modes.linefeedNewline
                withActiveScreen { screen in
                    screen.index(fillStyle: style)
                    if lnm { screen.cursorCol = 0 }
                }
            case 0x0D: // CR
                withActiveScreen { screen in
                    screen.pendingWrap = false
                    screen.cursorCol = 0
                }
            case 0x0E: // SO (shift out -> G1)
                activeCharsetG1 = true
            case 0x0F: // SI (shift in -> G0)
                activeCharsetG1 = false
            default:
                break
            }
            return
        }
        if v == 0x7F { return } // DEL

        let mapped: UnicodeScalar
        let useLineDrawing = activeCharsetG1 ? g1LineDrawing : g0LineDrawing
        if useLineDrawing, let decChar = Self.decSpecialGraphics[v] {
            mapped = decChar
        } else {
            mapped = scalar
        }

        lastGraphicScalar = mapped
        let style = currentStyle
        let hl = currentHyperlinkID
        let autoWrap = modes.autoWrap
        let insertMode = modes.insertMode
        withActiveScreen { screen in
            screen.putScalar(
                mapped,
                style: style,
                hyperlinkID: hl,
                autoWrap: autoWrap,
                insertMode: insertMode
            )
        }
    }

    // MARK: - ESC sequences

    private func processEscape(_ raw: Data) {
        guard raw.count >= 2 else { return }
        let bytes = Array(raw)
        if bytes.count == 2 {
            switch bytes[1] {
            case 0x37: // ESC 7 (DECSC)
                saveCursor()
            case 0x38: // ESC 8 (DECRC)
                restoreCursor()
            case 0x44: // ESC D (IND)
                let style = currentStyle
                withActiveScreen { $0.index(fillStyle: style) }
            case 0x45: // ESC E (NEL)
                let style = currentStyle
                withActiveScreen { screen in
                    screen.index(fillStyle: style)
                    screen.cursorCol = 0
                }
            case 0x48: // ESC H (HTS)
                tabStops.insert(activeScreen.cursorCol)
            case 0x4D: // ESC M (RI)
                let style = currentStyle
                withActiveScreen { $0.reverseIndex(fillStyle: style) }
            case 0x63: // ESC c (RIS)
                hardReset()
            case 0x3D: // ESC = (DECKPAM)
                modes.applicationKeypad = true
            case 0x3E: // ESC > (DECKPNM)
                modes.applicationKeypad = false
            default:
                break
            }
            return
        }

        if bytes.count == 3 {
            switch (bytes[1], bytes[2]) {
            case (0x28, 0x30): // ESC ( 0
                g0LineDrawing = true
            case (0x28, _):    // ESC ( B etc.
                g0LineDrawing = false
            case (0x29, 0x30): // ESC ) 0
                g1LineDrawing = true
            case (0x29, _):    // ESC ) B etc.
                g1LineDrawing = false
            case (0x23, 0x38): // ESC # 8 (DECALN)
                withActiveScreen { screen in
                    let eCell = VTCell(text: "E", width: 1, style: .default, hyperlinkID: 0)
                    for r in 0..<rows {
                        screen.lines[r] = VTLine(cells: Array(repeating: eCell, count: cols), wrapped: false)
                    }
                    screen.cursorRow = 0
                    screen.cursorCol = 0
                    screen.pendingWrap = false
                    screen.scrollTop = 0
                    screen.scrollBottom = rows - 1
                }
            default:
                break
            }
        }
    }

    // MARK: - CSI sequences

    private struct ParsedCSI {
        var prefix: UInt8?          // ?, >, <, =
        var intermediate: [UInt8]   // 0x20...0x2F
        var finalByte: UInt8        // 0x40...0x7E
        var rawParams: String       // parameter substring (digits, ;, :)
        var params: [Int?]          // semicolon-separated primary integers

        func param(_ index: Int, default defaultValue: Int) -> Int {
            guard index < params.count, let value = params[index] else { return defaultValue }
            return value
        }

        func positiveParam(_ index: Int, default defaultValue: Int = 1) -> Int {
            let v = param(index, default: defaultValue)
            return v == 0 ? defaultValue : v
        }
    }

    private static func parseCSI(_ raw: Data) -> ParsedCSI? {
        guard raw.count >= 3 else { return nil }
        let bytes = Array(raw)
        guard bytes[0] == 0x1B, bytes[1] == 0x5B else { return nil }
        let finalByte = bytes[bytes.count - 1]
        var idx = 2
        let end = bytes.count - 1

        var prefix: UInt8?
        if idx < end && bytes[idx] >= 0x3C && bytes[idx] <= 0x3F {
            prefix = bytes[idx]
            idx += 1
        }

        var paramBytes: [UInt8] = []
        while idx < end && bytes[idx] >= 0x30 && bytes[idx] <= 0x3F {
            paramBytes.append(bytes[idx])
            idx += 1
        }

        var intermediate: [UInt8] = []
        while idx < end && bytes[idx] >= 0x20 && bytes[idx] <= 0x2F {
            intermediate.append(bytes[idx])
            idx += 1
        }

        let rawParams = String(bytes: paramBytes, encoding: .ascii) ?? ""
        let params: [Int?]
        if rawParams.isEmpty {
            params = []
        } else {
            params = rawParams.split(separator: ";", omittingEmptySubsequences: false).map { part in
                let head = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
                return head.isEmpty ? nil : Int(head)
            }
        }
        return ParsedCSI(
            prefix: prefix,
            intermediate: intermediate,
            finalByte: finalByte,
            rawParams: rawParams,
            params: params
        )
    }

    private func processCSI(
        _ raw: Data,
        generateOfflineReplies: Bool,
        replies: inout [Data]
    ) {
        guard let csi = Self.parseCSI(raw) else { return }

        // Handle offline queries first.
        if handleCSIQuery(csi, generateOfflineReplies: generateOfflineReplies, replies: &replies) {
            return
        }

        // DECSCUSR (`CSI Ps SP q`)
        if csi.prefix == nil && csi.intermediate == [0x20] && csi.finalByte == 0x71 {
            let shapeVal = UInt8(min(max(csi.param(0, default: 0), 0), 6))
            modes.cursorShape = VTCursorShape(rawValue: shapeVal) ?? .default
            return
        }

        // DECSTR (`CSI ! p`)
        if csi.prefix == nil && csi.intermediate == [0x21] && csi.finalByte == 0x70 {
            softReset()
            return
        }

        // Kitty keyboard protocol (`CSI > flags u`, `CSI < count u`, `CSI = flags ; mode u`)
        if csi.intermediate.isEmpty && csi.finalByte == 0x75 {
            if csi.prefix == 0x3E { // > push
                let flags = UInt32(max(0, csi.param(0, default: 0)))
                var stack = modes.activeKittyKeyboardStack
                if stack.count >= 16 { stack.removeFirst() }
                stack.append(flags)
                modes.activeKittyKeyboardStack = stack
                return
            } else if csi.prefix == 0x3C { // < pop
                let count = max(1, csi.positiveParam(0, default: 1))
                var stack = modes.activeKittyKeyboardStack
                let removeCount = min(count, stack.count)
                stack.removeLast(removeCount)
                modes.activeKittyKeyboardStack = stack
                return
            } else if csi.prefix == 0x3D { // = set
                let flags = UInt32(max(0, csi.param(0, default: 0)))
                let mode = csi.param(1, default: 1)
                var stack = modes.activeKittyKeyboardStack
                let current = stack.last ?? 0
                let updated: UInt32
                switch mode {
                case 2: updated = current | flags
                case 3: updated = current & ~flags
                default: updated = flags
                }
                if stack.isEmpty {
                    stack.append(updated)
                } else {
                    stack[stack.count - 1] = updated
                }
                modes.activeKittyKeyboardStack = stack
                return
            }
        }

        // DEC Private Mode Set/Reset (`CSI ? Pm h` / `CSI ? Pm l`)
        if csi.prefix == 0x3F && csi.intermediate.isEmpty && (csi.finalByte == 0x68 || csi.finalByte == 0x6C) {
            let enable = csi.finalByte == 0x68
            for p in csi.params {
                if let mode = p {
                    setDECPrivateMode(mode, enabled: enable)
                }
            }
            return
        }

        // Only standard CSI (no prefix, no intermediate) below.
        guard csi.prefix == nil && csi.intermediate.isEmpty else { return }

        switch csi.finalByte {
        case 0x40: // @ ICH
            let n = csi.positiveParam(0)
            let style = currentStyle
            withActiveScreen { $0.insertChars(n, fillStyle: style) }
        case 0x41: // A CUU
            let n = csi.positiveParam(0)
            withActiveScreen { screen in
                screen.pendingWrap = false
                let topLimit = screen.cursorRow >= screen.scrollTop ? screen.scrollTop : 0
                screen.cursorRow = max(topLimit, screen.cursorRow - n)
            }
        case 0x42, 0x65: // B CUD, e VPR
            let n = csi.positiveParam(0)
            withActiveScreen { screen in
                screen.pendingWrap = false
                let bottomLimit = screen.cursorRow <= screen.scrollBottom ? screen.scrollBottom : (rows - 1)
                screen.cursorRow = min(bottomLimit, screen.cursorRow + n)
            }
        case 0x43, 0x61: // C CUF, a HPR
            let n = csi.positiveParam(0)
            withActiveScreen { screen in
                screen.pendingWrap = false
                screen.cursorCol = min(cols - 1, screen.cursorCol + n)
            }
        case 0x44: // D CUB
            let n = csi.positiveParam(0)
            withActiveScreen { screen in
                screen.pendingWrap = false
                screen.cursorCol = max(0, screen.cursorCol - n)
            }
        case 0x45: // E CNL
            let n = csi.positiveParam(0)
            withActiveScreen { screen in
                screen.pendingWrap = false
                let bottomLimit = screen.cursorRow <= screen.scrollBottom ? screen.scrollBottom : (rows - 1)
                screen.cursorRow = min(bottomLimit, screen.cursorRow + n)
                screen.cursorCol = 0
            }
        case 0x46: // F CPL
            let n = csi.positiveParam(0)
            withActiveScreen { screen in
                screen.pendingWrap = false
                let topLimit = screen.cursorRow >= screen.scrollTop ? screen.scrollTop : 0
                screen.cursorRow = max(topLimit, screen.cursorRow - n)
                screen.cursorCol = 0
            }
        case 0x47, 0x60: // G CHA, ` HPA
            let col = csi.positiveParam(0) - 1
            withActiveScreen { screen in
                screen.pendingWrap = false
                screen.cursorCol = min(max(0, col), cols - 1)
            }
        case 0x48, 0x66: // H CUP, f HVP
            let targetRow = csi.positiveParam(0) - 1
            let targetCol = csi.positiveParam(1) - 1
            moveCursorAbsolute(row: targetRow, col: targetCol)
        case 0x49: // I CHT (Cursor Forward Tabulation)
            let n = csi.positiveParam(0)
            withActiveScreen { screen in
                screen.pendingWrap = false
                var col = screen.cursorCol
                for _ in 0..<n {
                    col = nextTabStop(after: col)
                }
                screen.cursorCol = min(col, cols - 1)
            }
        case 0x4A: // J ED
            let mode = csi.param(0, default: 0)
            let style = currentStyle
            withActiveScreen { $0.eraseDisplay(mode: mode, fillStyle: style) }
        case 0x4B: // K EL
            let mode = csi.param(0, default: 0)
            let style = currentStyle
            withActiveScreen { $0.eraseLine(mode: mode, fillStyle: style) }
        case 0x4C: // L IL
            let n = csi.positiveParam(0)
            let style = currentStyle
            withActiveScreen { $0.insertLines(n, fillStyle: style) }
        case 0x4D: // M DL
            let n = csi.positiveParam(0)
            let style = currentStyle
            withActiveScreen { $0.deleteLines(n, fillStyle: style) }
        case 0x50: // P DCH
            let n = csi.positiveParam(0)
            let style = currentStyle
            withActiveScreen { $0.deleteChars(n, fillStyle: style) }
        case 0x53: // S SU (Scroll Up)
            let n = csi.positiveParam(0)
            let style = currentStyle
            withActiveScreen { $0.scrollUp(count: n, fillStyle: style) }
        case 0x54: // T SD (Scroll Down)
            let n = csi.positiveParam(0)
            let style = currentStyle
            withActiveScreen { $0.scrollDown(count: n, fillStyle: style) }
        case 0x58: // X ECH
            let n = csi.positiveParam(0)
            let style = currentStyle
            withActiveScreen { $0.eraseChars(n, fillStyle: style) }
        case 0x5A: // Z CBT (Cursor Backward Tabulation)
            let n = csi.positiveParam(0)
            withActiveScreen { screen in
                screen.pendingWrap = false
                var col = screen.cursorCol
                for _ in 0..<n {
                    col = previousTabStop(before: col)
                }
                screen.cursorCol = max(0, col)
            }
        case 0x62: // b REP (Repeat preceding graphic character)
            if let scalar = lastGraphicScalar {
                let n = min(csi.positiveParam(0), rows * cols)
                let style = currentStyle
                let hl = currentHyperlinkID
                let autoWrap = modes.autoWrap
                let insertMode = modes.insertMode
                withActiveScreen { screen in
                    for _ in 0..<n {
                        screen.putScalar(scalar, style: style, hyperlinkID: hl, autoWrap: autoWrap, insertMode: insertMode)
                    }
                }
            }
        case 0x64: // d VPA
            let targetRow = csi.positiveParam(0) - 1
            let currentCol = activeScreen.cursorCol
            moveCursorAbsolute(row: targetRow, col: currentCol)
        case 0x67: // g TBC (Tab Clear)
            let mode = csi.param(0, default: 0)
            if mode == 0 {
                tabStops.remove(activeScreen.cursorCol)
            } else if mode == 3 {
                tabStops.removeAll()
            }
        case 0x68, 0x6C: // h SM, l RM
            let enable = csi.finalByte == 0x68
            for p in csi.params {
                switch p {
                case 4: modes.insertMode = enable
                case 20: modes.linefeedNewline = enable
                default: break
                }
            }
        case 0x6D: // m SGR
            applySGR(rawParams: csi.rawParams)
        case 0x72: // r DECSTBM (Set Scrolling Region)
            let top = max(1, csi.param(0, default: 1)) - 1
            let bottom = min(rows, csi.param(1, default: rows) == 0 ? rows : csi.param(1, default: rows)) - 1
            if top < bottom {
                withActiveScreen { screen in
                    screen.scrollTop = top
                    screen.scrollBottom = bottom
                }
                moveCursorAbsolute(row: 0, col: 0)
            }
        case 0x73: // s SCOSC
            saveCursor()
        case 0x75: // u SCORC
            restoreCursor()
        default:
            break
        }
    }

    private func handleCSIQuery(
        _ csi: ParsedCSI,
        generateOfflineReplies: Bool,
        replies: inout [Data]
    ) -> Bool {
        // DA1: CSI c / CSI 0 c
        if csi.prefix == nil && csi.intermediate.isEmpty && csi.finalByte == 0x63 {
            if csi.param(0, default: 0) == 0 {
                if generateOfflineReplies {
                    replies.append(Data("\u{1B}[?62;22;52c".utf8))
                }
                return true
            }
        }
        // DA2: CSI > c / CSI > 0 c
        if csi.prefix == 0x3E && csi.intermediate.isEmpty && csi.finalByte == 0x63 {
            if generateOfflineReplies {
                replies.append(Data("\u{1B}[>1;10;0c".utf8))
            }
            return true
        }
        // DA3: CSI = c
        if csi.prefix == 0x3D && csi.intermediate.isEmpty && csi.finalByte == 0x63 {
            if generateOfflineReplies {
                replies.append(Data("\u{1B}P!|00000000\u{1B}\\".utf8))
            }
            return true
        }
        // DSR / CPR: CSI 5 n, CSI 6 n, CSI ? 6 n
        if csi.intermediate.isEmpty && csi.finalByte == 0x6E {
            let code = csi.param(0, default: 0)
            if csi.prefix == nil && code == 5 {
                if generateOfflineReplies {
                    replies.append(Data("\u{1B}[0n".utf8))
                }
                return true
            }
            if code == 6 && (csi.prefix == nil || csi.prefix == 0x3F) {
                if generateOfflineReplies {
                    let rowBase = modes.originMode ? activeScreen.scrollTop : 0
                    let r = max(1, (activeScreen.cursorRow - rowBase) + 1)
                    let c = activeScreen.cursorCol + 1
                    let prefix = csi.prefix == 0x3F ? "?" : ""
                    replies.append(Data("\u{1B}[\(prefix)\(r);\(c)R".utf8))
                }
                return true
            }
        }
        // XTVERSION: CSI > q / CSI > 0 q
        if csi.prefix == 0x3E && csi.intermediate.isEmpty && csi.finalByte == 0x71 {
            if generateOfflineReplies {
                replies.append(Data("\u{1B}P>|treemux(server)\u{1B}\\".utf8))
            }
            return true
        }
        // DECRQM: CSI ? Pm $ p / CSI Pm $ p
        if csi.intermediate == [0x24] && csi.finalByte == 0x70 {
            let mode = csi.param(0, default: 0)
            if generateOfflineReplies {
                if csi.prefix == 0x3F {
                    let status = modes.decPrivateModeStatus(mode)
                    replies.append(Data("\u{1B}[?\(mode);\(status)$y".utf8))
                } else if csi.prefix == nil {
                    let status = modes.ansiModeStatus(mode)
                    replies.append(Data("\u{1B}[\(mode);\(status)$y".utf8))
                }
            }
            return true
        }
        // Kitty keyboard query: CSI ? u
        if csi.prefix == 0x3F && csi.intermediate.isEmpty && csi.finalByte == 0x75 {
            if generateOfflineReplies {
                replies.append(Data("\u{1B}[?\(modes.currentKittyKeyboardFlags)u".utf8))
            }
            return true
        }
        // XTWINOPS size queries: CSI 14 t / 16 t / 18 t
        if csi.prefix == nil && csi.intermediate.isEmpty && csi.finalByte == 0x74 {
            let op = csi.param(0, default: 0)
            if op == 14 || op == 16 || op == 18 {
                if generateOfflineReplies {
                    switch op {
                    case 14:
                        replies.append(Data("\u{1B}[4;\(rows * 18);\(cols * 9)t".utf8))
                    case 16:
                        replies.append(Data("\u{1B}[6;18;9t".utf8))
                    case 18:
                        replies.append(Data("\u{1B}[8;\(rows);\(cols)t".utf8))
                    default:
                        break
                    }
                }
                return true
            }
        }
        return false
    }

    private func setDECPrivateMode(_ mode: Int, enabled: Bool) {
        switch mode {
        case 1:
            modes.applicationCursorKeys = enabled
        case 5:
            modes.reverseVideo = enabled
        case 6:
            modes.originMode = enabled
            moveCursorAbsolute(row: 0, col: 0)
        case 7:
            modes.autoWrap = enabled
        case 9:
            modes.mouseTracking = enabled ? .x10 : (modes.mouseTracking == .x10 ? .none : modes.mouseTracking)
        case 25:
            modes.cursorVisible = enabled
        case 47, 1047:
            if enabled {
                enterAlternateScreen(saveCursor: false, clearAlt: mode == 1047)
            } else {
                leaveAlternateScreen(restoreCursor: false)
            }
        case 1048:
            if enabled { saveCursor() } else { restoreCursor() }
        case 1049:
            if enabled {
                enterAlternateScreen(saveCursor: true, clearAlt: true)
            } else {
                leaveAlternateScreen(restoreCursor: true)
            }
        case 1000:
            modes.mouseTracking = enabled ? .normal : (modes.mouseTracking == .normal ? .none : modes.mouseTracking)
        case 1002:
            modes.mouseTracking = enabled ? .buttonEvent : (modes.mouseTracking == .buttonEvent ? .none : modes.mouseTracking)
        case 1003:
            modes.mouseTracking = enabled ? .anyEvent : (modes.mouseTracking == .anyEvent ? .none : modes.mouseTracking)
        case 1004:
            modes.focusReporting = enabled
        case 1005:
            modes.mouseEncoding = enabled ? .utf8 : (modes.mouseEncoding == .utf8 ? .x10 : modes.mouseEncoding)
        case 1006:
            modes.mouseEncoding = enabled ? .sgr : (modes.mouseEncoding == .sgr ? .x10 : modes.mouseEncoding)
        case 1007:
            modes.altScroll = enabled
        case 1015:
            modes.mouseEncoding = enabled ? .urxvt : (modes.mouseEncoding == .urxvt ? .x10 : modes.mouseEncoding)
        case 1016:
            modes.mouseEncoding = enabled ? .sgrPixels : (modes.mouseEncoding == .sgrPixels ? .x10 : modes.mouseEncoding)
        case 2004:
            modes.bracketedPaste = enabled
        case 2026:
            modes.synchronizedOutput = enabled
        case 2027:
            modes.graphemeClustering = enabled
        case 2031:
            modes.colorSchemeReporting = enabled
        case 2048:
            modes.inBandResize = enabled
        default:
            break
        }
    }

    private func enterAlternateScreen(saveCursor shouldSave: Bool, clearAlt: Bool) {
        if shouldSave {
            saveCursor()
        }
        if !modes.inAlternateScreen {
            modes.inAlternateScreen = true
            if clearAlt {
                alternate.clearVisible(style: currentStyle)
            }
        }
    }

    private func leaveAlternateScreen(restoreCursor shouldRestore: Bool) {
        if modes.inAlternateScreen {
            modes.inAlternateScreen = false
            modes.alternateKittyKeyboardStack.removeAll()
        }
        if shouldRestore {
            restoreCursor()
        }
    }

    private func moveCursorAbsolute(row: Int, col: Int) {
        let origin = modes.originMode
        withActiveScreen { screen in
            screen.pendingWrap = false
            if origin {
                screen.cursorRow = min(max(screen.scrollTop, screen.scrollTop + row), screen.scrollBottom)
            } else {
                screen.cursorRow = min(max(0, row), rows - 1)
            }
            screen.cursorCol = min(max(0, col), cols - 1)
        }
    }

    private func saveCursor() {
        let s = activeScreen
        let snap = VTSavedCursor(
            row: s.cursorRow,
            col: s.cursorCol,
            style: currentStyle,
            originMode: modes.originMode,
            autoWrap: modes.autoWrap,
            pendingWrap: s.pendingWrap
        )
        if modes.inAlternateScreen {
            savedAlternateCursor = snap
        } else {
            savedPrimaryCursor = snap
        }
    }

    private func restoreCursor() {
        let snap = modes.inAlternateScreen ? savedAlternateCursor : savedPrimaryCursor
        currentStyle = snap.style
        modes.originMode = snap.originMode
        modes.autoWrap = snap.autoWrap
        withActiveScreen { screen in
            screen.cursorRow = min(max(0, snap.row), rows - 1)
            screen.cursorCol = min(max(0, snap.col), cols - 1)
            screen.pendingWrap = snap.pendingWrap
        }
    }

    // MARK: - SGR (`CSI ... m`)

    private func applySGR(rawParams: String) {
        if rawParams.isEmpty {
            currentStyle = .default
            return
        }
        let tokens = rawParams.split(separator: ";", omittingEmptySubsequences: false)
        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            if token.contains(":") {
                applyColonSGR(token)
                i += 1
                continue
            }
            let code = Int(token) ?? 0
            switch code {
            case 0:
                currentStyle = .default
            case 1:
                currentStyle.flags.insert(.sgrBold)
            case 2:
                currentStyle.flags.insert(.dim)
            case 3:
                currentStyle.flags.insert(.italic)
            case 4:
                currentStyle.underlineStyle = .single
            case 5, 6:
                currentStyle.flags.insert(.blink)
            case 7:
                currentStyle.flags.insert(.inverse)
            case 8:
                currentStyle.flags.insert(.hidden)
            case 9:
                currentStyle.flags.insert(.strikethrough)
            case 21:
                currentStyle.underlineStyle = .double
            case 22:
                currentStyle.flags.remove([.sgrBold, .dim])
            case 23:
                currentStyle.flags.remove(.italic)
            case 24:
                currentStyle.underlineStyle = .none
            case 25:
                currentStyle.flags.remove(.blink)
            case 27:
                currentStyle.flags.remove(.inverse)
            case 28:
                currentStyle.flags.remove(.hidden)
            case 29:
                currentStyle.flags.remove(.strikethrough)
            case 30...37:
                currentStyle.foreground = .indexed(UInt8(code - 30))
            case 38:
                if let (color, consumed) = parseExtendedColor(tokens, start: i + 1) {
                    currentStyle.foreground = color
                    i += consumed
                }
            case 39:
                currentStyle.foreground = .default
            case 40...47:
                currentStyle.background = .indexed(UInt8(code - 40))
            case 48:
                if let (color, consumed) = parseExtendedColor(tokens, start: i + 1) {
                    currentStyle.background = color
                    i += consumed
                }
            case 49:
                currentStyle.background = .default
            case 53:
                currentStyle.flags.insert(.overline)
            case 55:
                currentStyle.flags.remove(.overline)
            case 58:
                if let (color, consumed) = parseExtendedColor(tokens, start: i + 1) {
                    currentStyle.underlineColor = color
                    i += consumed
                }
            case 59:
                currentStyle.underlineColor = .default
            case 90...97:
                currentStyle.foreground = .indexed(UInt8(code - 90 + 8))
            case 100...107:
                currentStyle.background = .indexed(UInt8(code - 100 + 8))
            default:
                break
            }
            i += 1
        }
    }

    private func applyColonSGR(_ token: Substring) {
        let parts = token.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard let head = parts.first, let code = head else { return }
        if code == 4 {
            let sub = parts.count > 1 ? (parts[1] ?? 1) : 1
            currentStyle.underlineStyle = VTUnderlineStyle(rawValue: UInt8(min(max(sub, 0), 5))) ?? .single
            return
        }
        if code == 38 || code == 48 || code == 58 {
            guard parts.count >= 3, let kind = parts[1] else { return }
            var color: VTColor?
            if kind == 5, let idx = parts[2] {
                color = .indexed(UInt8(clamping: idx))
            } else if kind == 2 {
                // ITU T.416 allows `38:2:colorspace:r:g:b` or `38:2:r:g:b`.
                if parts.count >= 6, let r = parts[3], let g = parts[4], let b = parts[5] {
                    color = .rgb(UInt8(clamping: r), UInt8(clamping: g), UInt8(clamping: b))
                } else if parts.count >= 5, let r = parts[2], let g = parts[3], let b = parts[4] {
                    color = .rgb(UInt8(clamping: r), UInt8(clamping: g), UInt8(clamping: b))
                }
            }
            if let color {
                if code == 38 { currentStyle.foreground = color }
                else if code == 48 { currentStyle.background = color }
                else { currentStyle.underlineColor = color }
            }
        }
    }

    private func parseExtendedColor(_ tokens: [Substring], start: Int) -> (VTColor, Int)? {
        guard start < tokens.count, let kind = Int(tokens[start]) else { return nil }
        if kind == 5, start + 1 < tokens.count, let idx = Int(tokens[start + 1]) {
            return (.indexed(UInt8(clamping: idx)), 2)
        }
        if kind == 2, start + 3 < tokens.count {
            let r = Int(tokens[start + 1]) ?? 0
            let g = Int(tokens[start + 2]) ?? 0
            let b = Int(tokens[start + 3]) ?? 0
            return (.rgb(UInt8(clamping: r), UInt8(clamping: g), UInt8(clamping: b)), 4)
        }
        return nil
    }

    // MARK: - OSC & DCS sequences

    private func processOSC(
        _ raw: Data,
        terminator: UInt8?,
        generateOfflineReplies: Bool,
        replies: inout [Data]
    ) {
        // Strip leading `ESC ]` and trailing BEL or `ESC \`.
        guard raw.count >= 3 else { return }
        var end = raw.count
        if raw[end - 1] == 0x07 {
            end -= 1
        } else if end >= 4 && raw[end - 2] == 0x1B && raw[end - 1] == 0x5C {
            end -= 2
        }
        guard end > 2, let body = String(data: raw.subdata(in: 2..<end), encoding: .utf8) else { return }
        guard let semi = body.firstIndex(of: ";") else {
            // Reset OSCs without payload: OSC 104 / 110 / 111 / 112
            if let code = Int(body) {
                switch code {
                case 104: palette.indexed.removeAll()
                case 110: palette.foreground = nil
                case 111: palette.background = nil
                case 112: palette.cursor = nil
                default: break
                }
            }
            return
        }

        let codeStr = body[..<semi]
        let payload = String(body[body.index(after: semi)...])
        guard let code = Int(codeStr) else { return }
        let replyTerm = (terminator == 0x07) ? "\u{07}" : "\u{1B}\\"

        switch code {
        case 0, 2:
            let trimmed = String(payload.prefix(1024))
            title = trimmed.isEmpty ? nil : trimmed
        case 4:
            // OSC 4 ; index ; color-or-? (pairs)
            let parts = payload.split(separator: ";", omittingEmptySubsequences: false)
            var idx = 0
            while idx + 1 < parts.count {
                if let colorIdx = UInt8(parts[idx]) {
                    let spec = String(parts[idx + 1])
                    if spec == "?" {
                        if generateOfflineReplies {
                            let rgb = palette.indexed[colorIdx] ?? VTColor.standardRGB(for: colorIdx)
                            let text = "\u{1B}]4;\(colorIdx);\(VTPaletteOverrides.formatXtermRGB(rgb))\(replyTerm)"
                            replies.append(Data(text.utf8))
                        }
                    } else if let rgb = VTPaletteOverrides.parseXtermColor(spec) {
                        palette.indexed[colorIdx] = rgb
                    }
                }
                idx += 2
            }
        case 7:
            if let url = URL(string: payload), url.scheme == "file" {
                let path = url.path
                if !path.isEmpty { workingDirectory = path }
            }
        case 8:
            // OSC 8 ; params ; uri
            if let uriSep = payload.firstIndex(of: ";") {
                let uri = String(payload[payload.index(after: uriSep)...])
                if uri.isEmpty {
                    currentHyperlinkID = 0
                } else if let existing = hyperlinkByURL[uri] {
                    currentHyperlinkID = existing
                } else if hyperlinks.count < 4096 {
                    let id = nextHyperlinkID
                    nextHyperlinkID &+= 1
                    hyperlinks[id] = uri
                    hyperlinkByURL[uri] = id
                    currentHyperlinkID = id
                }
            }
        case 10, 11, 12:
            if payload == "?" {
                if generateOfflineReplies {
                    let rgb: (UInt8, UInt8, UInt8)
                    switch code {
                    case 10: rgb = palette.foreground ?? VTPaletteOverrides.defaultForeground
                    case 11: rgb = palette.background ?? VTPaletteOverrides.defaultBackground
                    default: rgb = palette.cursor ?? VTPaletteOverrides.defaultCursor
                    }
                    let text = "\u{1B}]\(code);\(VTPaletteOverrides.formatXtermRGB(rgb))\(replyTerm)"
                    replies.append(Data(text.utf8))
                }
            } else if let rgb = VTPaletteOverrides.parseXtermColor(payload) {
                switch code {
                case 10: palette.foreground = rgb
                case 11: palette.background = rgb
                default: palette.cursor = rgb
                }
            }
        case 104:
            if payload.isEmpty {
                palette.indexed.removeAll()
            } else {
                for part in payload.split(separator: ";") {
                    if let colorIdx = UInt8(part) { palette.indexed.removeValue(forKey: colorIdx) }
                }
            }
        case 110: palette.foreground = nil
        case 111: palette.background = nil
        case 112: palette.cursor = nil
        default:
            break
        }
    }

    private func processDCS(
        _ raw: Data,
        generateOfflineReplies: Bool,
        replies: inout [Data]
    ) {
        guard generateOfflineReplies, raw.count >= 5 else { return }
        var end = raw.count
        if end >= 4 && raw[end - 2] == 0x1B && raw[end - 1] == 0x5C {
            end -= 2
        }
        guard end > 2, let body = String(data: raw.subdata(in: 2..<end), encoding: .utf8) else { return }
        // DECRQSS (`DCS $ q Pt ST`)
        if body.hasPrefix("$q") {
            let query = String(body.dropFirst(2))
            switch query {
            case "m":
                // Current SGR state
                let sgr = currentStyle.isDefault ? "0m" : String(currentStyle.sgrTransition(from: .default).dropFirst(2))
                replies.append(Data("\u{1B}P1$r\(sgr)\u{1B}\\".utf8))
            case "r":
                // Current scroll region
                let s = activeScreen
                replies.append(Data("\u{1B}P1$r\(s.scrollTop + 1);\(s.scrollBottom + 1)r\u{1B}\\".utf8))
            case " q":
                replies.append(Data("\u{1B}P1$r\(modes.cursorShape.rawValue) q\u{1B}\\".utf8))
            default:
                replies.append(Data("\u{1B}P0$r\u{1B}\\".utf8))
            }
        }
    }

    // MARK: - Tab stops

    private static func defaultTabStops(cols: Int) -> Set<Int> {
        var stops: Set<Int> = []
        var c = 8
        while c < cols {
            stops.insert(c)
            c += 8
        }
        return stops
    }

    private func nextTabStop(after col: Int) -> Int {
        var c = col + 1
        while c < cols {
            if tabStops.contains(c) { return c }
            c += 1
        }
        return cols - 1
    }

    private func previousTabStop(before col: Int) -> Int {
        var c = col - 1
        while c > 0 {
            if tabStops.contains(c) { return c }
            c -= 1
        }
        return 0
    }

    // MARK: - Lossless Replay Serialization

    /// Serializes the exact terminal state (scrollback + primary screen +
    /// optional alternate screen + palette + title/cwd + scroll margins + all
    /// DEC/mouse/Kitty keyboard modes + cursor) into a clean ANSI stream.
    func serializeReplay(maxScrollbackLines: Int = VTScreenBuffer.defaultMaxScrollback) -> Data {
        var out = ""
        out.reserveCapacity(64 * 1024)

        // 1. Clean baseline: leave alt screen, reset modes/styles, hide cursor during paint.
        out += "\u{1B}[?1049l\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1004l\u{1B}[?1006l\u{1B}[?2004l"
        out += "\u{1B}[=0u\u{1B}[0m\u{1B}[r\u{1B}[?25l\u{1B}[H\u{1B}[2J\u{1B}[3J"

        // 2. Primary scrollback + primary visible screen.
        let sbAll = primary.scrollbackLines
        let sbSlice = sbAll.count > maxScrollbackLines ? Array(sbAll.suffix(maxScrollbackLines)) : sbAll

        var emittedStyle = VTCellStyle.default
        var emittedHyperlink: UInt32 = 0

        let lastPrimaryNonEmpty: Int = {
            var idx = primary.lines.count - 1
            let floorRow = modes.inAlternateScreen ? 0 : primary.cursorRow
            while idx > floorRow && primary.lines[idx].trimmedLength() == 0 {
                idx -= 1
            }
            return idx
        }()

        let primaryStream: [VTLine] = sbSlice + Array(primary.lines[0...lastPrimaryNonEmpty])
        for (idx, line) in primaryStream.enumerated() {
            appendSerializedLine(
                line,
                into: &out,
                currentStyle: &emittedStyle,
                currentHyperlink: &emittedHyperlink
            )
            if idx + 1 < primaryStream.count {
                // Always end with CRLF unless soft-wrapped at exact right edge.
                if emittedStyle != .default {
                    out += "\u{1B}[0m"
                    emittedStyle = .default
                }
                if emittedHyperlink != 0 {
                    out += "\u{1B}]8;;\u{1B}\\"
                    emittedHyperlink = 0
                }
                out += "\r\n"
            }
        }
        if emittedHyperlink != 0 {
            out += "\u{1B}]8;;\u{1B}\\"
            emittedHyperlink = 0
        }
        if emittedStyle != .default {
            out += "\u{1B}[0m"
            emittedStyle = .default
        }

        // Position primary cursor accurately before potentially entering alt screen.
        if !modes.inAlternateScreen {
            // If we printed fewer lines than `rows`, CUP positions directly; if
            // scrollback pushed lines up, the last `rows` lines are the viewport.
            if sbSlice.isEmpty {
                out += "\u{1B}[\(primary.cursorRow + 1);\(primary.cursorCol + 1)H"
            } else {
                // Move relative to the bottom of the painted primary viewport.
                let rowsUp = lastPrimaryNonEmpty - primary.cursorRow
                if rowsUp > 0 { out += "\u{1B}[\(rowsUp)A" }
                out += "\u{1B}[\(primary.cursorCol + 1)G"
            }
        } else {
            // 3. Alternate screen: enter ?1049h and paint exact grid coordinates.
            out += "\u{1B}[?1049h\u{1B}[H\u{1B}[2J"
            for r in 0..<alternate.rows {
                let line = alternate.lines[r]
                let len = line.trimmedLength()
                if len == 0 { continue }
                out += "\u{1B}[\(r + 1);1H"
                appendSerializedLine(
                    line,
                    into: &out,
                    currentStyle: &emittedStyle,
                    currentHyperlink: &emittedHyperlink
                )
            }
            if emittedHyperlink != 0 {
                out += "\u{1B}]8;;\u{1B}\\"
                emittedHyperlink = 0
            }
            if emittedStyle != .default {
                out += "\u{1B}[0m"
                emittedStyle = .default
            }
        }

        // 4. Metadata: title, cwd, dynamic palette.
        if let title {
            out += "\u{1B}]0;\(title)\u{1B}\\"
        }
        if let cwd = workingDirectory {
            let encoded = cwd.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cwd
            out += "\u{1B}]7;file://\(encoded)\u{1B}\\"
        }
        out += palette.serializeRestoreSequences()

        // 5. Scroll margins (DECSTBM resets cursor to 1;1, so emit before final CUP).
        let active = activeScreen
        if active.scrollTop != 0 || active.scrollBottom != rows - 1 {
            out += "\u{1B}[\(active.scrollTop + 1);\(active.scrollBottom + 1)r"
        }

        // 6. Terminal modes (mouse, bracketed paste, focus, DECCKM, Kitty keyboard, cursor shape).
        out += modes.serializeRestoreSequences()

        // 7. Final cursor position & active SGR pen.
        if modes.inAlternateScreen || sbSlice.isEmpty || active.scrollTop != 0 || active.scrollBottom != rows - 1 {
            let row = modes.originMode ? max(0, active.cursorRow - active.scrollTop) : active.cursorRow
            out += "\u{1B}[\(row + 1);\(active.cursorCol + 1)H"
        }
        if !currentStyle.isDefault {
            out += currentStyle.sgrTransition(from: .default)
        }
        if currentHyperlinkID != 0, let uri = hyperlinks[currentHyperlinkID] {
            out += "\u{1B}]8;;\(uri)\u{1B}\\"
        }
        if modes.cursorVisible {
            out += "\u{1B}[?25h"
        }
        return Data(out.utf8)
    }

    private func appendSerializedLine(
        _ line: VTLine,
        into out: inout String,
        currentStyle: inout VTCellStyle,
        currentHyperlink: inout UInt32
    ) {
        let len = line.trimmedLength()
        guard len > 0 else { return }
        for i in 0..<len {
            let cell = line.cells[i]
            if cell.width == 0 { continue }
            if cell.hyperlinkID != currentHyperlink {
                if let uri = hyperlinks[cell.hyperlinkID], cell.hyperlinkID != 0 {
                    out += "\u{1B}]8;;\(uri)\u{1B}\\"
                } else {
                    out += "\u{1B}]8;;\u{1B}\\"
                }
                currentHyperlink = cell.hyperlinkID
            }
            if cell.style != currentStyle {
                out += cell.style.sgrTransition(from: currentStyle)
                currentStyle = cell.style
            }
            out += cell.text
        }
    }

    // MARK: - Plain Text Capture

    /// Extracts plain UTF-8 text from the active screen (and optionally scrollback).
    func captureText(includeScrollback: Bool = false, maxLines: Int? = nil) -> String {
        var rowsText: [String] = []
        if includeScrollback && !modes.inAlternateScreen {
            rowsText.append(contentsOf: primary.scrollbackLines.map { $0.plainText() })
        }
        rowsText.append(contentsOf: activeScreen.lines.map { $0.plainText() })
        // Drop trailing blank lines below the cursor on primary screen.
        while rowsText.count > 1 && rowsText.last?.isEmpty == true {
            rowsText.removeLast()
        }
        if let maxLines, maxLines > 0, rowsText.count > maxLines {
            rowsText = Array(rowsText.suffix(maxLines))
        }
        return rowsText.joined(separator: "\n")
    }

    // MARK: - Compact Binary Snapshot Encoding / Decoding (`.snap`)

    enum SnapshotError: Error {
        case invalidHeader
        case unsupportedVersion(UInt16)
        case truncated
    }

    /// Encodes the full VT state into a compact, self-contained binary `.snap` payload.
    func encodeSnapshot() -> Data {
        var w = BinaryWriter()
        w.writeBytes(Self.snapshotMagic)
        w.writeUInt16(Self.snapshotVersion)
        w.writeUInt16(UInt16(clamping: rows))
        w.writeUInt16(UInt16(clamping: cols))
        w.writeUInt32(UInt32(clamping: maxScrollback))

        // Metadata
        w.writeOptionalString(title)
        w.writeOptionalString(workingDirectory)

        // Modes
        writeModes(modes, to: &w)
        writeStyle(currentStyle, to: &w)
        w.writeUInt32(currentHyperlinkID)
        writePalette(palette, to: &w)

        // Hyperlink table
        w.writeUInt32(UInt32(hyperlinks.count))
        for key in hyperlinks.keys.sorted() {
            w.writeUInt32(key)
            w.writeString(hyperlinks[key] ?? "")
        }

        // Saved cursors
        writeSavedCursor(savedPrimaryCursor, to: &w)
        writeSavedCursor(savedAlternateCursor, to: &w)

        // Primary + Alternate screens
        writeScreen(primary, to: &w)
        writeScreen(alternate, to: &w)

        return w.data
    }

    /// Restores a `VTEmulator` from binary `.snap` data.
    convenience init(snapshotData: Data) throws {
        var r = BinaryReader(snapshotData)
        let magic = try r.readBytes(count: 4)
        guard magic == Self.snapshotMagic else { throw SnapshotError.invalidHeader }
        let version = try r.readUInt16()
        guard version == Self.snapshotVersion else { throw SnapshotError.unsupportedVersion(version) }

        let rows = Int(try r.readUInt16())
        let cols = Int(try r.readUInt16())
        let maxSB = Int(try r.readUInt32())
        self.init(rows: max(1, rows), cols: max(1, cols), maxScrollback: maxSB)

        self.title = try r.readOptionalString()
        self.workingDirectory = try r.readOptionalString()

        self.modes = try Self.readModes(from: &r)
        self.currentStyle = try Self.readStyle(from: &r)
        self.currentHyperlinkID = try r.readUInt32()
        self.palette = try Self.readPalette(from: &r)

        let hlCount = Int(try r.readUInt32())
        var maxHL: UInt32 = 0
        for _ in 0..<hlCount {
            let id = try r.readUInt32()
            let url = try r.readString()
            hyperlinks[id] = url
            hyperlinkByURL[url] = id
            if id > maxHL { maxHL = id }
        }
        nextHyperlinkID = maxHL &+ 1

        self.savedPrimaryCursor = try Self.readSavedCursor(from: &r)
        self.savedAlternateCursor = try Self.readSavedCursor(from: &r)

        self.primary = try Self.readScreen(from: &r, maxScrollback: maxSB)
        self.alternate = try Self.readScreen(from: &r, maxScrollback: 0)
    }

    // MARK: - Binary helpers

    private struct BinaryWriter {
        var data = Data()
        mutating func writeUInt8(_ v: UInt8) { data.append(v) }
        mutating func writeBool(_ v: Bool) { data.append(v ? 1 : 0) }
        mutating func writeUInt16(_ v: UInt16) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
        mutating func writeUInt32(_ v: UInt32) {
            var be = v.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
        mutating func writeBytes(_ bytes: [UInt8]) { data.append(contentsOf: bytes) }
        mutating func writeString(_ s: String) {
            let utf8 = Array(s.utf8)
            writeUInt32(UInt32(utf8.count))
            data.append(contentsOf: utf8)
        }
        mutating func writeOptionalString(_ s: String?) {
            if let s {
                writeBool(true)
                writeString(s)
            } else {
                writeBool(false)
            }
        }
    }

    private struct BinaryReader {
        let data: Data
        var offset: Int = 0
        init(_ data: Data) { self.data = data }

        mutating func readUInt8() throws -> UInt8 {
            guard offset < data.count else { throw SnapshotError.truncated }
            let v = data[offset]
            offset += 1
            return v
        }
        mutating func readBool() throws -> Bool { try readUInt8() != 0 }
        mutating func readUInt16() throws -> UInt16 {
            guard offset + 2 <= data.count else { throw SnapshotError.truncated }
            let v = (UInt16(data[offset]) << 8) | UInt16(data[offset + 1])
            offset += 2
            return v
        }
        mutating func readUInt32() throws -> UInt32 {
            guard offset + 4 <= data.count else { throw SnapshotError.truncated }
            let v = (UInt32(data[offset]) << 24)
                | (UInt32(data[offset + 1]) << 16)
                | (UInt32(data[offset + 2]) << 8)
                | UInt32(data[offset + 3])
            offset += 4
            return v
        }
        mutating func readBytes(count: Int) throws -> [UInt8] {
            guard offset + count <= data.count else { throw SnapshotError.truncated }
            let slice = Array(data[offset..<(offset + count)])
            offset += count
            return slice
        }
        mutating func readString() throws -> String {
            let len = Int(try readUInt32())
            guard offset + len <= data.count else { throw SnapshotError.truncated }
            let sub = data[offset..<(offset + len)]
            offset += len
            return String(decoding: sub, as: UTF8.self)
        }
        mutating func readOptionalString() throws -> String? {
            let present = try readBool()
            return present ? try readString() : nil
        }
    }

    private func writeColor(_ color: VTColor, to w: inout BinaryWriter) {
        switch color {
        case .default:
            w.writeUInt8(0)
        case .indexed(let idx):
            w.writeUInt8(1)
            w.writeUInt8(idx)
        case .rgb(let r, let g, let b):
            w.writeUInt8(2)
            w.writeUInt8(r)
            w.writeUInt8(g)
            w.writeUInt8(b)
        }
    }

    private static func readColor(from r: inout BinaryReader) throws -> VTColor {
        let tag = try r.readUInt8()
        switch tag {
        case 0: return .default
        case 1: return .indexed(try r.readUInt8())
        case 2: return .rgb(try r.readUInt8(), try r.readUInt8(), try r.readUInt8())
        default: throw SnapshotError.invalidHeader
        }
    }

    private func writeStyle(_ s: VTCellStyle, to w: inout BinaryWriter) {
        writeColor(s.foreground, to: &w)
        writeColor(s.background, to: &w)
        writeColor(s.underlineColor, to: &w)
        w.writeUInt8(s.underlineStyle.rawValue)
        w.writeUInt16(s.flags.rawValue)
    }

    private static func readStyle(from r: inout BinaryReader) throws -> VTCellStyle {
        VTCellStyle(
            foreground: try readColor(from: &r),
            background: try readColor(from: &r),
            underlineColor: try readColor(from: &r),
            underlineStyle: VTUnderlineStyle(rawValue: try r.readUInt8()) ?? .none,
            flags: VTCellFlags(rawValue: try r.readUInt16())
        )
    }

    private func writeModes(_ m: VTModes, to w: inout BinaryWriter) {
        var bits: UInt32 = 0
        if m.insertMode { bits |= 1 << 0 }
        if m.linefeedNewline { bits |= 1 << 1 }
        if m.applicationCursorKeys { bits |= 1 << 2 }
        if m.originMode { bits |= 1 << 3 }
        if m.autoWrap { bits |= 1 << 4 }
        if m.cursorVisible { bits |= 1 << 5 }
        if m.reverseVideo { bits |= 1 << 6 }
        if m.altScroll { bits |= 1 << 7 }
        if m.inAlternateScreen { bits |= 1 << 8 }
        if m.focusReporting { bits |= 1 << 9 }
        if m.bracketedPaste { bits |= 1 << 10 }
        if m.synchronizedOutput { bits |= 1 << 11 }
        if m.graphemeClustering { bits |= 1 << 12 }
        if m.colorSchemeReporting { bits |= 1 << 13 }
        if m.inBandResize { bits |= 1 << 14 }
        if m.applicationKeypad { bits |= 1 << 15 }
        w.writeUInt32(bits)
        w.writeUInt8(m.mouseTracking.rawValue)
        w.writeUInt8(m.mouseEncoding.rawValue)
        w.writeUInt8(m.cursorShape.rawValue)
        w.writeUInt8(UInt8(clamping: m.primaryKittyKeyboardStack.count))
        for f in m.primaryKittyKeyboardStack { w.writeUInt32(f) }
        w.writeUInt8(UInt8(clamping: m.alternateKittyKeyboardStack.count))
        for f in m.alternateKittyKeyboardStack { w.writeUInt32(f) }
    }

    private static func readModes(from r: inout BinaryReader) throws -> VTModes {
        let bits = try r.readUInt32()
        var m = VTModes()
        m.insertMode = (bits & (1 << 0)) != 0
        m.linefeedNewline = (bits & (1 << 1)) != 0
        m.applicationCursorKeys = (bits & (1 << 2)) != 0
        m.originMode = (bits & (1 << 3)) != 0
        m.autoWrap = (bits & (1 << 4)) != 0
        m.cursorVisible = (bits & (1 << 5)) != 0
        m.reverseVideo = (bits & (1 << 6)) != 0
        m.altScroll = (bits & (1 << 7)) != 0
        m.inAlternateScreen = (bits & (1 << 8)) != 0
        m.focusReporting = (bits & (1 << 9)) != 0
        m.bracketedPaste = (bits & (1 << 10)) != 0
        m.synchronizedOutput = (bits & (1 << 11)) != 0
        m.graphemeClustering = (bits & (1 << 12)) != 0
        m.colorSchemeReporting = (bits & (1 << 13)) != 0
        m.inBandResize = (bits & (1 << 14)) != 0
        m.applicationKeypad = (bits & (1 << 15)) != 0
        m.mouseTracking = VTMouseTrackingMode(rawValue: try r.readUInt8()) ?? .none
        m.mouseEncoding = VTMouseEncoding(rawValue: try r.readUInt8()) ?? .x10
        m.cursorShape = VTCursorShape(rawValue: try r.readUInt8()) ?? .default
        let pCount = Int(try r.readUInt8())
        for _ in 0..<pCount { m.primaryKittyKeyboardStack.append(try r.readUInt32()) }
        let aCount = Int(try r.readUInt8())
        for _ in 0..<aCount { m.alternateKittyKeyboardStack.append(try r.readUInt32()) }
        return m
    }

    private func writePalette(_ p: VTPaletteOverrides, to w: inout BinaryWriter) {
        func writeOptRGB(_ rgb: (UInt8, UInt8, UInt8)?) {
            if let rgb {
                w.writeBool(true); w.writeUInt8(rgb.0); w.writeUInt8(rgb.1); w.writeUInt8(rgb.2)
            } else {
                w.writeBool(false)
            }
        }
        writeOptRGB(p.foreground)
        writeOptRGB(p.background)
        writeOptRGB(p.cursor)
        w.writeUInt16(UInt16(clamping: p.indexed.count))
        for k in p.indexed.keys.sorted() {
            if let rgb = p.indexed[k] {
                w.writeUInt8(k); w.writeUInt8(rgb.0); w.writeUInt8(rgb.1); w.writeUInt8(rgb.2)
            }
        }
    }

    private static func readPalette(from r: inout BinaryReader) throws -> VTPaletteOverrides {
        func readOptRGB() throws -> (UInt8, UInt8, UInt8)? {
            guard try r.readBool() else { return nil }
            return (try r.readUInt8(), try r.readUInt8(), try r.readUInt8())
        }
        var p = VTPaletteOverrides()
        p.foreground = try readOptRGB()
        p.background = try readOptRGB()
        p.cursor = try readOptRGB()
        let count = Int(try r.readUInt16())
        for _ in 0..<count {
            let k = try r.readUInt8()
            p.indexed[k] = (try r.readUInt8(), try r.readUInt8(), try r.readUInt8())
        }
        return p
    }

    private func writeSavedCursor(_ s: VTSavedCursor, to w: inout BinaryWriter) {
        w.writeUInt16(UInt16(clamping: s.row))
        w.writeUInt16(UInt16(clamping: s.col))
        writeStyle(s.style, to: &w)
        w.writeBool(s.originMode)
        w.writeBool(s.autoWrap)
        w.writeBool(s.pendingWrap)
    }

    private static func readSavedCursor(from r: inout BinaryReader) throws -> VTSavedCursor {
        VTSavedCursor(
            row: Int(try r.readUInt16()),
            col: Int(try r.readUInt16()),
            style: try readStyle(from: &r),
            originMode: try r.readBool(),
            autoWrap: try r.readBool(),
            pendingWrap: try r.readBool()
        )
    }

    private func writeLine(_ line: VTLine, to w: inout BinaryWriter) {
        let len = line.trimmedLength()
        w.writeBool(line.wrapped)
        w.writeUInt16(UInt16(clamping: len))
        // Style run-length encoding: emit style marker only when style changes.
        var lastStyle = VTCellStyle.default
        for i in 0..<len {
            let cell = line.cells[i]
            let styleChanged = cell.style != lastStyle
            let hasHL = cell.hyperlinkID != 0
            var flags: UInt8 = cell.width & 0x03
            if styleChanged { flags |= 0x04 }
            if hasHL { flags |= 0x08 }
            w.writeUInt8(flags)
            if styleChanged {
                writeStyle(cell.style, to: &w)
                lastStyle = cell.style
            }
            if hasHL {
                w.writeUInt32(cell.hyperlinkID)
            }
            if cell.width > 0 {
                let utf8 = Array(cell.text.utf8)
                w.writeUInt8(UInt8(clamping: utf8.count))
                w.writeBytes(Array(utf8.prefix(255)))
            }
        }
    }

    private static func readLine(from r: inout BinaryReader, cols: Int) throws -> VTLine {
        let wrapped = try r.readBool()
        let len = Int(try r.readUInt16())
        var line = VTLine(cols: cols, wrapped: wrapped)
        var currentStyle = VTCellStyle.default
        for i in 0..<len {
            let flags = try r.readUInt8()
            let width = flags & 0x03
            if (flags & 0x04) != 0 {
                currentStyle = try readStyle(from: &r)
            }
            let hl: UInt32 = (flags & 0x08) != 0 ? try r.readUInt32() : 0
            let text: String
            if width > 0 {
                let byteLen = Int(try r.readUInt8())
                let bytes = try r.readBytes(count: byteLen)
                text = String(decoding: bytes, as: UTF8.self)
            } else {
                text = ""
            }
            if i < cols {
                line.cells[i] = VTCell(text: text, width: width, style: currentStyle, hyperlinkID: hl)
            }
        }
        return line
    }

    private func writeScreen(_ screen: VTScreenBuffer, to w: inout BinaryWriter) {
        w.writeUInt16(UInt16(clamping: screen.rows))
        w.writeUInt16(UInt16(clamping: screen.cols))
        w.writeUInt16(UInt16(clamping: screen.cursorRow))
        w.writeUInt16(UInt16(clamping: screen.cursorCol))
        w.writeBool(screen.pendingWrap)
        w.writeUInt16(UInt16(clamping: screen.scrollTop))
        w.writeUInt16(UInt16(clamping: screen.scrollBottom))

        let sb = screen.scrollbackLines
        w.writeUInt32(UInt32(clamping: sb.count))
        for line in sb {
            writeLine(line, to: &w)
        }
        for line in screen.lines {
            writeLine(line, to: &w)
        }
    }

    private static func readScreen(from r: inout BinaryReader, maxScrollback: Int) throws -> VTScreenBuffer {
        let rows = max(1, Int(try r.readUInt16()))
        let cols = max(1, Int(try r.readUInt16()))
        var screen = VTScreenBuffer(rows: rows, cols: cols, maxScrollback: maxScrollback)
        screen.cursorRow = min(Int(try r.readUInt16()), rows - 1)
        screen.cursorCol = min(Int(try r.readUInt16()), cols - 1)
        screen.pendingWrap = try r.readBool()
        screen.scrollTop = min(Int(try r.readUInt16()), rows - 1)
        screen.scrollBottom = min(Int(try r.readUInt16()), rows - 1)
        if screen.scrollTop > screen.scrollBottom {
            screen.scrollTop = 0
            screen.scrollBottom = rows - 1
        }
        let sbCount = Int(try r.readUInt32())
        var sb: [VTLine] = []
        sb.reserveCapacity(min(sbCount, maxScrollback))
        for _ in 0..<sbCount {
            sb.append(try readLine(from: &r, cols: cols))
        }
        screen.replaceScrollback(sb)
        for i in 0..<rows {
            screen.lines[i] = try readLine(from: &r, cols: cols)
        }
        return screen
    }

    // MARK: - DEC Special Graphics Charset (ESC ( 0)

    private static let decSpecialGraphics: [UInt32: UnicodeScalar] = [
        0x60: "\u{25C6}", // ◆
        0x61: "\u{2592}", // ▒
        0x66: "\u{00B0}", // °
        0x67: "\u{00B1}", // ±
        0x6A: "\u{2518}", // ┘
        0x6B: "\u{2510}", // ┐
        0x6C: "\u{250C}", // ┌
        0x6D: "\u{2514}", // └
        0x6E: "\u{253C}", // ┼
        0x71: "\u{2500}", // ─
        0x74: "\u{251C}", // ├
        0x75: "\u{2524}", // ┤
        0x76: "\u{2534}", // ┴
        0x77: "\u{252C}", // ┬
        0x78: "\u{2502}", // │
        0x79: "\u{2264}", // ≤
        0x7A: "\u{2265}", // ≥
        0x7B: "\u{03C0}", // π
        0x7C: "\u{2260}", // ≠
        0x7D: "\u{00A3}", // £
        0x7E: "\u{00B7}", // ·
    ]
}
