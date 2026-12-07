import Foundation
@preconcurrency import UserNotifications

/// 极简行程归档通知服务：仅在有效行程正式归档（且用户开启了归档通知）时推送一条本地通知；
/// 被丢弃的擦车/短碎片严格 0 通知。
@MainActor
final class RideNotificationService {
    private var hasRequestedAuthorization = false
    var onLog: (@Sendable (String) -> Void)?

    func requestAuthorizationIfNeeded() {
        guard !hasRequestedAuthorization else { return }
        hasRequestedAuthorization = true
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                Task { @MainActor [weak self] in
                    if let error {
                        self?.onLog?("通知权限请求失败：\(error.localizedDescription)")
                    } else if granted {
                        self?.onLog?("行程归档本地通知权限已就绪")
                    }
                }
            }
        }
    }

    func notifyRideArchived(vehicleName: String, distanceKm: Double, durationSec: TimeInterval) {
        let logCb = onLog
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
                || settings.authorizationStatus == .ephemeral else {
                return
            }

            let content = UNMutableNotificationContent()
            content.title = "行程已归档 · \(vehicleName)"
            let minutes = max(1, Int((durationSec / 60.0).rounded()))
            content.body = String(format: "本次骑行 %.2f km（约 %d 分钟），已保存至行程记录。", distanceKm, minutes)
            content.sound = .default

            let request = UNNotificationRequest(
                identifier: "com.eridekit.dashboard.archive.\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request) { error in
                if let error {
                    logCb?("发送行程归档通知失败：\(error.localizedDescription)")
                }
            }
        }
    }
}
