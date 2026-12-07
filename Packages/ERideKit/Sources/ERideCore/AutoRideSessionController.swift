import Foundation
import ERideDomain

/// Five-state anti-false-trigger auto-ride and auto-archive state machine:
/// `idle -> armed -> riding -> powerOffGrace(remainingSec) -> archiveGate -> idle`.
public struct AutoRideSessionController: Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case armed
        case riding
        case powerOffGrace(remainingSec: Int)
        case archiveGate

        public var isActiveSession: Bool {
            switch self {
            case .idle: return false
            case .armed, .riding, .powerOffGrace, .archiveGate: return true
            }
        }
    }

    public enum Action: Equatable, Sendable {
        case ensureRideKeepAlive
        case releaseRideKeepAlive
        case beginArmedPreBuffer
        case commitArmedPreBufferToRide
        case discardArmedPreBufferSilently
        case requestDisplayWake
        case startDisplayProjection
        case stopDisplayProjection
        case archiveTrip(notifyUser: Bool)
        case discardPendingTripSilently
    }

    public struct Input: Equatable, Sendable {
        public var nowUptime: TimeInterval
        public var policy: AutoRidePolicy
        public var hasEligibleHardwarePowerSource: Bool
        public var powerEvidences: [PowerEvidence]
        public var currentSpeedKmh: Double?
        public var currentPowerWatts: Double?
        public var armedDistanceMeters: Double
        public var tripDistanceKm: Double
        public var tripActiveSeconds: TimeInterval

        public var displayReachable: Bool
        public var displayWakeEnabled: Bool
        public var displayWakeActive: Bool
        public var streamRunning: Bool
        public var dashboardConnected: Bool

        public var archiveNotificationEnabled: Bool
        public var demoModeEnabled: Bool
        public var isCalibrating: Bool

        public init(
            nowUptime: TimeInterval,
            policy: AutoRidePolicy = AutoRidePolicy(),
            hasEligibleHardwarePowerSource: Bool = true,
            powerEvidences: [PowerEvidence] = [],
            currentSpeedKmh: Double? = nil,
            currentPowerWatts: Double? = nil,
            armedDistanceMeters: Double = 0,
            tripDistanceKm: Double = 0,
            tripActiveSeconds: TimeInterval = 0,
            displayReachable: Bool = false,
            displayWakeEnabled: Bool = false,
            displayWakeActive: Bool = false,
            streamRunning: Bool = false,
            dashboardConnected: Bool = false,
            archiveNotificationEnabled: Bool = true,
            demoModeEnabled: Bool = false,
            isCalibrating: Bool = false
        ) {
            self.nowUptime = nowUptime
            self.policy = policy
            self.hasEligibleHardwarePowerSource = hasEligibleHardwarePowerSource
            self.powerEvidences = powerEvidences
            self.currentSpeedKmh = currentSpeedKmh
            self.currentPowerWatts = currentPowerWatts
            self.armedDistanceMeters = armedDistanceMeters
            self.tripDistanceKm = tripDistanceKm
            self.tripActiveSeconds = tripActiveSeconds
            self.displayReachable = displayReachable
            self.displayWakeEnabled = displayWakeEnabled
            self.displayWakeActive = displayWakeActive
            self.streamRunning = streamRunning
            self.dashboardConnected = dashboardConnected
            self.archiveNotificationEnabled = archiveNotificationEnabled
            self.demoModeEnabled = demoModeEnabled
            self.isCalibrating = isCalibrating
        }
    }

    public static let wakeInitialDelay: TimeInterval = 2.0
    public static let wakeRetryInterval: TimeInterval = 4.0
    public static let maxWakeAttemptsPerCycle: Int = 5
    public static let autoStartRetryInterval: TimeInterval = 3.0
    public static let explicitRebootResetThreshold: TimeInterval = 3.0

    public private(set) var phase: Phase = .idle
    public private(set) var manualRideActive: Bool = false
    public private(set) var manualProjectionSuppressed: Bool = false
    public private(set) var archiveCancelledUntilNextPowerOn: Bool = false
    public private(set) var archiveGateEvaluationsCount: Int = 0
    public var stepArchiveGateSeparately: Bool = false

    private var sessionEnteredAt: TimeInterval = -1000
    private var armedPowerOffSince: TimeInterval?
    private var promotionSpeedAboveSince: TimeInterval?
    private var promotionPowerAboveSince: TimeInterval?
    private var powerOffDebounceSince: TimeInterval?
    private var graceStartedAt: TimeInterval?
    private var explicitPowerOffSince: TimeInterval?
    private var lastWakeRequestAt: TimeInterval = -1000
    private var wakeAttemptsInCycle: Int = 0
    private var lastAutoStartAttemptAt: TimeInterval = -1000

    public init(stepArchiveGateSeparately: Bool = false) {
        self.stepArchiveGateSeparately = stepArchiveGateSeparately
    }

    /// Controls whether GPS fallback speed and trip integration are permitted.
    /// Immediately returns `false` in `.idle`, `.powerOffGrace`, and `.archiveGate` to prevent walking GPS pollution.
    public func shouldAllowGPSFallbackAndTrip(
        autoRideEnabled: Bool,
        hasEligibleHardwarePowerSource: Bool = true,
        demoModeEnabled: Bool,
        isCalibrating: Bool
    ) -> Bool {
        if manualRideActive || !autoRideEnabled || !hasEligibleHardwarePowerSource || demoModeEnabled || isCalibrating {
            return true
        }
        switch phase {
        case .armed, .riding:
            return true
        case .idle, .powerOffGrace, .archiveGate:
            return false
        }
    }

    public var statusBannerText: String {
        if manualRideActive {
            return "手动骑行记录中"
        }
        switch phase {
        case .idle:
            return ""
        case .armed:
            return manualProjectionSuppressed
                ? "车辆已通电 · 等待起步确认"
                : "车辆已通电 · 准备投屏与起步确认中…"
        case .riding:
            return ""
        case .powerOffGrace(let sec):
            return "已检测到熄火/离车 · \(sec) 秒后自动归档行程"
        case .archiveGate:
            return "正在校验行程归档条件…"
        }
    }

    public static func passesArchiveGate(
        distanceKm: Double,
        activeSeconds: TimeInterval,
        policy: AutoRidePolicy
    ) -> Bool {
        let safeDist = distanceKm.isFinite ? max(0, distanceKm) : 0
        let safeActive = activeSeconds.isFinite ? max(0, activeSeconds) : 0
        return safeDist >= policy.archiveMinDistanceKm || safeActive >= policy.archiveMinActiveSeconds
    }

    // MARK: - Explicit User / Hardware Events

    public mutating func noteManualProjectionStopped() {
        if phase.isActiveSession || manualRideActive {
            manualProjectionSuppressed = true
        }
    }

    public mutating func noteManualProjectionStarted() {
        manualProjectionSuppressed = false
    }

    /// Explicit user action to start a manual ride (works from any phase, including phone-only manual mode).
    public mutating func triggerManualRideStart(nowUptime: TimeInterval) -> [Action] {
        manualRideActive = true
        archiveCancelledUntilNextPowerOn = false
        graceStartedAt = nil
        powerOffDebounceSince = nil

        switch phase {
        case .idle:
            sessionEnteredAt = nowUptime.isFinite ? nowUptime : sessionEnteredAt
            phase = .riding
            return [.ensureRideKeepAlive]
        case .armed:
            phase = .riding
            return [.commitArmedPreBufferToRide]
        case .riding:
            return []
        case .powerOffGrace, .archiveGate:
            phase = .riding
            return []
        }
    }

    /// Explicit user action to end a manual or active ride, immediately passing through `archiveGate`.
    public mutating func triggerManualRideStop(
        distanceKm: Double,
        activeSeconds: TimeInterval,
        policy: AutoRidePolicy,
        archiveNotificationEnabled: Bool = true
    ) -> [Action] {
        manualRideActive = false
        guard phase.isActiveSession else {
            return []
        }
        if phase == .armed {
            return abortArmedToIdle()
        }
        phase = .archiveGate
        return resolveArchiveGateToIdle(
            distanceKm: distanceKm,
            activeSeconds: activeSeconds,
            policy: policy,
            shouldArchive: true,
            archiveNotificationEnabled: archiveNotificationEnabled,
            includeStopProjection: true
        )
    }

    /// User taps "Archive Now" during `powerOffGrace`.
    public mutating func triggerArchiveNow(
        distanceKm: Double = 1.0,
        activeSeconds: TimeInterval = 60.0,
        policy: AutoRidePolicy = AutoRidePolicy(),
        archiveNotificationEnabled: Bool = true
    ) -> [Action] {
        guard phase.isActiveSession else { return [] }
        manualRideActive = false
        if phase == .armed {
            return abortArmedToIdle()
        }
        phase = .archiveGate
        return resolveArchiveGateToIdle(
            distanceKm: distanceKm,
            activeSeconds: activeSeconds,
            policy: policy,
            shouldArchive: true,
            archiveNotificationEnabled: archiveNotificationEnabled,
            includeStopProjection: true
        )
    }

    /// User taps "Cancel / Hold" during `powerOffGrace`.
    public mutating func cancelPendingArchive() {
        guard case .powerOffGrace = phase else { return }
        graceStartedAt = nil
        powerOffDebounceSince = nil
        archiveCancelledUntilNextPowerOn = true
        phase = .riding
    }

    // MARK: - Periodic Evaluation

    public mutating func evaluate(_ input: Input) -> [Action] {
        guard input.nowUptime.isFinite else { return [] }
        // Manual-mode fallback when auto-ride is disabled, in demo mode, or no eligible hardware trigger exists
        guard input.policy.enabled,
              !input.demoModeEnabled,
              input.hasEligibleHardwarePowerSource else {
            if !manualRideActive && phase != .idle {
                switch phase {
                case .idle:
                    return []
                case .armed:
                    return abortArmedToIdle()
                case .riding, .powerOffGrace, .archiveGate:
                    let includeStopProjection: Bool
                    if case .archiveGate = phase {
                        includeStopProjection = false
                    } else {
                        includeStopProjection = true
                    }
                    return resolveArchiveGateToIdle(
                        distanceKm: input.tripDistanceKm,
                        activeSeconds: input.tripActiveSeconds,
                        policy: input.policy,
                        shouldArchive: input.policy.autoArchiveOnPowerOff,
                        archiveNotificationEnabled: input.archiveNotificationEnabled,
                        includeStopProjection: includeStopProjection
                    )
                }
            }
            return []
        }

        let powerSummary = evaluatePowerEvidence(input)
        let eligiblePowerOn = powerSummary.eligiblePowerOn

        if powerSummary.hasExplicitIgnitionOff {
            if explicitPowerOffSince == nil {
                explicitPowerOffSince = input.nowUptime
            }
        }

        var actions: [Action] = []

        switch phase {
        case .idle:
            if eligiblePowerOn {
                sessionEnteredAt = input.nowUptime
                armedPowerOffSince = nil
                promotionSpeedAboveSince = nil
                promotionPowerAboveSince = nil
                powerOffDebounceSince = nil
                graceStartedAt = nil
                explicitPowerOffSince = nil
                manualProjectionSuppressed = false
                archiveCancelledUntilNextPowerOn = false
                wakeAttemptsInCycle = 0
                lastWakeRequestAt = -1000
                lastAutoStartAttemptAt = -1000

                phase = .armed
                actions.append(.ensureRideKeepAlive)
                actions.append(.beginArmedPreBuffer)
                appendProjectionWakeOrStartActions(input: input, into: &actions)
            }

        case .armed:
            if !eligiblePowerOn {
                let debounce = powerSummary.hasExplicitOff
                    ? 0.0
                    : min(1.5, input.policy.powerOffDebounceSeconds)
                let since = armedPowerOffSince ?? input.nowUptime
                armedPowerOffSince = since
                if (input.nowUptime - since) >= debounce {
                    return abortArmedToIdle()
                }
            } else {
                armedPowerOffSince = nil
                explicitPowerOffSince = nil

                if shouldPromoteArmedToRiding(input: input) {
                    phase = .riding
                    actions.append(.commitArmedPreBufferToRide)
                }
                appendProjectionWakeOrStartActions(input: input, into: &actions)
            }

        case .riding:
            if eligiblePowerOn {
                if let offSince = explicitPowerOffSince,
                   input.nowUptime - offSince >= Self.explicitRebootResetThreshold {
                    sessionEnteredAt = input.nowUptime
                    manualProjectionSuppressed = false
                    wakeAttemptsInCycle = 0
                    lastWakeRequestAt = -1000
                }
                explicitPowerOffSince = nil
                powerOffDebounceSince = nil
                archiveCancelledUntilNextPowerOn = false

                appendProjectionWakeOrStartActions(input: input, into: &actions)
            } else if manualRideActive {
                powerOffDebounceSince = nil
            } else if !archiveCancelledUntilNextPowerOn {
                let safeSpeed = input.currentSpeedKmh.flatMap { $0.isFinite ? $0 : nil } ?? 0
                let safePower = input.currentPowerWatts.flatMap { $0.isFinite ? abs($0) : nil } ?? 0
                let speedVeto = safeSpeed >= input.policy.motionVetoSpeedKmh
                let powerVeto = safePower >= input.policy.motionVetoPowerWatts
                if speedVeto || powerVeto {
                    powerOffDebounceSince = nil
                } else {
                    let since = powerOffDebounceSince ?? input.nowUptime
                    powerOffDebounceSince = since
                    if (input.nowUptime - since) >= input.policy.powerOffDebounceSeconds {
                        enterPowerOffGrace(input: input, into: &actions)
                    }
                }
            }

        case .powerOffGrace:
            if eligiblePowerOn {
                let hadRealPowerOff = explicitPowerOffSince.map {
                    input.nowUptime - $0 >= Self.explicitRebootResetThreshold
                } ?? false
                graceStartedAt = nil
                powerOffDebounceSince = nil
                explicitPowerOffSince = nil
                if hadRealPowerOff {
                    sessionEnteredAt = input.nowUptime
                    manualProjectionSuppressed = false
                    wakeAttemptsInCycle = 0
                    lastWakeRequestAt = -1000
                }
                phase = .riding
                appendProjectionWakeOrStartActions(input: input, into: &actions)
            } else {
                let clampedGrace = max(10, min(300, input.policy.gracePeriodSeconds))
                let started = graceStartedAt ?? input.nowUptime
                graceStartedAt = started
                let elapsed = max(0, input.nowUptime - started)
                let remaining = max(0, Int(ceil(Double(clampedGrace) - elapsed)))

                if elapsed >= Double(clampedGrace) {
                    phase = .archiveGate
                    if stepArchiveGateSeparately {
                        actions.append(.stopDisplayProjection)
                    } else {
                        actions.append(contentsOf: resolveArchiveGateToIdle(
                            distanceKm: input.tripDistanceKm,
                            activeSeconds: input.tripActiveSeconds,
                            policy: input.policy,
                            shouldArchive: input.policy.autoArchiveOnPowerOff,
                            archiveNotificationEnabled: input.archiveNotificationEnabled,
                            includeStopProjection: true
                        ))
                    }
                } else {
                    phase = .powerOffGrace(remainingSec: remaining)
                }
            }

        case .archiveGate:
            actions.append(contentsOf: resolveArchiveGateToIdle(
                distanceKm: input.tripDistanceKm,
                activeSeconds: input.tripActiveSeconds,
                policy: input.policy,
                shouldArchive: input.policy.autoArchiveOnPowerOff,
                archiveNotificationEnabled: input.archiveNotificationEnabled,
                includeStopProjection: false
            ))
        }

        return actions
    }

    // MARK: - Helpers

    private struct PowerEvidenceSummary {
        let eligiblePowerOn: Bool
        let hasExplicitIgnitionOff: Bool
        let hasExplicitOff: Bool
    }

    private func evaluatePowerEvidence(_ input: Input) -> PowerEvidenceSummary {
        var hasIgnitionOn = false
        var hasIgnitionOff = false
        var hasMotionOn = false
        var hasMotionOff = false
        var hasDisplayOn = input.policy.allowDisplayLinkPowerEvidence && input.dashboardConnected

        for ev in input.powerEvidences {
            switch ev.tier {
            case .ignitionSwitched:
                if ev.state == .on { hasIgnitionOn = true }
                else if ev.state == .off { hasIgnitionOff = true }
            case .motionDerived:
                guard input.policy.allowMotionDerivedPowerEvidence else { continue }
                if ev.state == .on { hasMotionOn = true }
                else if ev.state == .off { hasMotionOff = true }
            case .displayLink:
                guard input.policy.allowDisplayLinkPowerEvidence else { continue }
                if ev.state == .on { hasDisplayOn = true }
            case .ineligible, .unknown:
                continue
            }
        }

        let explicitIgnitionOff = hasIgnitionOff && !hasIgnitionOn
        let explicitOff = explicitIgnitionOff || (hasMotionOff && !hasMotionOn && !hasIgnitionOn && !hasDisplayOn)
        let eligibleOn = (hasIgnitionOn || hasMotionOn || hasDisplayOn) && !explicitIgnitionOff
        return PowerEvidenceSummary(
            eligiblePowerOn: eligibleOn,
            hasExplicitIgnitionOff: explicitIgnitionOff,
            hasExplicitOff: explicitOff
        )
    }

    private mutating func shouldPromoteArmedToRiding(input: Input) -> Bool {
        if input.armedDistanceMeters.isFinite && input.armedDistanceMeters >= input.policy.promotionMinDistanceMeters {
            return true
        }

        let speed = input.currentSpeedKmh ?? 0
        if speed.isFinite && speed >= input.policy.promotionMinSpeedKmh {
            let since = promotionSpeedAboveSince ?? input.nowUptime
            promotionSpeedAboveSince = since
            if (input.nowUptime - since) >= input.policy.promotionSpeedDurationSec {
                return true
            }
        } else {
            promotionSpeedAboveSince = nil
        }

        let power = abs(input.currentPowerWatts ?? 0)
        if power.isFinite && power >= input.policy.promotionMinPowerWatts {
            let since = promotionPowerAboveSince ?? input.nowUptime
            promotionPowerAboveSince = since
            if (input.nowUptime - since) >= input.policy.promotionPowerDurationSec {
                return true
            }
        } else {
            promotionPowerAboveSince = nil
        }

        return false
    }

    private mutating func appendProjectionWakeOrStartActions(
        input: Input,
        into actions: inout [Action]
    ) {
        guard input.policy.autoStartProjectionOnPowerOn,
              !manualProjectionSuppressed else {
            return
        }

        if input.displayWakeEnabled && !input.displayWakeActive && !input.displayReachable {
            let bootDelaySatisfied = (input.nowUptime - sessionEnteredAt) >= Self.wakeInitialDelay
            if bootDelaySatisfied,
               wakeAttemptsInCycle < Self.maxWakeAttemptsPerCycle,
               (input.nowUptime - lastWakeRequestAt) >= Self.wakeRetryInterval {
                lastWakeRequestAt = input.nowUptime
                wakeAttemptsInCycle += 1
                actions.append(.requestDisplayWake)
            }
        }

        if input.displayReachable && !input.streamRunning {
            if (input.nowUptime - lastAutoStartAttemptAt) >= Self.autoStartRetryInterval {
                lastAutoStartAttemptAt = input.nowUptime
                actions.append(.startDisplayProjection)
            }
        }
    }

    private mutating func enterPowerOffGrace(input: Input, into actions: inout [Action]) {
        let clampedGrace = max(10, min(300, input.policy.gracePeriodSeconds))
        graceStartedAt = input.nowUptime
        powerOffDebounceSince = nil
        phase = .powerOffGrace(remainingSec: clampedGrace)
        let safeDist = input.tripDistanceKm.isFinite ? input.tripDistanceKm : 0
        let safeActive = input.tripActiveSeconds.isFinite ? input.tripActiveSeconds : 0
        if !input.policy.autoArchiveOnPowerOff && !input.streamRunning && safeDist < 0.001 && safeActive < 1.0 {
            phase = .archiveGate
            actions.append(contentsOf: resolveArchiveGateToIdle(
                distanceKm: input.tripDistanceKm,
                activeSeconds: input.tripActiveSeconds,
                policy: input.policy,
                shouldArchive: false,
                archiveNotificationEnabled: input.archiveNotificationEnabled,
                includeStopProjection: true
            ))
        }
    }

    private mutating func abortArmedToIdle() -> [Action] {
        resetInternalState()
        phase = .idle
        return [.discardArmedPreBufferSilently, .stopDisplayProjection, .releaseRideKeepAlive]
    }

    private mutating func resolveArchiveGateToIdle(
        distanceKm: Double,
        activeSeconds: TimeInterval,
        policy: AutoRidePolicy,
        shouldArchive: Bool,
        archiveNotificationEnabled: Bool,
        includeStopProjection: Bool
    ) -> [Action] {
        archiveGateEvaluationsCount += 1
        let passes = shouldArchive && Self.passesArchiveGate(
            distanceKm: distanceKm,
            activeSeconds: activeSeconds,
            policy: policy
        )
        resetInternalState()
        phase = .idle

        var actions: [Action] = []
        if includeStopProjection {
            actions.append(.stopDisplayProjection)
        }
        if passes {
            actions.append(.archiveTrip(notifyUser: archiveNotificationEnabled))
        } else {
            actions.append(.discardPendingTripSilently)
        }
        actions.append(.releaseRideKeepAlive)
        return actions
    }

    private mutating func resetInternalState() {
        armedPowerOffSince = nil
        promotionSpeedAboveSince = nil
        promotionPowerAboveSince = nil
        powerOffDebounceSince = nil
        graceStartedAt = nil
        explicitPowerOffSince = nil
        manualProjectionSuppressed = false
        archiveCancelledUntilNextPowerOn = false
        wakeAttemptsInCycle = 0
    }
}
