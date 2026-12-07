import Combine
import ERideCore
import ERideDomain
import ERideNavigation
import Foundation

/// 高德骑行导航与降雨天气提醒 ViewModel。
@MainActor
final class NavigationViewModel: ObservableObject {
    @Published private(set) var activeRoute: NavigationRoute?
    @Published private(set) var hudState: NavigationHUDState?
    @Published private(set) var statusMessage: String = "未开启导航"
    @Published private(set) var amapKeyConfigured: Bool = false
    @Published private(set) var amapKeyMasked: String = ""
    @Published private(set) var navSimpleMode: Bool = false
    @Published private(set) var navTravelMode: NavigationTravelMode = .ebike
    @Published private(set) var weatherAlertEnabled: Bool = true
    @Published private(set) var recentDestinations: [NavigationPOI] = []
    @Published private(set) var weatherReading = WeatherReading()

    weak var container: AppContainer?
    private var cancellables: Set<AnyCancellable> = []

    func bind(engine: CyclingNavigationEngine) {
        cancellables.removeAll()
        engine.$activeRoute
            .sink { [weak self] route in self?.activeRoute = route }
            .store(in: &cancellables)
        engine.$hudState
            .sink { [weak self] hud in self?.hudState = hud }
            .store(in: &cancellables)
        engine.$statusMessage
            .sink { [weak self] msg in self?.statusMessage = msg }
            .store(in: &cancellables)
    }

    func syncPreferences(_ prefs: AppPreferencesStore.Snapshot) {
        if navSimpleMode != prefs.navSimpleMode { navSimpleMode = prefs.navSimpleMode }
        if navTravelMode != prefs.navTravelMode { navTravelMode = prefs.navTravelMode }
        if weatherAlertEnabled != prefs.weatherAlertEnabled { weatherAlertEnabled = prefs.weatherAlertEnabled }
        if recentDestinations != prefs.recentDestinations { recentDestinations = prefs.recentDestinations }
    }

    func updateAmapKeyStatus(configured: Bool, masked: String) {
        amapKeyConfigured = configured
        amapKeyMasked = masked
    }

    func updateWeather(_ reading: WeatherReading) {
        if weatherReading != reading {
            weatherReading = reading
        }
    }

    // MARK: - Actions

    func saveAndValidateKey(_ key: String) async throws -> String {
        guard let container else {
            throw AmapWebServiceClient.AmapError.missingKey
        }
        return try await container.saveAndValidateAmapKey(key)
    }

    func clearKey() {
        container?.clearAmapKey()
    }

    func searchPOI(query: String) async throws -> [NavigationPOI] {
        guard let container else { return [] }
        return try await container.searchNavigationPOI(query: query)
    }

    func startNavigation(to poi: NavigationPOI) async throws {
        try await container?.startNavigation(to: poi)
    }

    func stopNavigation() {
        container?.stopNavigation()
    }

    func setNavSimpleMode(_ simple: Bool) {
        container?.setNavSimpleMode(simple)
    }

    func setNavTravelMode(_ mode: NavigationTravelMode) {
        container?.setNavTravelMode(mode)
    }

    func setWeatherAlertEnabled(_ enabled: Bool) {
        container?.setWeatherAlertEnabled(enabled)
    }
}
