import Foundation
import ERideDomain

/// Trigger source requesting an onboard display wake command.
public enum DisplayWakeTriggerReason: String, Sendable {
    case autoRidePowerOn
    case streamStart
    case streamRecovery
    case manualUser
}

/// Single controlled wake entry replacing scattered display wake call sites.
/// Enforces generation lock (`sessionEpoch`), 2s boot animation delay, 4s cooldown deduplication, and attempt cap.
public final class DisplayWakeCoordinator: @unchecked Sendable {
    public let bootAnimationDelaySeconds: TimeInterval
    public let cooldownSeconds: TimeInterval
    public let maxAttemptsPerCycle: Int

    private let lock = NSLock()
    private var _sessionEpoch: UInt64 = 0
    private var powerSessionStartedUptime: TimeInterval?
    private var lastWakeSentUptime: TimeInterval?
    private var _attemptsInCycle: Int = 0
    private var _isSuppressedForCycle: Bool = false

    public var sessionEpoch: UInt64 {
        lock.withLock { _sessionEpoch }
    }

    public var attemptsInCycle: Int {
        lock.withLock { _attemptsInCycle }
    }

    public var isSuppressedForCycle: Bool {
        lock.withLock { _isSuppressedForCycle }
    }

    public init(
        bootAnimationDelaySeconds: TimeInterval = 2.0,
        cooldownSeconds: TimeInterval = 4.0,
        maxAttemptsPerCycle: Int = 5
    ) {
        self.bootAnimationDelaySeconds = max(0, bootAnimationDelaySeconds)
        self.cooldownSeconds = max(0, cooldownSeconds)
        self.maxAttemptsPerCycle = max(1, maxAttemptsPerCycle)
    }

    public func beginPowerSession(at uptime: TimeInterval) {
        guard uptime.isFinite else { return }
        lock.withLock {
            _sessionEpoch &+= 1
            powerSessionStartedUptime = uptime
            lastWakeSentUptime = nil
            _attemptsInCycle = 0
            _isSuppressedForCycle = false
        }
    }

    public func endPowerSession() {
        lock.withLock {
            _sessionEpoch &+= 1
            powerSessionStartedUptime = nil
            lastWakeSentUptime = nil
            _attemptsInCycle = 0
            _isSuppressedForCycle = false
        }
    }

    public func noteVehicleExitedDisplay() {
        lock.withLock {
            _isSuppressedForCycle = true
            _sessionEpoch &+= 1
        }
    }

    public func noteManualProjectionStopped() {
        lock.withLock {
            _isSuppressedForCycle = true
            _sessionEpoch &+= 1
        }
    }

    public func noteManualProjectionStarted() {
        lock.withLock {
            _isSuppressedForCycle = false
        }
    }

    @discardableResult
    public func requestWakeIfEligible(
        capability: (any DisplayWakeCapability)?,
        modeID: String?,
        reason: DisplayWakeTriggerReason,
        nowUptime: TimeInterval,
        forceIfAuthenticated: Bool = false
    ) -> Bool {
        guard let capability, nowUptime.isFinite else { return false }

        let isEnabled = capability.isDisplayWakeEnabled || forceIfAuthenticated
        guard isEnabled else { return false }
        guard !capability.displayWakeState.isActive else { return false }

        let shouldSend: Bool = lock.withLock {
            if reason != .manualUser && _isSuppressedForCycle {
                return false
            }
            if reason == .manualUser {
                _isSuppressedForCycle = false
            }
            if reason == .autoRidePowerOn {
                guard let sessionStart = powerSessionStartedUptime,
                      (nowUptime - sessionStart) >= bootAnimationDelaySeconds,
                      _attemptsInCycle < maxAttemptsPerCycle else {
                    return false
                }
            }
            let bypassCooldown = (reason == .manualUser && forceIfAuthenticated)
            if !bypassCooldown,
               let lastWake = lastWakeSentUptime,
               (nowUptime - lastWake) < cooldownSeconds {
                return false
            }
            lastWakeSentUptime = nowUptime
            if reason == .autoRidePowerOn {
                _attemptsInCycle += 1
            }
            return true
        }

        guard shouldSend else { return false }
        capability.requestDisplayWake(modeID: modeID, forceIfAuthenticated: forceIfAuthenticated)
        return true
    }

    public func requestSleep(capability: (any DisplayWakeCapability)?) {
        lock.withLock {
            _sessionEpoch &+= 1
        }
        capability?.requestDisplaySleep()
    }
}
