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
        /// Bytes received but not yet decoded as complete frames.
        private(set) var buffer = Data()

        init() {}

        /// Appends a chunk and returns every frame that became complete.
        mutating func feed(_ chunk: Data) throws -> [DaemonFrame] {
            if !chunk.isEmpty {
                buffer.append(chunk)
            }
            var frames: [DaemonFrame] = []
            var cursor = buffer.startIndex
            while true {
                let available = buffer.endIndex - cursor
                guard available >= DaemonFrameCodec.headerSize else { break }
                let length = Int(DaemonFrameCodec.readLength(buffer, at: cursor))
                let typeByte = buffer[cursor + 4]
                guard length <= DaemonProtocol.maxPayloadSize else {
                    throw DaemonFrameError.oversized(length)
                }
                guard let type = DaemonFrameType(rawValue: typeByte) else {
                    throw DaemonFrameError.unknownType(typeByte)
                }
                guard available - DaemonFrameCodec.headerSize >= length else { break }
                let payloadStart = cursor + DaemonFrameCodec.headerSize
                frames.append(DaemonFrame(type: type, payload: buffer.subdata(in: payloadStart..<(payloadStart + length))))
                cursor += DaemonFrameCodec.headerSize + length
            }
            if cursor > buffer.startIndex {
                if cursor == buffer.endIndex {
                    buffer.removeAll(keepingCapacity: true)
                } else {
                    buffer.removeFirst(cursor - buffer.startIndex)
                }
            }
            return frames
        }

        /// Call at end of stream. Throws `.truncated` when a partial frame is still buffered.
        mutating func finish() throws {
            guard buffer.isEmpty else {
                reset()
                throw DaemonFrameError.truncated
            }
        }

        /// Drops any buffered partial frame.
        mutating func reset() {
            buffer.removeAll(keepingCapacity: false)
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
