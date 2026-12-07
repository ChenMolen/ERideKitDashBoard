import ERideRendering
import SwiftUI

/// 全屏横屏手机车把座舱模式（左右滑动切主题，轻点唤出浮层）。
struct FullscreenDashboardView: View {
    @ObservedObject var sessionVM: SessionViewModel
    let telemetryVM: TelemetryViewModel
    @ObservedObject private var previewStore: DashboardPreviewStore
    @Environment(\.dismiss) private var dismiss
    @State private var showControls = true
    @State private var showEndTripConfirm = false

    init(sessionVM: SessionViewModel, telemetryVM: TelemetryViewModel) {
        self.sessionVM = sessionVM
        self.telemetryVM = telemetryVM
        self.previewStore = telemetryVM.previewStore
    }

    var body: some View {
        let ratio = max(1.0, Double(previewStore.screenProfile.width) / Double(max(1, previewStore.screenProfile.height)))
        ZStack {
            Color.black.ignoresSafeArea()

            if let cgImg = previewStore.previewImage {
                Image(decorative: cgImg, scale: 1.0)
                    .resizable()
                    .aspectRatio(ratio, contentMode: .fit)
                    .ignoresSafeArea()
            }

            if showControls {
                VStack {
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Label("退出全屏", systemImage: "xmark.circle.fill")
                                .font(.subheadline.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Color.black.opacity(0.55), in: Capsule())
                        }
                        Spacer()
                        Text(sessionVM.selectedThemeDescriptor.displayName)
                            .font(.subheadline.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.55), in: Capsule())
                        Spacer()
                        if sessionVM.hasDisplayPlugin {
                            Button {
                                AppHaptics.impact(.medium)
                                sessionVM.toggleStreaming()
                            } label: {
                                Label(
                                    sessionVM.isStreamingRunning ? "停止投屏" : "投屏仪表",
                                    systemImage: sessionVM.isStreamingRunning ? "stop.fill" : "play.tv"
                                )
                                .font(.subheadline.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(sessionVM.isStreamingRunning ? Color.red : Color.accentColor, in: Capsule())
                                .foregroundStyle(.white)
                            }
                        } else {
                            let tripActive = sessionVM.manualRideActive || sessionVM.autoRidePhase.isActiveSession
                            Button {
                                AppHaptics.impact(.medium)
                                if tripActive {
                                    showEndTripConfirm = true
                                } else {
                                    sessionVM.toggleManualRide()
                                }
                            } label: {
                                Label(
                                    tripActive ? "结束行程" : "开始行程",
                                    systemImage: tripActive ? "stop.fill" : "record.circle"
                                )
                                .font(.subheadline.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(tripActive ? Color.orange : Color.green, in: Capsule())
                                .foregroundStyle(.white)
                            }
                        }
                    }
                    .padding()

                    Spacer()

                    HStack(spacing: 14) {
                        Button {
                            AppHaptics.selection()
                            sessionVM.cycleTheme(step: -1)
                        } label: {
                            Image(systemName: "chevron.left.circle.fill")
                                .font(.title2)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("上一个主题")

                        Text("左右滑动切主题 · 轻点隐藏控件")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.8))

                        Button {
                            AppHaptics.selection()
                            sessionVM.cycleTheme(step: 1)
                        } label: {
                            Image(systemName: "chevron.right.circle.fill")
                                .font(.title2)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("下一个主题")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 18)
                }
                .transition(.opacity)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) {
                showControls.toggle()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 35)
                .onEnded { val in
                    if val.translation.width < -40 {
                        AppHaptics.selection()
                        sessionVM.cycleTheme(step: 1)
                    } else if val.translation.width > 40 {
                        AppHaptics.selection()
                        sessionVM.cycleTheme(step: -1)
                    }
                }
        )
        .statusBarHidden(true)
        .onAppear {
            sessionVM.setFullscreenPreviewVisible(true)
        }
        .onDisappear {
            sessionVM.setFullscreenPreviewVisible(false)
        }
        .confirmationDialog(
            "结束并归档本次行程？",
            isPresented: $showEndTripConfirm,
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
