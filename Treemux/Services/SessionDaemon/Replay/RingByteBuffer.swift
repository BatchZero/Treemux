//
//  RingByteBuffer.swift
//  Treemux
//
//  Growable / truncating byte ring with a monotonic absolute offset. Chunks are
//  kept in a deque of `Data` with a running base offset so appending never
//  memmoves the retained bytes. Not thread-safe: the daemon's session object
//  serializes access.
//
//  This file is shared by the GUI app, the `treemux-helper` executable and the
//  test bundle. It must stay free of UI frameworks and of any other app code.
//

import Foundation

struct RingByteBuffer: Sendable {

    /// Default capacity: 16 MiB per session.
    static let defaultCapacity = 16 << 20

    /// Maximum number of retained bytes.
    let capacity: Int

    /// Number of retained bytes.
    private(set) var count = 0

    private var chunks: [Data] = []
    /// Index of the first live chunk in `chunks`.
    private var head = 0
    /// Consumed prefix inside `chunks[head]`.
    private var headStart = 0
    /// Total bytes ever appended; absolute offsets are positions in this stream.
    private var totalAppended: UInt64 = 0

    /// Absolute offset of the oldest retained byte (equals `newestOffset` when empty).
    var oldestOffset: UInt64 { totalAppended - UInt64(count) }

    /// Absolute offset just past the newest byte; never decreases, not even on `removeAll()`.
    var newestOffset: UInt64 { totalAppended }

    var isEmpty: Bool { count == 0 }

    init(capacity: Int = RingByteBuffer.defaultCapacity) {
        self.capacity = max(0, capacity)
    }

    /// Target slab size for coalescing small interactive PTY writes so 16 MiB
    /// of small chunks stays ~256 slabs instead of hundreds of thousands of Data objects.
    private static let coalescingSlabSize = 64 * 1024

    /// Appends bytes, dropping the oldest ones once `capacity` is exceeded.
    mutating func append(_ data: Data) {
        guard !data.isEmpty, capacity > 0 else { return }
        // Coalesce small appends into the tail slab when it has room and is not
        // pinned by `head` exceeding capacity.
        let tailIndex = chunks.count - 1
        if tailIndex >= head,
           chunks[tailIndex].count + data.count <= Self.coalescingSlabSize,
           chunks[tailIndex].count + data.count <= capacity {
            chunks[tailIndex].append(data)
        } else {
            chunks.append(data)
        }
        count += data.count
        totalAppended += UInt64(data.count)

        var overflow = count - capacity
        while overflow > 0 {
            let available = chunks[head].count - headStart
            if available <= overflow {
                overflow -= available
                count -= available
                head += 1
                headStart = 0
            } else {
                headStart += overflow
                count -= overflow
                overflow = 0
                // Do not pin a chunk that is larger than the whole ring: copy the retained tail.
                if chunks[head].count > capacity {
                    let chunk = chunks[head]
                    chunks[head] = Data(chunk[(chunk.startIndex + headStart)...])
                    headStart = 0
                }
            }
        }

        // Amortized compaction of the consumed prefix of the chunk array.
        if head >= 16, head * 2 >= chunks.count {
            chunks.removeFirst(head)
            head = 0
        }
    }

    /// Bytes starting at `absolute` (clamped to `oldestOffset`) up to `length`
    /// bytes or the newest byte, whichever comes first.
    func slice(from absolute: UInt64, length: Int? = nil) -> Data {
        let start = max(absolute, oldestOffset)
        guard start < newestOffset else { return Data() }
        var remaining = min(length.map { max(0, $0) } ?? Int.max, Int(newestOffset - start))
        guard remaining > 0 else { return Data() }

        var result = Data(capacity: remaining)
        var cursor = oldestOffset
        var chunkOffset = headStart
        for index in head..<chunks.count {
            let chunk = chunks[index]
            let lower = chunk.startIndex + chunkOffset
            let upper = chunk.endIndex
            chunkOffset = 0
            let chunkEnd = cursor + UInt64(upper - lower)
            if chunkEnd <= start {
                cursor = chunkEnd
                continue
            }
            let skip = start > cursor ? Int(start - cursor) : 0
            let from = lower + skip
            let to = min(upper, from + remaining)
            if from < to {
                result.append(chunk[from..<to])
                remaining -= to - from
            }
            cursor = chunkEnd
            if remaining <= 0 { break }
        }
        return result
    }

    /// Drops every retained byte. Offsets stay monotonic: `oldestOffset` becomes `newestOffset`.
    mutating func removeAll() {
        chunks.removeAll(keepingCapacity: false)
        head = 0
        headStart = 0
        count = 0
    }
}
