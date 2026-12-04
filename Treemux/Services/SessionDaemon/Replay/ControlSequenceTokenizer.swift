//
//  ControlSequenceTokenizer.swift
//  Treemux
//
//  Streaming byte tokenizer for VT output (xterm-ish). It splits a PTY byte
//  stream into text runs, CSI / OSC / DCS / APC / PM / SOS sequences, other
//  escape sequences and BEL so that `ReplayFilter` can decide per token what a
//  freshly attached client should receive.
//
//  Guarantees:
//  - `feed` + `flush` emit tokens whose concatenated `raw` bytes equal the input
//    (sequences that are dropped are the filter's decision, never the tokenizer's).
//  - Only 7-bit ESC introducers start sequences; raw C1 bytes (0x80–0x9F) are
//    never interpreted, so UTF-8 continuation bytes cannot be mistaken for CSI/ST.
//  - Incomplete trailing sequences are buffered up to 64 KiB; beyond that they
//    are flushed as text so memory stays bounded.
//
//  This file is shared by the GUI app, the `treemux-helper` executable and the
//  test bundle. It must stay free of UI frameworks and of any other app code.
//

import Foundation

/// Classification of a token emitted by `ControlSequenceTokenizer`.
enum ControlSequenceKind: Equatable, Sendable {
    /// A maximal run of text (UTF-8 passed through byte-wise) including C0
    /// controls other than ESC and BEL.
    case text
    /// `ESC [` … final byte (0x40–0x7E).
    case csi
    /// `ESC ]` … terminated by BEL or `ESC \`.
    case osc
    /// `ESC P` … `ESC \`.
    case dcs
    /// `ESC _` … `ESC \`.
    case apc
    /// `ESC ^` … `ESC \`.
    case pm
    /// `ESC X` … `ESC \`.
    case sos
    /// Escape sequences other than the string / CSI introducers, e.g. `ESC ( B`,
    /// `ESC =`, `ESC 7` or a bare `ESC \`.
    case escape
    /// BEL (0x07) outside of a string; emitted as its own token so the filter
    /// can turn it into an event.
    case control
}

struct ControlSequenceToken: Equatable, Sendable {
    var kind: ControlSequenceKind
    /// Exact bytes of the token, introducer and terminator included.
    var raw: Data
    /// `0x07` for BEL-terminated strings, `0x1B` (the ESC of `ESC \`) for
    /// ST-terminated strings, `nil` for unterminated strings and non-string tokens.
    var terminator: UInt8?

    init(kind: ControlSequenceKind, raw: Data, terminator: UInt8? = nil) {
        self.kind = kind
        self.raw = raw
        self.terminator = terminator
    }
}

struct ControlSequenceTokenizer: Sendable {

    /// Maximum bytes buffered for an incomplete sequence before it is flushed as text.
    static let maxPendingBytes = 64 * 1024
    /// Maximum length of a single text run token.
    static let maxTextRunBytes = 64 * 1024

    private static let escape: UInt8 = 0x1B
    private static let bel: UInt8 = 0x07
    private static let belData = Data([0x07])

    enum State: Equatable, Sendable {
        case idle
        /// ESC seen, waiting for the introducer byte.
        case escape
        /// ESC followed by one or more intermediate bytes (0x20–0x2F), waiting for the final byte.
        case escIntermediate
        case csi
        case osc
        /// ESC seen inside a string: the next byte decides between ST (`\`) and an aborted string.
        case oscEsc
        case dcs, dcsEsc
        case apc, apcEsc
        case pm, pmEsc
        case sos, sosEsc
    }

    private(set) var state: State = .idle
    private var pending: [UInt8] = []

    init() {}

