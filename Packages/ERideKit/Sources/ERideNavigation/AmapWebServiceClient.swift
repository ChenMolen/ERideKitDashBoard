import CoreGraphics
import CoreImage
import ERideDomain
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Amap Web Service REST client with dependency-injected transport, logger, and secret store.
public final class AmapWebServiceClient: @unchecked Sendable {
    public enum AmapError: LocalizedError, Equatable, Sendable {
        case missingKey
        case invalidURL
        case apiError(info: String, infocode: String)
        case noRouteFound
        case decodeFailed

        public var errorDescription: String? {
            switch self {
            case .missingKey:
                return "请先配置高德「Web服务」Key"
            case .invalidURL:
                return "请求地址构造失败"
            case .apiError(let info, let code):
                if code == "10009" {
                    return "Key 平台不匹配（错误 10009）：请务必在高德控制台选择「Web服务」，不要选 iOS/Web端(JS API)"
                }
                return "高德服务返回错误：\(info) (\(code))"
            case .noRouteFound:
                return "未规划出有效骑行路线"
            case .decodeFailed:
                return "高德返回数据解析失败"
            }
        }
    }

    public static let defaultCredentialScope = "amap"
    public static let defaultCredentialKey = "web_service_key"

    public typealias DataTransport = @Sendable (URL) async throws -> (Data, URLResponse)

    private let transport: DataTransport
    private let logger: (any RideLoggerProtocol)?
    private let secretStore: (any SecretStoreProtocol)?
    public let credentialScope: String
    public let credentialKey: String
    private let ciContext = CIContext(options: nil)
    private let ciLock = NSLock()

    public init(
        session: URLSession? = nil,
        transport: DataTransport? = nil,
        logger: (any RideLoggerProtocol)? = nil,
        secretStore: (any SecretStoreProtocol)? = nil,
        credentialScope: String = AmapWebServiceClient.defaultCredentialScope,
        credentialKey: String = AmapWebServiceClient.defaultCredentialKey
    ) {
        if let transport {
            self.transport = transport
        } else {
            let activeSession: URLSession
            if let session {
                activeSession = session
            } else {
                let cfg = URLSessionConfiguration.default
                cfg.timeoutIntervalForRequest = 10
                cfg.timeoutIntervalForResource = 15
                cfg.allowsCellularAccess = true
                cfg.waitsForConnectivity = false
                activeSession = URLSession(configuration: cfg)
            }
            self.transport = { url in
                try await activeSession.data(from: url)
            }
        }
        self.logger = logger
        self.secretStore = secretStore
        self.credentialScope = credentialScope
        self.credentialKey = credentialKey
    }

    // MARK: - Key Management

