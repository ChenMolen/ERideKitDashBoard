import Foundation

/// Active GATT write transfer mode.
public enum BLEWriteMode: String, Equatable, Sendable {
    case withoutResponse
    case withResponse
}

/// Queued outbound packet tracked for incremental ATT MTU chunking.
public struct BLEOutgoingPacket: Equatable, Sendable {
    public let id: UInt64
    public let data: Data
    public var offset: Int
    public let characteristicUUID: String
    public let preferredMode: BLEWriteMode
    public let maxChunkSize: Int

    public init(
        id: UInt64,
        data: Data,
        offset: Int = 0,
        characteristicUUID: String,
        preferredMode: BLEWriteMode,
        maxChunkSize: Int
    ) {
        self.id = id
        self.data = data.startIndex == 0 ? data : Data(data)
        self.offset = offset
        self.characteristicUUID = characteristicUUID
        self.preferredMode = preferredMode
        self.maxChunkSize = maxChunkSize
    }
}

/// Single MTU-bounded slice popped from `BLEWriteQueue` for transmission.
public struct BLEWriteChunk: Equatable, Sendable {
    public let packetID: UInt64
    public let chunk: Data
    public let characteristicUUID: String
    public let mode: BLEWriteMode
    public let isFinalChunkOfPacket: Bool

    public init(
        packetID: UInt64,
        chunk: Data,
        characteristicUUID: String,
        mode: BLEWriteMode,
        isFinalChunkOfPacket: Bool
    ) {
        self.packetID = packetID
        self.chunk = chunk
        self.characteristicUUID = characteristicUUID
        self.mode = mode
        self.isFinalChunkOfPacket = isFinalChunkOfPacket
    }
}

/// Pure-Swift MTU-chunking write queue with partial-head-preserving overflow eviction.
public struct BLEWriteQueue: Sendable {
    public let maxDepth: Int
    public private(set) var packets: [BLEOutgoingPacket] = []
    public private(set) var waitingForWriteResponse: Bool = false
    private var nextPacketID: UInt64 = 1

    public init(maxDepth: Int = 24) {
        self.maxDepth = max(1, maxDepth)
    }

    public var count: Int { packets.count }
    public var isEmpty: Bool { packets.isEmpty }

    /// Computes effective ATT write chunk size, never falling below the 20-byte BLE baseline.
    public static func effectiveChunkSize(negotiatedMaxWriteLength: Int) -> Int {
        max(20, negotiatedMaxWriteLength)
    }

    /// Enqueues a packet and evicts oldest complete unstarted packets when queue depth reaches `maxDepth`.
    /// If `packets[0].offset > 0` (partially transmitted head packet), `packets[0]` is strictly preserved
    /// and eviction removes complete unstarted packets starting at index `1`.
    @discardableResult
    public mutating func enqueue(
        data: Data,
        characteristicUUID: String,
        preferredMode: BLEWriteMode,
        negotiatedMaxWriteLength: Int
    ) -> (enqueued: BLEOutgoingPacket, evictedCount: Int) {
        var evictedCount = 0
        while packets.count >= maxDepth, !packets.isEmpty {
            if packets[0].offset > 0 {
                if packets.count > 1 {
                    packets.remove(at: 1)
                    evictedCount += 1
                } else {
                    break
                }
            } else {
                packets.remove(at: 0)
                evictedCount += 1
            }
        }

        let normalizedData = data.startIndex == 0 ? data : Data(data)
        let chunkSize = Self.effectiveChunkSize(negotiatedMaxWriteLength: negotiatedMaxWriteLength)
        let packet = BLEOutgoingPacket(
            id: nextPacketID,
            data: normalizedData,
            offset: 0,
            characteristicUUID: characteristicUUID,
            preferredMode: preferredMode,
            maxChunkSize: chunkSize
        )
        nextPacketID &+= 1
        packets.append(packet)
        return (packet, evictedCount)
    }