    /// Feeds bytes, calling `emit` for every complete token. Text runs are
    /// closed at the end of each call; incomplete sequences stay buffered.
    mutating func feed(_ bytes: Data, emit: (ControlSequenceToken) -> Void) {
        guard !bytes.isEmpty else { return }
        // Start index (within this chunk) of the text run currently being collected, or -1.
        var runStart = state == .idle ? 0 : -1

        bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            let count = raw.count
            var index = 0
            while index < count {
                let byte = raw[index]

                if state == .idle {
                    if byte == Self.escape {
                        if runStart >= 0, runStart < index {
                            emit(Self.textToken(base, runStart, index))
                        }
                        runStart = -1
                        pending.removeAll(keepingCapacity: true)
                        pending.append(Self.escape)
                        state = .escape
                    } else if byte == Self.bel {
                        if runStart >= 0, runStart < index {
                            emit(Self.textToken(base, runStart, index))
                        }
                        emit(ControlSequenceToken(kind: .control, raw: Self.belData))
                        runStart = index + 1
                    } else if runStart >= 0, index - runStart >= Self.maxTextRunBytes {
                        emit(Self.textToken(base, runStart, index))
                        runStart = index
                    }
                    index += 1
                    continue
                }

                // Inside a sequence. A string aborted by ESC re-processes the
                // offending byte in the new `.escape` state.
                let current = byte
                while true {
                    switch step(current, emit: emit) {
                    case .finished:
                        state = .idle
                        runStart = index + 1
                    case .reprocess:
                        continue
                    case .consumed:
                        break
                    }
                    break
                }
                index += 1
            }

            if state == .idle, runStart >= 0, runStart < count {
                emit(Self.textToken(base, runStart, count))
            }
        }
    }

    /// End of stream: emits whatever is pending as text and returns to `.idle`.
    mutating func flush(emit: (ControlSequenceToken) -> Void) {
        if state != .idle, !pending.isEmpty {
            emit(ControlSequenceToken(kind: .text, raw: Data(pending)))
        }
        pending.removeAll(keepingCapacity: true)
        state = .idle
    }

    /// Convenience: tokenizes a chunk completely (without flushing partial sequences).
    mutating func tokenize(_ bytes: Data) -> [ControlSequenceToken] {
        var tokens: [ControlSequenceToken] = []
        feed(bytes) { tokens.append($0) }
        return tokens
    }

    // MARK: - State machine

    private enum StepResult {
        /// Byte consumed; the sequence may still be in progress.
        case consumed
        /// A token was emitted and the tokenizer is back in `.idle`.
        case finished
        /// A string was aborted; the byte must be re-processed in the new `.escape` state.
        case reprocess
    }

    private mutating func step(_ byte: UInt8, emit: (ControlSequenceToken) -> Void) -> StepResult {
        let result = stepInner(byte, emit: emit)
        if result == .consumed, pending.count > Self.maxPendingBytes {
            // Bounded buffering: give the bytes back as text and start over.
            emit(ControlSequenceToken(kind: .text, raw: Data(pending)))
            pending.removeAll(keepingCapacity: true)
            state = .idle
            return .finished
        }
        return result
    }

    private mutating func stepInner(_ byte: UInt8, emit: (ControlSequenceToken) -> Void) -> StepResult {
        switch state {
        case .idle:
            return .finished

        case .escape:
            switch byte {
            case 0x5B: // [
                pending.append(byte)
                state = .csi
            case 0x5D: // ]
                pending.append(byte)
                state = .osc
            case 0x50: // P
                pending.append(byte)
                state = .dcs
            case 0x5F: // _
                pending.append(byte)
                state = .apc
            case 0x5E: // ^
                pending.append(byte)
                state = .pm
            case 0x58: // X
                pending.append(byte)
                state = .sos
            case 0x20...0x2F:
                pending.append(byte)
                state = .escIntermediate
            case Self.escape:
                // A second ESC aborts the first one; keep it in the stream as text.
                emit(ControlSequenceToken(kind: .text, raw: Data(pending)))
                pending.removeAll(keepingCapacity: true)
                pending.append(Self.escape)
            default:
                // Final byte (ESC 7, ESC =, ESC c, bare ESC \, or stray C0 / 8-bit bytes).
                pending.append(byte)
                emit(ControlSequenceToken(kind: .escape, raw: Data(pending)))
                pending.removeAll(keepingCapacity: true)
                return .finished
            }
            return .consumed

        case .escIntermediate:
            switch byte {
            case 0x20...0x2F:
                pending.append(byte)
            case Self.escape:
                emit(ControlSequenceToken(kind: .text, raw: Data(pending)))
                pending.removeAll(keepingCapacity: true)
                pending.append(Self.escape)
                state = .escape
            default:
                pending.append(byte)
                emit(ControlSequenceToken(kind: .escape, raw: Data(pending)))
                pending.removeAll(keepingCapacity: true)
                return .finished
            }
            return .consumed

        case .csi:
            switch byte {
            case 0x40...0x7E:
                pending.append(byte)
                emit(ControlSequenceToken(kind: .csi, raw: Data(pending)))
                pending.removeAll(keepingCapacity: true)
                return .finished
            case Self.escape:
                emit(ControlSequenceToken(kind: .text, raw: Data(pending)))
                pending.removeAll(keepingCapacity: true)
                pending.append(Self.escape)
                state = .escape
            default:
                // Parameter (0x30–0x3F), intermediate (0x20–0x2F) or stray bytes are collected.
                pending.append(byte)
            }
            return .consumed

        case .osc, .dcs, .apc, .pm, .sos:
            if byte == Self.bel, state == .osc {
                pending.append(byte)
                emit(ControlSequenceToken(kind: .osc, raw: Data(pending), terminator: Self.bel))
                pending.removeAll(keepingCapacity: true)
                return .finished
            }
            if byte == Self.escape {
                state = Self.escapedState(for: state)
            } else {
                pending.append(byte)
            }
            return .consumed

        case .oscEsc, .dcsEsc, .apcEsc, .pmEsc, .sosEsc:
            let kind = Self.stringKind(for: state)
            if byte == 0x5C { // ESC \ = ST
                pending.append(Self.escape)
                pending.append(byte)
                emit(ControlSequenceToken(kind: kind, raw: Data(pending), terminator: Self.escape))
                pending.removeAll(keepingCapacity: true)
                return .finished
            }
            // ESC followed by anything else aborts the string and starts a new sequence.
            emit(ControlSequenceToken(kind: kind, raw: Data(pending), terminator: nil))
            pending.removeAll(keepingCapacity: true)
            pending.append(Self.escape)
            state = .escape
            return .reprocess
        }
    }

    private static func escapedState(for state: State) -> State {
        switch state {
        case .osc: return .oscEsc
        case .dcs: return .dcsEsc
        case .apc: return .apcEsc
        case .pm: return .pmEsc
        case .sos: return .sosEsc
        default: return state
        }
    }

    private static func stringKind(for state: State) -> ControlSequenceKind {
        switch state {
        case .osc, .oscEsc: return .osc
        case .dcs, .dcsEsc: return .dcs
        case .apc, .apcEsc: return .apc
        case .pm, .pmEsc: return .pm
        case .sos, .sosEsc: return .sos
        default: return .escape
        }
    }

    private static func textToken(_ base: UnsafeRawPointer, _ start: Int, _ end: Int) -> ControlSequenceToken {
        ControlSequenceToken(kind: .text, raw: Data(bytes: base + start, count: end - start))
    }
}
