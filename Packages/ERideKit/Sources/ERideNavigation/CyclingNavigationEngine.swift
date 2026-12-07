import ERideDomain
import Foundation

/// Real-time cycling navigation progression engine with off-route rerouting, dark static map fetching,
/// and generation-scoped async invalidation.
@MainActor
public final class CyclingNavigationEngine: ObservableObject {
    @Published public private(set) var activeRoute: NavigationRoute?
    @Published public private(set) var hudState: NavigationHUDState?
    @Published public private(set) var statusMessage: String = "未开启导航"

    private let client: AmapWebServiceClient
    private let logger: (any RideLoggerProtocol)?
    private let secretStore: (any SecretStoreProtocol)?
    private let uptimeClock: @Sendable () -> TimeInterval

    private var currentStepIndex = 0
    private var offRouteSince: TimeInterval?
    private var lastRerouteUptime: TimeInterval = 0
    private var lastMapFetchUptime: TimeInterval = -1e9
    private var lastMapFetchPoint: NavigationGeoPoint?
    private var cachedDarkMapData: Data?
    private var isFetchingMap = false
    private var isRerouting = false
    private var sessionGeneration: UInt64 = 0

    public init(
        client: AmapWebServiceClient = AmapWebServiceClient(),
        logger: (any RideLoggerProtocol)? = nil,
        secretStore: (any SecretStoreProtocol)? = nil,
        uptimeClock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.client = client
        self.logger = logger
        self.secretStore = secretStore
        self.uptimeClock = uptimeClock
    }

