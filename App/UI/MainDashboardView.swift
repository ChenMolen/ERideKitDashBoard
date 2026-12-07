import ERideCore
import ERideDomain
import ERideRendering
import SwiftUI

/// 首页仪表控制中心：
/// - 冷启动（0 台车）：品牌中立欢迎卡「欢迎使用 ERideDash · 配置我的第一台车」+ 演示模式预览入口
/// - 激活车辆：顶部极简状态条、仪表实时预览框、主题条、同级双主操作按钮（「开始/停止投屏」+「开始/结束行程」，无投屏模块时行程自动居中）、实时遥测卡片
struct MainDashboardView: View {
    @ObservedObject var sessionVM: SessionViewModel
    let telemetryVM: TelemetryViewModel
    @ObservedObject var garageVM: GarageViewModel
    let calibrationVM: CalibrationViewModel

    let onRequestCreateFirstVehicle: () -> Void
    let onOpenGarage: () -> Void

    @State private var showFullscreen = false
    @State private var showThemeGallery = false
    @State private var showCalibration = false
    @State private var showResetTripConfirm = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if sessionVM.portConflictDetected {
                        portConflictBanner
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if !sessionVM.demoModeEnabled {
                        autoRideStatusBanner
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if let notice = sessionVM.bannerNotice {
                        noticeBanner(notice)
                            .transition(.opacity)
                    }

                    if let profile = garageVM.activeProfile {
                        activeVehicleHeader(profile)
                        liveDashboardBezel
                        themeCarouselStrip
                        twinPrimaryActionRow
                        secondaryQuickControlsRow
                        LiveVehicleTelemetryCard(
                            telemetryVM: telemetryVM,
                            profile: profile,
                            calibrationVM: calibrationVM,
                            demoModeEnabled: sessionVM.demoModeEnabled,
                            onOpenGarage: onOpenGarage,
                            onOpenCalibration: {
                                AppHaptics.selection()
                                showCalibration = true
                            }
                        )
                        quickCalibrationAndTripStrip(profile: profile)
                        connectionDetailFooter(profile: profile)
                    } else {
                        coldStartWelcomeCard
                        if sessionVM.demoModeEnabled {
                            liveDashboardBezel
                            themeCarouselStrip
                            LiveVehicleTelemetryCard(
                                telemetryVM: telemetryVM,
                                profile: nil,
                                calibrationVM: calibrationVM,
                                demoModeEnabled: true,
                                onOpenGarage: onOpenGarage,
                                onOpenCalibration: { showCalibration = true }
                            )
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 24)
                .animation(.easeInOut(duration: 0.22), value: sessionVM.autoRidePhase)
                .animation(.easeInOut(duration: 0.22), value: sessionVM.bannerNotice)
                .animation(.easeInOut(duration: 0.22), value: sessionVM.portConflictDetected)
                .animation(.easeInOut(duration: 0.22), value: sessionVM.demoModeEnabled)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("ERideDash")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        AppHaptics.selection()
                        onOpenGarage()
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(garageBadgeColor)
                                .frame(width: 7, height: 7)
                            Text(garageVM.activeProfile?.name ?? "添加车辆")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemFill), in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("切换或管理车辆")
                }

                if garageVM.activeProfile != nil || sessionVM.demoModeEnabled {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            AppHaptics.selection()
                            showFullscreen = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("全屏座舱模式")
                    }
                }
            }
            .fullScreenCover(isPresented: $showFullscreen) {
                FullscreenDashboardView(
                    sessionVM: sessionVM,
                    telemetryVM: telemetryVM
                )
            }
            .sheet(isPresented: $showThemeGallery) {
                ThemeGallerySheet(sessionVM: sessionVM)
            }
            .sheet(isPresented: $showCalibration) {
                CalibrationSheetView(
                    calibrationVM: calibrationVM,
                    telemetryVM: telemetryVM,
                    garageVM: garageVM,
                    isPushed: false
                )
            }
            .confirmationDialog(
                "结束并归档本次行程？",
                isPresented: $showResetTripConfirm,
                titleVisibility: .visible
            ) {
                Button("立即结束并校验归档", role: .destructive) {
                    AppHaptics.notify(.success)
                    sessionVM.toggleManualRide()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("满足距离 ≥0.10 km 或有效时长 ≥30 秒的行程会自动归档至「行程」；过短碎片将静默丢弃。")
            }
        }
    }

    private var garageBadgeColor: Color {
        guard garageVM.activeProfile != nil else { return .secondary }
        if garageVM.controllerState.isConnected || garageVM.vehicleHeadAuthenticated {
            return .green
        }
        return .orange
    }

    // MARK: - Cold-Start Welcome Card

    private var coldStartWelcomeCard: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 74, height: 74)
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(spacing: 6) {
                Text("欢迎使用 ERideDash")
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                Text("支持自由组合车机、外接仪表投屏、电机控制器与电池方案，按字段自动仲裁数据来源并记录每一次骑行。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                AppHaptics.impact(.medium)
                onRequestCreateFirstVehicle()
            } label: {
                Label("配置我的第一台车", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

            Button {
                AppHaptics.selection()
                sessionVM.setDemoMode(!sessionVM.demoModeEnabled)
            } label: {
                Label(
                    sessionVM.demoModeEnabled ? "关闭演示模式预览" : "先用演示模式预览主题",
                    systemImage: sessionVM.demoModeEnabled ? "eye.slash" : "play.circle"
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .padding(.vertical, 6)
            }
            .buttonStyle(.plain)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(.separator).opacity(0.35), lineWidth: 0.6)
        )
    }

    private func activeVehicleHeader(_ profile: VehicleProfile) -> some View {
        ActiveVehicleOriginBar(
            telemetryVM: telemetryVM,
            demoModeEnabled: sessionVM.demoModeEnabled
        )
    }

    // MARK: - Banners

    private var portConflictBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text("投屏端口被占用")
                    .font(.subheadline.bold())
                Text("请上划关闭后台占用 5012/5013 端口的其他投屏 App。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("抢回端口") {
                AppHaptics.impact(.medium)
                sessionVM.toggleStreaming(allowReusePort: true)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.small)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.orange.opacity(0.55), lineWidth: 1))
    }

    @ViewBuilder
    private var autoRideStatusBanner: some View {
        switch sessionVM.autoRidePhase {
        case .powerOffGrace(let sec):
            HStack(spacing: 10) {
                Image(systemName: "timer")
                    .font(.title3)
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("已熄火 · \(sec) 秒后自动归档")
                        .font(.subheadline.bold().monospacedDigit())
                    Text("重新开机将自动续接本次行程")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") {
                    AppHaptics.selection()
                    sessionVM.cancelPendingAutoArchive()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("立即归档") {
                    AppHaptics.notify(.success)
                    sessionVM.archiveRideNow()
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.orange.opacity(0.5), lineWidth: 1))

        case .armed:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(sessionVM.autoRideStatusText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.accentColor.opacity(0.35), lineWidth: 1))

        case .riding where sessionVM.manualRideActive:
            HStack(spacing: 8) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                Text("手动行程记录中")
                    .font(.caption.weight(.semibold))
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        case .idle, .riding, .archiveGate:
            EmptyView()
        }
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Color.accentColor)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
            Button {
                sessionVM.bannerNotice = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("关闭提示")
        }
        .padding(.leading, 12)
        .padding(.trailing, 2)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color(.separator).opacity(0.4), lineWidth: 0.5))
    }

    // MARK: - Live Dashboard Preview

    private var liveDashboardBezel: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topTrailing) {
                DashboardPreviewCanvasView(previewStore: telemetryVM.previewStore)
                    .gesture(
                        DragGesture(minimumDistance: 30)
                            .onEnded { value in
                                if value.translation.width < -35 {
                                    AppHaptics.selection()
                                    sessionVM.cycleTheme(step: 1)
                                } else if value.translation.width > 35 {
                                    AppHaptics.selection()
                                    sessionVM.cycleTheme(step: -1)
                                }
                            }
                    )

                HStack(spacing: 2) {
                    Button {
                        AppHaptics.selection()
                        sessionVM.setKeepoutDebug(!sessionVM.keepoutDebugOverlay)
                    } label: {
                        Image(systemName: sessionVM.keepoutDebugOverlay ? "rectangle.dashed.badge.record" : "rectangle.dashed")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Color.black.opacity(0.48), in: Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 0.6))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(sessionVM.keepoutDebugOverlay ? "隐藏遮挡避让线" : "显示遮挡避让线")

                    Button {
                        AppHaptics.selection()
                        showFullscreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Color.black.opacity(0.48), in: Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.22), lineWidth: 0.6))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("全屏显示仪表")
                }
                .padding(4)
            }
            .padding(6)
            .background(Color(red: 0.08, green: 0.09, blue: 0.11), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(sessionVM.dashboardConnected ? Color.green.opacity(0.75) : Color(.separator).opacity(0.35), lineWidth: sessionVM.dashboardConnected ? 1.5 : 0.8)
            )

            if sessionVM.hasDisplayPlugin {
                DashboardStreamStatusBar(
                    telemetryVM: telemetryVM,
                    dashboardReachableHint: sessionVM.dashboardReachableHint
                )
                .padding(.horizontal, 4)
            }
        }
    }

    // MARK: - Theme Strip

    private var themeCarouselStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("仪表主题")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("全部 11 套") {
                    AppHaptics.selection()
                    showThemeGallery = true
                }
                .font(.caption.weight(.semibold))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ThemeRegistry.allDescriptors) { desc in
                        let selected = sessionVM.selectedThemeID == desc.id
                        Button {
                            AppHaptics.selection()
                            sessionVM.selectTheme(desc.id)
                        } label: {
                            HStack(spacing: 6) {
                                Text(desc.shortBadge)
                                    .font(.caption2.bold().monospaced())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(selected ? Color.white.opacity(0.22) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 4))
                                Text(desc.displayName)
                                    .font(.caption.weight(.semibold))
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(selected ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
                            .foregroundStyle(selected ? .white : .primary)
                            .overlay(
                                Capsule().stroke(selected ? Color.clear : Color(.separator).opacity(0.3), lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Twin Primary Action Row

    private var isTripRecordingActive: Bool {
        sessionVM.manualRideActive || sessionVM.autoRidePhase.isActiveSession
    }

    private var twinPrimaryActionRow: some View {
        Group {
            if sessionVM.hasDisplayPlugin {
                HStack(spacing: 10) {
                    Button {
                        AppHaptics.impact(.medium)
                        sessionVM.toggleStreaming()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: sessionVM.isStreamingRunning ? "stop.circle.fill" : "play.tv.fill")
                                .font(.title3)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(sessionVM.isStreamingRunning ? "停止投屏" : "开始投屏")
                                    .font(.headline)
                                    .lineLimit(1)
                                DashboardScreenProfileSubtitle(previewStore: telemetryVM.previewStore)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(
                            sessionVM.isStreamingRunning ? Color.red : Color.accentColor,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    tripPrimaryButton(centered: false)
                }
            } else {
                HStack {
                    Spacer(minLength: 0)
                    tripPrimaryButton(centered: true)
                        .frame(maxWidth: 320)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func tripPrimaryButton(centered: Bool) -> some View {
        Button {
            AppHaptics.impact(.medium)
            if sessionVM.manualRideActive {
                showResetTripConfirm = true
            } else if sessionVM.autoRidePhase.isActiveSession {
                showResetTripConfirm = true
            } else {
                sessionVM.toggleManualRide()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isTripRecordingActive ? "flag.checkered" : "record.circle.fill")
                    .font(.title3)
                VStack(alignment: centered ? .center : .leading, spacing: 1) {
                    Text(isTripRecordingActive ? "结束行程" : "开始行程")
                        .font(.headline)
                        .lineLimit(1)
                    DashboardTripSubtitle(
                        telemetryVM: telemetryVM,
                        isTripRecordingActive: isTripRecordingActive
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(
                isTripRecordingActive ? Color.orange : Color.green,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
    }

    private var secondaryQuickControlsRow: some View {
        HStack(spacing: 10) {
            secondaryActionButton(
                title: sessionVM.demoModeEnabled ? "演示模式：开" : "演示模式",
                icon: "figure.outdoor.cycle",
                active: sessionVM.demoModeEnabled,
                tint: .orange
            ) {
                AppHaptics.selection()
                sessionVM.setDemoMode(!sessionVM.demoModeEnabled)
            }

            if sessionVM.hasVehicleWakeCapability || garageVM.activeProfile?.vehiclePluginID != nil {
                let wakeActive = sessionVM.displayWakeState.isActive
                secondaryActionButton(
                    title: wakeActive ? "退出仪表开屏" : "唤醒仪表开屏",
                    icon: wakeActive ? "tv.fill" : "tv.badge.wifi",
                    active: wakeActive,
                    tint: .green
                ) {
                    AppHaptics.selection()
                    if wakeActive {
                        sessionVM.stopDisplayWake()
                    } else {
                        sessionVM.wakeDisplay(forceIfAuthenticated: true)
                    }
                }
            }
        }
    }

    private func secondaryActionButton(title: String, icon: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 10)
            .background(
                active ? tint.opacity(0.16) : Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(active ? tint.opacity(0.65) : Color(.separator).opacity(0.35), lineWidth: active ? 1 : 0.5)
            )
            .foregroundStyle(active ? tint : .primary)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Calibration & Footer

    private func quickCalibrationAndTripStrip(profile: VehicleProfile) -> some View {
        HStack(spacing: 10) {
            DashboardCalibrationQuickTile(
                calibrationVM: calibrationVM,
                circumferenceMeters: profile.calibration.circumferenceMeters
            ) {
                AppHaptics.selection()
                showCalibration = true
            }

            Button {
                AppHaptics.selection()
                onOpenGarage()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.headline)
                        .foregroundStyle(.cyan)
                        .frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("硬件与瀑布图")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(garageVM.liveWaterfall.rows.filter(\.isLive).count)/\(garageVM.liveWaterfall.rows.count) 项在线")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(12)
                .frame(minHeight: 54)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(.separator).opacity(0.3), lineWidth: 0.5))
            }
            .buttonStyle(.plain)
        }
    }

    private func connectionDetailFooter(profile: VehicleProfile) -> some View {
        HStack {
            Text("Wi-Fi：\(sessionVM.preferredLocalIP ?? "未连")")
            Spacer()
            let headTag = profile.vehiclePluginID != nil ? (garageVM.vehicleHeadAuthenticated ? "车机已连" : "车机待机") : "无车机"
            let ctrlTag = profile.controllerPluginID != nil ? (garageVM.controllerState.isConnected ? "电控已连" : "电控待机") : "无外控"
            Text("\(headTag) · \(ctrlTag)")
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }
}

// MARK: - Isolated High-Frequency Leaf Views

private struct ActiveVehicleOriginBar: View {
    @ObservedObject var telemetryVM: TelemetryViewModel
    let demoModeEnabled: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let origin = telemetryVM.snapshot.primaryOrigin {
                Label(origin.displayLabel, systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            } else {
                Label("待命", systemImage: "pause.circle")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(.tertiarySystemFill), in: Capsule())
                    .foregroundStyle(.secondary)
            }

            if demoModeEnabled {
                Text("演示模式")
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }

            Spacer()

            Text(String(format: "%.2f km · %@", telemetryVM.snapshot.tripDistanceKm, telemetryVM.snapshot.durationFormatted))
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }
}

private struct DashboardScreenProfileSubtitle: View {
    @ObservedObject var previewStore: DashboardPreviewStore

    var body: some View {
        Text(previewStore.screenProfile.displayName)
            .font(.caption2)
            .opacity(0.86)
            .lineLimit(1)
    }
}

private struct DashboardTripSubtitle: View {
    @ObservedObject var telemetryVM: TelemetryViewModel
    let isTripRecordingActive: Bool

    var body: some View {
        Text(
            isTripRecordingActive
                ? String(format: "%.2f km · %@", telemetryVM.snapshot.tripDistanceKm, telemetryVM.snapshot.durationFormatted)
                : "手动记录本趟骑行"
        )
        .font(.caption2.monospacedDigit())
        .opacity(0.86)
        .lineLimit(1)
    }
}

private struct DashboardCalibrationQuickTile: View {
    @ObservedObject var calibrationVM: CalibrationViewModel
    let circumferenceMeters: Double
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: calibrationVM.isGPSRecording ? "location.circle.fill" : "tuningfork")
                    .font(.headline)
                    .foregroundStyle(calibrationVM.isGPSRecording ? .green : Color.accentColor)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(calibrationVM.isGPSRecording ? "GPS 校准中" : "车速校准")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(calibrationVM.isGPSRecording
                         ? "已采 \(calibrationVM.gpsSteadySampleCount) 点"
                         : String(format: "C = %.4f m", circumferenceMeters))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(12)
            .frame(minHeight: 54)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(.separator).opacity(0.3), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
    }
}

struct DashboardPreviewCanvasView: View {
    @ObservedObject var previewStore: DashboardPreviewStore

    var body: some View {
        let ratio = max(1.0, Double(previewStore.screenProfile.width) / Double(max(1, previewStore.screenProfile.height)))
        Group {
            if let cgImg = previewStore.previewImage {
                Image(decorative: cgImg, scale: 1.0)
                    .resizable()
                    .aspectRatio(ratio, contentMode: .fit)
            } else {
                Rectangle()
                    .fill(Color.black)
                    .aspectRatio(ratio, contentMode: .fit)
                    .overlay(ProgressView().tint(.white))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("仪表实时画面")
    }
}

private struct DashboardStreamStatusBar: View {
    @ObservedObject var telemetryVM: TelemetryViewModel
    let dashboardReachableHint: Bool

    var body: some View {
        let stats = telemetryVM.displayStats
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: stats.dashboardConnected ? "dot.radiowaves.left.and.right" : "wifi")
                    .font(.caption2)
                    .foregroundStyle(stats.dashboardConnected ? .green : (stats.isRunning ? .orange : .secondary))
                Text(stats.statusMessage)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if let rtt = stats.rttMs {
                Text(String(format: "%.0fms · %.0ffps", rtt, stats.actualFPS))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else if dashboardReachableHint && !stats.isRunning {
                Text("已发现仪表热点")
                    .font(.caption2.bold())
                    .foregroundStyle(.green)
            }
        }
    }
}

private struct LiveVehicleTelemetryCard: View {
    @ObservedObject var telemetryVM: TelemetryViewModel
    let profile: VehicleProfile?
    @ObservedObject var calibrationVM: CalibrationViewModel
    let demoModeEnabled: Bool
    let onOpenGarage: () -> Void
    let onOpenCalibration: () -> Void

    var body: some View {
        let snap = telemetryVM.snapshot
        let gps = telemetryVM.latestGPS
        VStack(spacing: 12) {
            Button(action: onOpenGarage) {
                VStack(spacing: 10) {
                    HStack {
                        Label("实时车辆数据", systemImage: "speedometer")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        let sourceName = snap.primaryOrigin?.displayLabel ?? "待命"
                        let cVal = profile?.calibration.circumferenceMeters ?? snap.circumferenceMeters
                        Text("\(sourceName) · C=\(String(format: "%.4fm", cVal))")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.secondary)
                    }

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        let spdStr = snap.speedKmh.map { String(format: "%.1f km/h", $0) } ?? "--"
                        metricTile("车速", spdStr, snap.speedKmh != nil ? Color.accentColor : .secondary)

                        let pwrStr = snap.powerWatts.map { String(format: "%.0f W", $0) } ?? "--"
                        let pwrColor: Color = (snap.powerWatts ?? 0) < -20 ? .green : (snap.powerWatts != nil ? .orange : .secondary)
                        metricTile("功率", pwrStr, pwrColor)

                        let batRangeStr: String = {
                            switch (snap.batteryPercent, snap.estimatedRangeKm) {
                            case (let p?, let r?):
                                return String(format: "%.0f%% · %.0fkm", p, r)
                            case (let p?, nil):
                                return String(format: "%.0f%%", p)
                            default:
                                return "--"
                            }
                        }()
                        metricTile(snap.batteryIsEstimated ? "电量(估)/续航" : "电量 / 续航", batRangeStr, snap.batteryPercent != nil ? .primary : .secondary)

                        let rpmTitle = snap.controllerGear.map { "转速 · \($0)档" } ?? "转速"
                        metricTile(rpmTitle, snap.motorRPM.map { "\($0) rpm" } ?? "--", snap.motorRPM != nil ? .primary : .secondary)

                        let vVal = snap.busVoltageVolts ?? snap.batteryVoltageVolts
                        let voltTitle = snap.phaseCurrentAmps != nil ? "电压 / 相流" : "电压 / 电流"
                        let voltValue: String = {
                            guard let v = vVal, v > 1 else { return "--" }
                            if let p = snap.phaseCurrentAmps {
                                return String(format: "%.1fV · 相%.0fA", v, p)
                            }
                            if let i = snap.lineCurrentAmps {
                                return String(format: "%.1fV · %+.1fA", v, i)
                            }
                            return String(format: "%.1fV", v)
                        }()
                        metricTile(voltTitle, voltValue, vVal != nil ? .primary : .secondary)

                        let fault = snap.controllerFaultFlags ?? 0
                        let tempValue: String = {
                            if fault != 0 { return String(format: "0x%X", fault) }
                            switch (snap.controllerTempC, snap.motorTempC) {
                            case (let e?, let m?): return String(format: "%.0f° / %.0f°", e, m)
                            case (let e?, nil): return String(format: "%.0f° / --", e)
                            case (nil, let m?): return String(format: "-- / %.0f°", m)
                            default: return "--"
                            }
                        }()
                        metricTile(fault != 0 ? "控制器故障" : "控温 / 电机", tempValue, fault != 0 ? .red : .secondary)
                    }
                }
            }
            .buttonStyle(.plain)

            if !demoModeEnabled, let gps, gps.hasValidFix {
                Button(action: onOpenCalibration) {
                    HStack(spacing: 6) {
                        Image(systemName: "location.north.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                        Text(String(format: "GPS %.1f km/h (±%.0fm)", gps.speedKmh, max(0, gps.horizontalAccuracy)))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.primary)
                        if snap.controllerConnected, let ctrlSpeed = snap.speedKmh, gps.speedKmh >= 8.0, ctrlSpeed >= 5.0 {
                            let diffPct = (ctrlSpeed / max(0.1, gps.speedKmh) - 1.0) * 100.0
                            Text(String(format: "· 偏差 %+.0f%%", diffPct))
                                .font(.caption2.bold().monospacedDigit())
                                .foregroundStyle(abs(diffPct) > 6.0 ? .orange : .green)
                        }
                        Spacer()
                        Text(calibrationVM.isGPSRecording ? "采集中(\(calibrationVM.gpsSteadySampleCount))" : "GPS 校准")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if let tpms = snap.tirePressure, tpms.hasSamples {
                HStack(spacing: 6) {
                    Image(systemName: tpms.hasAnyAlert ? "exclamationmark.triangle.fill" : "gauge.with.dots.needle.33percent")
                        .font(.caption)
                        .foregroundStyle(tpms.hasAnyAlert ? .red : Color.accentColor)
                    Text("胎压：\(tpms.detailedSummary)")
                        .font(.caption2.monospacedDigit().weight(tpms.hasAnyAlert ? .semibold : .regular))
                        .foregroundStyle(tpms.hasAnyAlert ? .red : .primary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    tpms.hasAnyAlert ? Color.red.opacity(0.10) : Color(.tertiarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color(.separator).opacity(0.3), lineWidth: 0.5))
    }

    private func metricTile(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