    /// Resolves an explicit API key or falls back to the injected `SecretStoreProtocol`.
    public func resolveKey(_ explicitKey: String? = nil) -> String? {
        if let explicitKey {
            let trimmed = explicitKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                logger?.registerSecret(trimmed)
                return trimmed
            }
        }
        guard let secretStore else { return nil }
        switch secretStore.loadGlobalString(scope: credentialScope, key: credentialKey) {
        case .loaded(let saved):
            let trimmed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            logger?.registerSecret(trimmed)
            return trimmed
        case .corrupted(let reason):
            logger?.log("高德 Key 读取损坏：\(reason)", category: "NAV")
            return nil
        case .notConfigured:
            return nil
        }
    }

    public func loadSavedKeyResult() -> CredentialLoadResult<String> {
        guard let secretStore else { return .notConfigured }
        let result = secretStore.loadGlobalString(scope: credentialScope, key: credentialKey)
        if case .loaded(let value) = result {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return .notConfigured }
            logger?.registerSecret(trimmed)
            return .loaded(trimmed)
        }
        return result
    }

    public func saveAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try clearAPIKey()
            return
        }
        logger?.registerSecret(trimmed)
        try secretStore?.saveGlobalString(trimmed, scope: credentialScope, key: credentialKey)
    }

    public func clearAPIKey() throws {
        try secretStore?.deleteGlobalSecret(scope: credentialScope, key: credentialKey)
    }

    // MARK: - Network Requests

    /// Generic GET request to Amap REST endpoints for reuse by weather/regeo services.
    public func getRawData(path: String, params: [(String, String)]) async throws -> Data {
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard var comps = URLComponents(string: "https://restapi.amap.com\(normalizedPath)") else {
            throw AmapError.invalidURL
        }
        comps.queryItems = params.map { URLQueryItem(name: $0.0, value: $0.1) }
        if let key = params.first(where: { $0.0 == "key" })?.1, !key.isEmpty {
            logger?.registerSecret(key)
        }
        guard let url = comps.url else { throw AmapError.invalidURL }
        let (data, resp) = try await transport(url)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw AmapError.apiError(info: "HTTP \(http.statusCode)", infocode: "\(http.statusCode)")
        }
        return data
    }

    public func validateKey(_ key: String? = nil) async throws -> String {
        guard let trimmed = resolveKey(key) else { throw AmapError.missingKey }
        guard var comps = URLComponents(string: "https://restapi.amap.com/v3/assistant/inputtips") else {
            throw AmapError.invalidURL
        }
        comps.queryItems = [
            URLQueryItem(name: "key", value: trimmed),
            URLQueryItem(name: "keywords", value: "天安门"),
            URLQueryItem(name: "datatype", value: "poi")
        ]
        guard let url = comps.url else { throw AmapError.invalidURL }
        let (data, resp) = try await transport(url)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw AmapError.apiError(info: "HTTP \(http.statusCode)", infocode: "\(http.statusCode)")
        }
        let root = try parseJSONObject(data)
        try assertStatusOK(root)
        return "高德 Web 服务 Key 校验通过"
    }

    public func searchPOI(query: String, around location: NavigationGeoPoint?, key: String? = nil) async throws -> [NavigationPOI] {
        guard let trimmedKey = resolveKey(key) else { throw AmapError.missingKey }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }

        guard var comps = URLComponents(string: "https://restapi.amap.com/v3/assistant/inputtips") else {
            throw AmapError.invalidURL
        }
        var items = [
            URLQueryItem(name: "key", value: trimmedKey),
            URLQueryItem(name: "keywords", value: trimmedQuery),
            URLQueryItem(name: "datatype", value: "poi")
        ]
        if let loc = location, loc.latitude.isFinite, loc.longitude.isFinite {
            let gcj = CoordinateTransform.wgs84ToGCJ02(loc)
            items.append(URLQueryItem(name: "location", value: String(format: "%.6f,%.6f", gcj.longitude, gcj.latitude)))
        }
        comps.queryItems = items
        guard let url = comps.url else { throw AmapError.invalidURL }

        let (data, resp) = try await transport(url)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw AmapError.apiError(info: "HTTP \(http.statusCode)", infocode: "\(http.statusCode)")
        }
        return try Self.parseInputTipsJSON(data, originWGS84: location)
    }

    public func planRoute(
        originWGS84: NavigationGeoPoint,
        destination: NavigationPOI,
        mode: NavigationTravelMode,
        key: String? = nil
    ) async throws -> NavigationRoute {
        guard let trimmedKey = resolveKey(key) else { throw AmapError.missingKey }
        guard originWGS84.latitude.isFinite, originWGS84.longitude.isFinite,
              destination.location.latitude.isFinite, destination.location.longitude.isFinite else {
            throw AmapError.invalidURL
        }

        let originGCJ = CoordinateTransform.wgs84ToGCJ02(originWGS84)
        let originStr = String(format: "%.6f,%.6f", originGCJ.longitude, originGCJ.latitude)
        let destStr = String(format: "%.6f,%.6f", destination.location.longitude, destination.location.latitude)

        let endpoint = mode == .ebike
            ? "https://restapi.amap.com/v5/direction/electrobike"
            : "https://restapi.amap.com/v5/direction/bicycling"
        guard var comps = URLComponents(string: endpoint) else {
            throw AmapError.invalidURL
        }
        comps.queryItems = [
            URLQueryItem(name: "key", value: trimmedKey),
            URLQueryItem(name: "origin", value: originStr),
            URLQueryItem(name: "destination", value: destStr),
            URLQueryItem(name: "show_fields", value: "polyline,cost")
        ]
        guard let url = comps.url else { throw AmapError.invalidURL }

        let (data, resp) = try await transport(url)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw AmapError.apiError(info: "HTTP \(http.statusCode)", infocode: "\(http.statusCode)")
        }
        return try Self.parseRouteV5JSON(data, destination: destination, mode: mode)
    }

    public func fetchDarkStaticMap(centerGCJ02: NavigationGeoPoint, zoom: Int = 16, key: String? = nil) async -> Data? {
        guard let trimmedKey = resolveKey(key),
              centerGCJ02.latitude.isFinite,
              centerGCJ02.longitude.isFinite else {
            return nil
        }

        guard var comps = URLComponents(string: "https://restapi.amap.com/v3/staticmap") else {
            return nil
        }
        comps.queryItems = [
            URLQueryItem(name: "key", value: trimmedKey),
            URLQueryItem(name: "location", value: String(format: "%.6f,%.6f", centerGCJ02.longitude, centerGCJ02.latitude)),
            URLQueryItem(name: "zoom", value: "\(zoom)"),
            URLQueryItem(name: "size", value: "260*220"),
            URLQueryItem(name: "scale", value: "1")
        ]
        guard let url = comps.url else { return nil }
        do {
            let (data, resp) = try await transport(url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 1024 else { return nil }
            return processDarkMapTile(data)
        } catch {
            return nil
        }
    }

    /// Converts a light map tile into a dark-mode low-saturation blue-tinted JPEG using local CoreImage + ImageIO.
    public func processDarkMapTile(_ rawImageData: Data) -> Data? {
        guard let input = CIImage(data: rawImageData),
              !input.extent.isEmpty,
              !input.extent.isInfinite else {
            return nil
        }
        let inverted = input.applyingFilter("CIColorInvert")
        let adjusted = inverted.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0.35,
            kCIInputBrightnessKey: -0.18,
            kCIInputContrastKey: 1.28
        ])
        let tinted = adjusted.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0.45, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0.72, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1.05, w: 0)
        ])
        let cgImg: CGImage? = ciLock.withLock {
            ciContext.createCGImage(tinted, from: input.extent)
        }
        guard let cgImg else { return nil }
        return Self.encodeJPEG(cgImg, quality: 0.72)
    }

    public static func encodeJPEG(_ image: CGImage, quality: CGFloat = 0.72) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, image, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Pure JSON Parsers

    private func parseJSONObject(_ data: Data) throws -> [String: Any] {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AmapError.decodeFailed
        }
        return obj
    }

    private func assertStatusOK(_ root: [String: Any]) throws {
        try Self.assertStatusOKStatic(root)
    }

    private static func assertStatusOKStatic(_ root: [String: Any]) throws {
        let status = "\(root["status"] ?? "0")"
        if status != "1" {
            let info = "\(root["info"] ?? "UNKNOWN")"
            let code = "\(root["infocode"] ?? "")"
            throw AmapError.apiError(info: info, infocode: code)
        }
    }

    public static func parseInputTipsJSON(_ data: Data, originWGS84: NavigationGeoPoint?) throws -> [NavigationPOI] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AmapError.decodeFailed
        }
        try assertStatusOKStatic(root)
        guard let tips = root["tips"] as? [[String: Any]] else { return [] }
        let originGCJ = originWGS84.map(CoordinateTransform.wgs84ToGCJ02)

        var results: [NavigationPOI] = []
        for tip in tips {
            guard let name = tip["name"] as? String, !name.isEmpty,
                  let locStr = tip["location"] as? String,
                  let pt = parseLngLat(locStr) else { continue }
            let id = (tip["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
            let address = (tip["address"] as? String) ?? (tip["district"] as? String) ?? ""
            let dist = originGCJ?.distanceMeters(to: pt)
            results.append(NavigationPOI(id: id, name: name, address: address, location: pt, distanceMeters: dist))
        }
        return results
    }

    public static func parseRouteV5JSON(_ data: Data, destination: NavigationPOI, mode: NavigationTravelMode) throws -> NavigationRoute {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AmapError.decodeFailed
        }
        try assertStatusOKStatic(root)
        guard let routeObj = root["route"] as? [String: Any],
              let paths = routeObj["paths"] as? [[String: Any]],
              let first = paths.first,
              let rawSteps = first["steps"] as? [[String: Any]],
              !rawSteps.isEmpty else {
            throw AmapError.noRouteFound
        }

        let totalDist = Double("\(first["distance"] ?? "0")") ?? 0
        let costObj = first["cost"] as? [String: Any]
        let totalDur = Double("\(costObj?["duration"] ?? first["duration"] ?? "0")") ?? max(60, totalDist / 5.5)

        var steps: [NavigationRouteStep] = []
        for s in rawSteps {
            let instruction = (s["instruction"] as? String) ?? ""
            let road = (s["road_name"] as? String) ?? (s["road"] as? String) ?? ""
            let action = (s["action"] as? String) ?? ""
            let dist = Double("\(s["step_distance"] ?? s["distance"] ?? "0")") ?? 0
            let sCost = s["cost"] as? [String: Any]
            let dur = Double("\(sCost?["duration"] ?? s["duration"] ?? "0")") ?? max(5, dist / 5.5)
            let polyStr = (s["polyline"] as? String) ?? ""
            let poly = polyStr.split(separator: ";").compactMap { parseLngLat(String($0)) }
            let maneuver = NavigationManeuverKind.parse(from: action, instruction: instruction)
            steps.append(NavigationRouteStep(
                instruction: instruction,
                roadName: road,
                action: action,
                maneuver: maneuver,
                distanceMeters: dist,
                durationSeconds: dur,
                polyline: poly
            ))
        }

        return NavigationRoute(
            destination: destination,
            travelMode: mode,
            totalDistanceMeters: totalDist,
            totalDurationSeconds: totalDur,
            steps: steps
        )
    }

    private static func parseLngLat(_ text: String) -> NavigationGeoPoint? {
        let parts = text.split(separator: ",")
        guard parts.count == 2,
              let lon = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let lat = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              lon.isFinite, lat.isFinite else {
            return nil
        }
        return NavigationGeoPoint(latitude: lat, longitude: lon)
    }
}
