import Foundation

/// UDP 5013 heartbeat pacer and RTT tracker.
public struct NinebotHeartbeatPacer: Sendable {
    public private(set) var counter: UInt32 = 0
    private var sentTimestamps: [UInt32: TimeInterval] = [:]
    public private(set) var lastRTTMs: Double?
    public private(set) var smoothedRTTMs: Double?
    public private(set) var lastReplyUptime: TimeInterval?
    private var nextSendUptime: TimeInterval = 0

    public init() {}

    public mutating func reset(initialCounter: UInt32 = 0) {
        counter = initialCounter
        sentTimestamps.removeAll()
        lastRTTMs = nil
        smoothedRTTMs = nil
        lastReplyUptime = nil
        nextSendUptime = 0
    }

    public mutating func pollCounterToSend(at now: TimeInterval, interval: TimeInterval = 1.0) -> UInt32? {
        guard now >= nextSendUptime else { return nil }
        nextSendUptime = now + interval
        counter &+= 1
        sentTimestamps[counter] = now
        if sentTimestamps.count > 16 {
            let cutoff = now - 12.0
            sentTimestamps = sentTimestamps.filter { $0.value >= cutoff }
        }
        return counter
    }

    public mutating func recordReply(replyCounter: UInt32, at now: TimeInterval) -> Bool {
        guard counter &- replyCounter < 8 else { return false }
        lastReplyUptime = now
        if let sent = sentTimestamps.removeValue(forKey: replyCounter) {
            let rttMs = max(0.5, (now - sent) * 1_000.0)
            lastRTTMs = rttMs
            if let prev = smoothedRTTMs {
                smoothedRTTMs = prev * 0.7 + rttMs * 0.3
            } else {
                smoothedRTTMs = rttMs
            }
        }
        return true
    }

    public func isDashboardAlive(at now: TimeInterval, timeout: TimeInterval = 4.0) -> Bool {
        guard let lastReplyUptime else { return false }
        return (now - lastReplyUptime) < timeout
    }
}

/// Congestion governor draining the vehicle decoder queue on high RTT or transient socket backpressure.
public struct NinebotCongestionGovernor: Sendable {
    public private(set) var skippedCongestionFrames: Int = 0
    public private(set) var consecutiveTransientDrops: Int = 0
    private var cooldownUntil: TimeInterval = 0
    private var highRTTStreak: Int = 0

    public init() {}

    public mutating func reset() {
        skippedCongestionFrames = 0
        consecutiveTransientDrops = 0
        cooldownUntil = 0
        highRTTStreak = 0
    }

    public func isInCooldown(at now: TimeInterval) -> Bool {
        now < cooldownUntil
    }

    public mutating func observeRTT(_ rttMs: Double, at now: TimeInterval) {
        if rttMs > 180 {
            highRTTStreak += 1
            if highRTTStreak >= 2 {
                cooldownUntil = max(cooldownUntil, now + 0.12)
            }
        } else {
            highRTTStreak = 0
        }
    }

    public mutating func recordTransientSendDrop(at now: TimeInterval) {
        consecutiveTransientDrops += 1
        let backoff = min(0.25, 0.04 * Double(consecutiveTransientDrops))
        cooldownUntil = max(cooldownUntil, now + backoff)
    }

    public mutating func recordFrameSent() {
        consecutiveTransientDrops = 0
    }

    public mutating func shouldSendFrame(at now: TimeInterval) -> Bool {
        if now < cooldownUntil {
            skippedCongestionFrames += 1
            return false
        }
        return true
    }
}
