import ERideDomain
import SwiftUI

/// 高德骑行导航配置与目的地搜索页（独立 Tab / 弹窗复用）。
struct NavigationSheetView: View {
    @ObservedObject var navigationVM: NavigationViewModel
    let sessionVM: SessionViewModel
    @Environment(\.dismiss) private var dismiss

    let isEmbeddedInTab: Bool
    let onRouteStarted: (() -> Void)?

    @State private var keyInput: String = ""
    @State private var keyStatusMessage: String?
    @State private var isValidatingKey = false

    @State private var searchQuery: String = ""
    @State private var searchResults: [NavigationPOI] = []
    @State private var isSearching = false
    @State private var navError: String?

    init(
        navigationVM: NavigationViewModel,
        sessionVM: SessionViewModel,
        isEmbeddedInTab: Bool = false,
        onRouteStarted: (() -> Void)? = nil
    ) {
        self.navigationVM = navigationVM
        self.sessionVM = sessionVM
        self.isEmbeddedInTab = isEmbeddedInTab
        self.onRouteStarted = onRouteStarted
    }

    var body: some View {
        NavigationStack {
            List {
                if let active = navigationVM.activeRoute {
                    Section("当前导航中") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(active.destination.name)
                                .font(.headline)
                            Text(navigationVM.statusMessage)
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                            if let hud = navigationVM.hudState {
                                Text("\(hud.maneuver.title) · \(hud.formattedManeuverDistance) · 剩余 \(hud.formattedRemainingDistance) (\(hud.formattedRemainingTime))")
                                    .font(.caption.bold())
                            }
                        }
                        Toggle("简易大箭头模式（省流量）", isOn: Binding(
                            get: { navigationVM.navSimpleMode },
                            set: { navigationVM.setNavSimpleMode($0) }
                        ))
                        Button("切到「战机导航」主题查看") {
                            AppHaptics.selection()
                            sessionVM.selectTheme("navhud")
                            finishRouteNavigation()
                        }
                        Button("结束导航", role: .destructive) {
                            AppHaptics.impact(.light)
                            navigationVM.stopNavigation()
                        }
                    }
                }

                Section {
                    Picker("路线模式", selection: Binding(
                        get: { navigationVM.navTravelMode },
                        set: { navigationVM.setNavTravelMode($0) }
                    )) {
                        ForEach(NavigationTravelMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("简易大箭头模式（小屏/强光推荐）", isOn: Binding(
                        get: { navigationVM.navSimpleMode },
                        set: { navigationVM.setNavSimpleMode($0) }
                    ))

                    Toggle("高德实时下雨 / 雨具提醒", isOn: Binding(
                        get: { navigationVM.weatherAlertEnabled },
                        set: { navigationVM.setWeatherAlertEnabled($0) }
                    ))
                } header: {
                    Text("路线与显示偏好")
                }

                Section {
                    HStack {
                        TextField("输入目的地名称（如 科技园）", text: $searchQuery)
                            .submitLabel(.search)
                            .onSubmit { performSearch() }
                        if isSearching {
                            ProgressView()
                        } else {
                            Button("搜索") { performSearch() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .disabled(searchQuery.trimmingCharacters(in: .whitespaces).isEmpty || !navigationVM.amapKeyConfigured)
                        }
                    }

                    if let navError {
                        Text(navError)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    ForEach(searchResults) { poi in
                        Button {
                            startRoute(to: poi)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(poi.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                                    Text(poi.address).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if let d = poi.distanceMeters {
                                    Text(d >= 1000 ? String(format: "%.1fkm", d / 1000) : "\(Int(d))m")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }
                } header: {
                    Text("搜索目的地")
                }

                if !navigationVM.recentDestinations.isEmpty {
                    Section("最近目的地") {
                        ForEach(navigationVM.recentDestinations) { poi in
                            Button {
                                startRoute(to: poi)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(poi.name).font(.subheadline).foregroundStyle(.primary)
                                    if !poi.address.isEmpty {
                                        Text(poi.address).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }

                Section {
                    if navigationVM.amapKeyConfigured {
                        LabeledContent("已保存 Key", value: navigationVM.amapKeyMasked)
                    }
                    SecureField("粘贴高德「Web服务」Key", text: $keyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Button {
                            saveAndValidateKey()
                        } label: {
                            if isValidatingKey {
                                ProgressView()
                            } else {
                                Text("保存并校验 Key")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(keyInput.trimmingCharacters(in: .whitespaces).isEmpty || isValidatingKey)

                        if navigationVM.amapKeyConfigured {
                            Button("清除", role: .destructive) {
                                navigationVM.clearKey()
                                keyInput = ""
                                keyStatusMessage = "已从本机清除"
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    if let keyStatusMessage {
                        Text(keyStatusMessage)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                } header: {
                    Text("高德 Web 服务密钥")
                } footer: {
                    Text("在 console.amap.com 创建应用并选择「Web服务」平台（IP 白名单留空）。Key 仅加密存于本机。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("导航")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isEmbeddedInTab {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
    }

    private func finishRouteNavigation() {
        if isEmbeddedInTab {
            onRouteStarted?()
        } else {
            dismiss()
        }
    }

    private func saveAndValidateKey() {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isValidatingKey = true
        keyStatusMessage = nil
        navError = nil
        Task {
            do {
                let msg = try await navigationVM.saveAndValidateKey(trimmed)
                keyInput = ""
                keyStatusMessage = msg
                AppHaptics.notify(.success)
            } catch {
                navError = error.localizedDescription
            }
            isValidatingKey = false
        }
    }

    private func performSearch() {
        guard navigationVM.amapKeyConfigured else {
            navError = "请先在下方配置高德 Web 服务 Key"
            return
        }
        isSearching = true
        navError = nil
        Task {
            do {
                searchResults = try await navigationVM.searchPOI(query: searchQuery)
                if searchResults.isEmpty { navError = "未找到匹配地点" }
            } catch {
                navError = error.localizedDescription
            }
            isSearching = false
        }
    }

    private func startRoute(to poi: NavigationPOI) {
        guard navigationVM.amapKeyConfigured else {
            navError = "请先配置高德 Web 服务 Key"
            return
        }
        navError = nil
        Task {
            do {
                try await navigationVM.startNavigation(to: poi)
                AppHaptics.notify(.success)
                finishRouteNavigation()
            } catch {
                navError = error.localizedDescription
            }
        }
    }
}
