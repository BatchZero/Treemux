//
//  DaemonProtocol.swift
//  Treemux
//
//  Binary framing for the treemux-server Unix socket protocol.
//
//  Frame layout: `[u32 length big-endian][u8 type][payload]`.
//  `length` counts payload bytes only (the type byte is not included). Control
//  frames carry a UTF-8 JSON payload (see `DaemonMessages.swift`), data frames
//  (`output` / `input`) carry raw bytes. Payloads are limited to 1 MiB; larger
//  frames are rejected as soon as their header is seen, so the decoder never
//  buffers more than one valid frame.
//
//  This file is shared by the GUI app, the `treemux-helper` executable and the
//  test bundle. It must stay free of UI frameworks and of any other app code.
//

import Foundation

/// Frame type byte of the daemon wire protocol.
enum DaemonFrameType: UInt8, Codable, Sendable {
    // Handshake
    case hello = 0x01
    case helloAck = 0x02
    case error = 0x03

    // Session creation
    case spawn = 0x10
    case spawned = 0x11

    // Attach / replay
    case attach = 0x20
    case attaching = 0x21
    case replayEnd = 0x22

    // Data path
    case output = 0x30
    case input = 0x31
    case resize = 0x32
    case meta = 0x33
    case event = 0x34
    case detach = 0x35

    // Enumeration / termination
    case list = 0x40
    case sessions = 0x41
    case kill = 0x42
    /// Shut the server down (`StopMessage`); advertised as feature `stop-if-idle`.
    case stop = 0x43

    // Liveness
    case ping = 0x50
    case pong = 0x51
    /// System wake / network recovery hint (`WakeMessage`); advertised as feature `wake-reconnect`.
    case wake = 0x52

    // Headless VT screen inspection & input injection
    case capture = 0x58
    case captured = 0x59
    case sendInput = 0x5A

    // Server-authoritative window / tab / split layout (P2-2)
    case layoutGet = 0x60
    case layoutState = 0x61
    case layoutMutate = 0x62

    // Cross-host tooling over single-host tunnel (P2-4)
    case forwardOpen = 0x70
    case forwardOpened = 0x71
    case forwardData = 0x72
    case forwardClose = 0x73
    case openRequest = 0x74
    case fileTransferBegin = 0x75
    case fileTransferChunk = 0x76
    case fileTransferEnd = 0x77
    case fileTransferAck = 0x78
}

/// Protocol-level constants shared by both peers.
enum DaemonProtocol {
    /// Version advertised in `HELLO` / `HELLO_ACK`. Bump on incompatible changes.
    static let version = 1
    /// Maximum payload size of a single frame (1 MiB).
    static let maxPayloadSize = 1 << 20
}

/// One decoded frame.
struct DaemonFrame: Equatable, Sendable {
    var type: DaemonFrameType
    var payload: Data

    init(type: DaemonFrameType, payload: Data = Data()) {
        self.type = type
        self.payload = payload
    }
}

/// Errors raised by the streaming decoder.
enum DaemonFrameError: Error, Equatable {
    /// The header announced a payload larger than `DaemonProtocol.maxPayloadSize`.
    case oversized(Int)
    /// The stream ended in the middle of a frame (see `Decoder.finish()`).
    case truncated
    /// The type byte does not map to a known `DaemonFrameType`.
    case unknownType(UInt8)
}

/// Errors surfaced by a control or attach connection to the session daemon.
enum DaemonControlError: Error, Equatable {
    case notConnected
    case protocolMismatch(server: Int, client: Int)
    case serverError(code: String, message: String)
    case unexpectedFrame(DaemonFrameType)
    case closed
    case timeout
}

enum DaemonFrameCodec {

    /// Size of the `[u32 length][u8 type]` header.
    static let headerSize = 5

    /// Encodes a single frame.
    ///
    /// Payloads larger than `DaemonProtocol.maxPayloadSize` are a programmer error (the
    /// peer rejects them); `assert` catches that in debug builds without crashing release
    /// builds.
    static func encode(_ frame: DaemonFrame) -> Data {
        assert(frame.payload.count <= DaemonProtocol.maxPayloadSize,
               "frame payload exceeds the protocol limit; split it before sending")
        var out = Data(capacity: headerSize + frame.payload.count)
        let length = UInt32(truncatingIfNeeded: frame.payload.count)
        out.append(UInt8(truncatingIfNeeded: length >> 24))
        out.append(UInt8(truncatingIfNeeded: length >> 16))
        out.append(UInt8(truncatingIfNeeded: length >> 8))
        out.append(UInt8(truncatingIfNeeded: length))
        out.append(frame.type.rawValue)
        out.append(frame.payload)
        return out
    }

