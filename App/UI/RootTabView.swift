import ERideDomain
import SwiftUI
import UIKit

/// 轻量级系统触感反馈工具（遵循 Apple HIG 物理确定感原则）。
enum AppHaptics {
    static func selection() {
        let gen = UISelectionFeedbackGenerator()
        gen.selectionChanged()
    }

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        let gen = UIImpactFeedbackGenerator(style: style)
        gen.impactOccurred()
    }

    static func notify(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        let gen = UINotificationFeedbackGenerator()
        gen.notificationOccurred(type)
    }
}

extension AppAppearanceMode {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

/// 顶层五标签导航架构（仪表 / 车库 / 行程 / 导航 / 设置）。
struct RootTabView: View {
    enum Tab: Hashable {
        case dashboard
        case garage
        case history
        case navigation
        case settings
    }

    let container: AppContainer
    @State private var appearanceMode: AppAppearanceMode
    @State private var selectedTab: Tab = .dashboard
    @State private var openVehicleBuilderFromColdStart = false

    init(container: AppContainer) {
        self.container = container
        self._appearanceMode = State(initialValue: container.sessionVM.appearanceMode)
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            MainDashboardView(
                sessionVM: container.sessionVM,
                telemetryVM: container.telemetryVM,
                garageVM: container.garageVM,
                calibrationVM: container.calibrationVM,
                onRequestCreateFirstVehicle: {
                    selectedTab = .garage
                    openVehicleBuilderFromColdStart = true
                },
                onOpenGarage: {
                    selectedTab = .garage
                }
            )
            .tabItem {
                Label("仪表", systemImage: "gauge.with.dots.needle.67percent")
            }
            .tag(Tab.dashboard)

            GarageView(
                garageVM: container.garageVM,
                telemetryVM: container.telemetryVM,
                calibrationVM: container.calibrationVM,
                openBuilderTrigger: $openVehicleBuilderFromColdStart
            )
            .tabItem {
                Label("车库", systemImage: "bicycle")
            }
            .tag(Tab.garage)

            RideHistorySheetView(
                historyVM: container.historyVM,
                garageVM: container.garageVM,
                isEmbeddedInTab: true
            )
            .tabItem {
                Label("行程", systemImage: "figure.outdoor.cycle")
            }
            .tag(Tab.history)

            NavigationSheetView(
                navigationVM: container.navigationVM,
                sessionVM: container.sessionVM,
                isEmbeddedInTab: true,
                onRouteStarted: {
                    selectedTab = .dashboard
                }
            )
            .tabItem {
                Label("导航", systemImage: "location.north.line.fill")
            }
            .tag(Tab.navigation)

            SettingsSheetView(
                sessionVM: container.sessionVM,
                telemetryVM: container.telemetryVM,
                navigationVM: container.navigationVM,
                historyVM: container.historyVM,
                isEmbeddedInTab: true
            )
            .tabItem {
                Label("设置", systemImage: "gearshape")
            }
            .tag(Tab.settings)
        }
        .preferredColorScheme(appearanceMode.colorScheme)
        .onReceive(container.sessionVM.$appearanceMode.removeDuplicates()) { next in
            appearanceMode = next
        }
        .onAppear {
            container.sessionVM.setDashboardTabSelected(selectedTab == .dashboard)
        }
        .onChange(of: selectedTab) { newTab in
            container.sessionVM.setDashboardTabSelected(newTab == .dashboard)
        }
    }
}