    /// Pops the next transmittable chunk from the head packet without splitting across packet boundaries.
    public mutating func nextChunk(
        canSendWriteWithoutResponse: Bool,
        modeOverride: BLEWriteMode? = nil
    ) -> BLEWriteChunk? {
        guard let head = packets.first else {
            return nil
        }

        let mode = modeOverride ?? head.preferredMode
        switch mode {
        case .withoutResponse:
            guard canSendWriteWithoutResponse else { return nil }
        case .withResponse:
            guard !waitingForWriteResponse else { return nil }
            waitingForWriteResponse = true
        }

        let totalCount = head.data.count
        let clampedOffset = min(max(0, head.offset), totalCount)
        let end = min(totalCount, clampedOffset + max(1, head.maxChunkSize))
        let startIndex = head.data.index(head.data.startIndex, offsetBy: clampedOffset)
        let endIndex = head.data.index(head.data.startIndex, offsetBy: end)
        let slice = head.data.subdata(in: startIndex..<endIndex)
        let isFinal = end >= totalCount

        if isFinal {
            packets.removeFirst()
        } else {
            packets[0].offset = end
        }

        return BLEWriteChunk(
            packetID: head.id,
            chunk: slice,
            characteristicUUID: head.characteristicUUID,
            mode: mode,
            isFinalChunkOfPacket: isFinal
        )
    }

    /// Clears the in-flight `.withResponse` gate when CoreBluetooth finishes a confirmed write.
    public mutating func didCompleteWriteWithResponse() {
        waitingForWriteResponse = false
    }

    /// Clears all queued packets and resets response gating.
    public mutating func clear() {
        packets.removeAll()
        waitingForWriteResponse = false
    }
}

/// Tracks silent outbound writes and flips `.withoutResponse <-> .withResponse` when a bridge drops frames.
public struct SilentWriteModeMonitor: Sendable {
    public private(set) var currentMode: BLEWriteMode
    public let supportsWithoutResponse: Bool
    public let supportsWithResponse: Bool
    public let timeoutSeconds: TimeInterval
    public private(set) var firstUnansweredWriteUptime: TimeInterval?
    public private(set) var flipCount: Int = 0

    public init(
        initialMode: BLEWriteMode,
        supportsWithoutResponse: Bool,
        supportsWithResponse: Bool,
        timeoutSeconds: TimeInterval
    ) {
        self.currentMode = initialMode
        self.supportsWithoutResponse = supportsWithoutResponse
        self.supportsWithResponse = supportsWithResponse
        self.timeoutSeconds = timeoutSeconds
    }

    public var canFlip: Bool {
        supportsWithoutResponse && supportsWithResponse && timeoutSeconds > 0
    }

    /// Marks the start of an unanswered outbound write window if none is active.
    public mutating func recordWriteSent(at uptime: TimeInterval) {
        guard canFlip else { return }
        if firstUnansweredWriteUptime == nil {
            firstUnansweredWriteUptime = uptime
        }
    }

    /// Cancels the pending silent-timeout window when inbound GATT data arrives.
    public mutating func recordInboundResponse(at uptime: TimeInterval) {
        _ = uptime
        firstUnansweredWriteUptime = nil
    }

    /// Flips write mode if `timeoutSeconds` has elapsed without an inbound response.
    public mutating func evaluateTimeout(at uptime: TimeInterval) -> BLEWriteMode? {
        guard canFlip, let start = firstUnansweredWriteUptime else {
            return nil
        }
        guard uptime - start >= timeoutSeconds else {
            return nil
        }
        let flipped: BLEWriteMode = (currentMode == .withoutResponse) ? .withResponse : .withoutResponse
        currentMode = flipped
        firstUnansweredWriteUptime = nil
        flipCount += 1
        return flipped
    }

    /// Resets unanswered timer state (optionally restoring a preferred mode).
    public mutating func reset(to mode: BLEWriteMode? = nil) {
        firstUnansweredWriteUptime = nil
        if let mode {
            currentMode = mode
        }
    }
}