    /// Streaming decoder: feed arbitrary chunks, get complete frames back.
    ///
    /// A thrown error means the byte stream is corrupt. Nothing is consumed in that case, so
    /// repeated feeds keep failing until `reset()` is called or the connection is dropped.
    struct Decoder: Sendable {
        private var storage = Data()
        private var storageOffset = 0

        /// Bytes received but not yet decoded as complete frames.
        var buffer: Data {
            if storageOffset == 0 { return storage }
            return storage.subdata(in: storageOffset..<storage.endIndex)
        }

        init() {}

        /// Appends a chunk and returns every frame that became complete.
        mutating func feed(_ chunk: Data) throws -> [DaemonFrame] {
            var frames: [DaemonFrame] = []
            try chunk.withUnsafeBytes { raw in
                try feed(raw) { frames.append($0) }
            }
            return frames
        }

        /// Appends raw bytes directly and returns every complete frame without
        /// requiring the caller to allocate an intermediate `Data` wrapper.
        mutating func feed(_ bytes: UnsafeRawBufferPointer) throws -> [DaemonFrame] {
            var frames: [DaemonFrame] = []
            try feed(bytes) { frames.append($0) }
            return frames
        }

        /// Appends raw bytes and invokes `onFrame` for each complete frame.
        /// When `skipOutputPayloads` is true, `.output` frames are validated and
        /// skipped without copying their payloads (used by the relay frame observer).
        mutating func feed(
            _ bytes: UnsafeRawBufferPointer,
            skipOutputPayloads: Bool = false,
            onFrame: (DaemonFrame) -> Void
        ) throws {
            if let base = bytes.bindMemory(to: UInt8.self).baseAddress, !bytes.isEmpty {
                storage.append(base, count: bytes.count)
            }
            var cursor = storageOffset
            let end = storage.endIndex
            while true {
                let available = end - cursor
                guard available >= DaemonFrameCodec.headerSize else { break }
                let length = Int(DaemonFrameCodec.readLength(storage, at: cursor))
                let typeByte = storage[cursor + 4]
                guard length <= DaemonProtocol.maxPayloadSize else {
                    throw DaemonFrameError.oversized(length)
                }
                guard let type = DaemonFrameType(rawValue: typeByte) else {
                    throw DaemonFrameError.unknownType(typeByte)
                }
                guard available - DaemonFrameCodec.headerSize >= length else { break }
                if !(skipOutputPayloads && type == .output) {
                    let payloadStart = cursor + DaemonFrameCodec.headerSize
                    onFrame(DaemonFrame(type: type, payload: storage.subdata(in: payloadStart..<(payloadStart + length))))
                }
                cursor += DaemonFrameCodec.headerSize + length
            }
            if cursor > storageOffset {
                if cursor == end {
                    storage.removeAll(keepingCapacity: true)
                    storageOffset = 0
                } else {
                    storageOffset = cursor
                    // Amortized compaction: only shift once consumed prefix is
                    // at least half of storage and >= 64 KiB.
                    if storageOffset >= 65_536 && storageOffset * 2 >= storage.count {
                        storage.removeSubrange(storage.startIndex..<storageOffset)
                        storageOffset = 0
                    }
                }
            }
        }

        /// Call at end of stream. Throws `.truncated` when a partial frame is still buffered.
        mutating func finish() throws {
            guard storageOffset >= storage.endIndex else {
                reset()
                throw DaemonFrameError.truncated
            }
        }

        /// Drops any buffered partial frame.
        mutating func reset() {
            storage.removeAll(keepingCapacity: false)
            storageOffset = 0
        }
    }

    // MARK: - Helpers

    private static func readLength(_ data: Data, at index: Int) -> UInt32 {
        let b0 = UInt32(data[index])
        let b1 = UInt32(data[index + 1])
        let b2 = UInt32(data[index + 2])
        let b3 = UInt32(data[index + 3])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }
}