    private func resolveKey(_ explicitKey: String?) -> String? {
        if let explicitKey {
            let trimmed = explicitKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                logger?.registerSecret(trimmed)
                return trimmed
            }
        }
        if let resolved = client.resolveKey(nil) {
            return resolved
        }
        if let secretStore,
           case .loaded(let stored) = secretStore.loadGlobalString(
               scope: AmapWebServiceClient.defaultCredentialScope,
               key: AmapWebServiceClient.defaultCredentialKey
           ) {
            let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                logger?.registerSecret(trimmed)
                return trimmed
            }
        }
        return nil
    }

    public func startNavigation(
        originWGS84: NavigationGeoPoint,
        destination: NavigationPOI,
        mode: NavigationTravelMode,
        simpleMode: Bool,
        key: String? = nil
    ) async throws {
        sessionGeneration &+= 1
        let expectedGen = sessionGeneration
        statusMessage = "正在规划\(mode.displayName)路线…"
        let resolvedKey = resolveKey(key)
        let route = try await client.planRoute(originWGS84: originWGS84, destination: destination, mode: mode, key: resolvedKey)
        guard sessionGeneration == expectedGen else { return }

        activeRoute = route
        currentStepIndex = 0
        offRouteSince = nil
        lastRerouteUptime = 0
        lastMapFetchUptime = -1e9
        lastMapFetchPoint = nil
        cachedDarkMapData = nil
        isFetchingMap = false
        isRerouting = false
        statusMessage = "导航中：\(destination.name)"
        let safeDistMeters = route.totalDistanceMeters.isFinite
            ? Int(max(0.0, min(999_999_999.0, route.totalDistanceMeters)))
            : 0
        logger?.log("高德骑行导航已开始 -> \(destination.name)（\(safeDistMeters)m）", category: "NAV")
        updateLocation(originWGS84, headingDegrees: 0, simpleMode: simpleMode, key: resolvedKey)
    }

    public func stopNavigation() {
        sessionGeneration &+= 1
        activeRoute = nil
        hudState = nil
        currentStepIndex = 0
        offRouteSince = nil
        cachedDarkMapData = nil
        isFetchingMap = false
        isRerouting = false
        statusMessage = "已结束导航"
        logger?.log("骑行导航已结束", category: "NAV")
    }

    public func setSimpleMode(_ simple: Bool) {
        hudState?.simpleMode = simple
        if simple {
            hudState?.darkMapImageData = nil
        } else {
            hudState?.darkMapImageData = cachedDarkMapData
        }
    }

    public func updateLocation(
        _ originWGS84: NavigationGeoPoint,
        headingDegrees: Double,
        simpleMode: Bool,
        key: String? = nil
    ) {
        guard let route = activeRoute, !route.steps.isEmpty else { return }
        let now = uptimeClock()
        let userGCJ = CoordinateTransform.wgs84ToGCJ02(originWGS84)

        let distToDest = userGCJ.distanceMeters(to: route.destination.location)
        if distToDest.isFinite && distToDest < 25 {
            hudState = NavigationHUDState(
                status: .arrived,
                simpleMode: simpleMode,
                destinationName: route.destination.name,
                maneuver: .destination,
                nextRoadName: route.destination.name,
                instruction: "已到达目的地附近",
                distanceToManeuverMeters: 0,
                remainingDistanceMeters: 0,
                remainingDurationSeconds: 0,
                headingDegrees: headingDegrees,
                projectedRoutePoints: [],
                isRerouting: false,
                darkMapImageData: nil
            )
            statusMessage = "已到达：\(route.destination.name)"
            return
        }

        var bestStep = currentStepIndex
        var bestDist = Double.greatestFiniteMagnitude
        let upper = min(route.steps.count - 1, currentStepIndex + 2)
        for sIdx in currentStepIndex...upper {
            for pt in route.steps[sIdx].polyline {
                let d = userGCJ.distanceMeters(to: pt)
                if d.isFinite && d < bestDist {
                    bestDist = d
                    bestStep = sIdx
                }
            }
        }
        currentStepIndex = bestStep

        let resolvedKey = resolveKey(key)
        let hasFiniteLocation = originWGS84.latitude.isFinite
            && originWGS84.longitude.isFinite
            && userGCJ.latitude.isFinite
            && userGCJ.longitude.isFinite
        if hasFiniteLocation && bestDist > 65 {
            if offRouteSince == nil { offRouteSince = now }
            if let since = offRouteSince,
               (now - since) >= 4.0,
               (now - lastRerouteUptime) >= 15.0,
               !isRerouting,
               let activeKey = resolvedKey {
                triggerReroute(from: originWGS84, route: route, simpleMode: simpleMode, key: activeKey)
            }
        } else {
            offRouteSince = nil
        }

        let step = route.steps[currentStepIndex]
        let stepEnd = step.polyline.last ?? route.destination.location
        let rawManeuverDist = userGCJ.distanceMeters(to: stepEnd)
        let distToManeuver = rawManeuverDist.isFinite ? rawManeuverDist : step.distanceMeters

        var remDist = distToManeuver
        var remDur = max(5, distToManeuver / 5.5)
        if currentStepIndex + 1 < route.steps.count {
            for s in route.steps[(currentStepIndex + 1)...] {
                remDist += s.distanceMeters
                remDur += s.durationSeconds
            }
        }

        let nextStep = (currentStepIndex + 1 < route.steps.count) ? route.steps[currentStepIndex + 1] : step
        let projected = projectUpcomingPolyline(userGCJ: userGCJ, headingDegrees: headingDegrees, route: route, startStep: currentStepIndex)

        if !simpleMode, hasFiniteLocation, let activeKey = resolvedKey, !isFetchingMap {
            let movedEnough = lastMapFetchPoint.map { userGCJ.distanceMeters(to: $0) >= 80 } ?? true
            if movedEnough && (now - lastMapFetchUptime >= 8.0) {
                lastMapFetchUptime = now
                lastMapFetchPoint = userGCJ
                isFetchingMap = true
                let expectedGen = sessionGeneration
                Task { [weak self] in
                    guard let self else { return }
                    let imgData = await self.client.fetchDarkStaticMap(centerGCJ02: userGCJ, zoom: 16, key: activeKey)
                    guard self.sessionGeneration == expectedGen else { return }
                    self.cachedDarkMapData = imgData
                    self.hudState?.darkMapImageData = self.hudState?.simpleMode == true ? nil : imgData
                    self.isFetchingMap = false
                }
            }
        }

        hudState = NavigationHUDState(
            status: isRerouting ? .rerouting : .navigating,
            simpleMode: simpleMode,
            destinationName: route.destination.name,
            maneuver: nextStep.maneuver,
            nextRoadName: nextStep.roadName.isEmpty ? step.roadName : nextStep.roadName,
            instruction: step.instruction,
            distanceToManeuverMeters: distToManeuver,
            remainingDistanceMeters: remDist,
            remainingDurationSeconds: remDur,
            headingDegrees: headingDegrees,
            projectedRoutePoints: projected,
            isRerouting: isRerouting,
            darkMapImageData: simpleMode ? nil : cachedDarkMapData
        )
    }

    private func triggerReroute(from originWGS84: NavigationGeoPoint, route: NavigationRoute, simpleMode: Bool, key: String) {
        isRerouting = true
        lastRerouteUptime = uptimeClock()
        statusMessage = "偏航重算中…"
        logger?.log("检测到偏航，自动重新规划路线…", category: "NAV")
        let expectedGen = sessionGeneration
        Task { [weak self] in
            guard let self else { return }
            let newRoute = try? await self.client.planRoute(originWGS84: originWGS84, destination: route.destination, mode: route.travelMode, key: key)
            guard self.sessionGeneration == expectedGen else { return }
            self.isRerouting = false
            if let newRoute {
                self.activeRoute = newRoute
                self.currentStepIndex = 0
                self.offRouteSince = nil
                self.statusMessage = "已重算：\(route.destination.name)"
                self.logger?.log("偏航重算成功", category: "NAV")
                self.updateLocation(originWGS84, headingDegrees: self.hudState?.headingDegrees ?? 0, simpleMode: simpleMode, key: key)
            }
        }
    }

    private func projectUpcomingPolyline(
        userGCJ: NavigationGeoPoint,
        headingDegrees: Double,
        route: NavigationRoute,
        startStep: Int
    ) -> [ProjectedRoutePoint] {
        guard userGCJ.latitude.isFinite,
              userGCJ.longitude.isFinite,
              headingDegrees.isFinite else {
            return []
        }

        let headingRad = headingDegrees * .pi / 180.0
        let metersPerDegLat = 111_320.0
        let metersPerDegLon = 111_320.0 * cos(userGCJ.latitude * .pi / 180.0)
        guard metersPerDegLon.isFinite else { return [] }
        let viewRadiusMeters = 220.0

        var out: [ProjectedRoutePoint] = []
        let endStep = min(route.steps.count - 1, startStep + 3)
        guard startStep >= 0, startStep <= endStep else { return [] }
        for idx in startStep...endStep {
            for pt in route.steps[idx].polyline {
                guard pt.latitude.isFinite, pt.longitude.isFinite else { continue }
                let east = (pt.longitude - userGCJ.longitude) * metersPerDegLon
                let north = (pt.latitude - userGCJ.latitude) * metersPerDegLat
                let forward = north * cos(headingRad) + east * sin(headingRad)
                let right = east * cos(headingRad) - north * sin(headingRad)
                guard forward.isFinite, right.isFinite else { continue }
                if forward < -60 || forward > 350 { continue }
                let nx = max(-1.0, min(1.0, right / viewRadiusMeters))
                let ny = max(-1.0, min(1.0, (forward - 40.0) / viewRadiusMeters))
                guard nx.isFinite, ny.isFinite else { continue }
                out.append(ProjectedRoutePoint(x: nx, y: ny))
                if out.count >= 28 { return out }
            }
        }
        return out
    }
}
