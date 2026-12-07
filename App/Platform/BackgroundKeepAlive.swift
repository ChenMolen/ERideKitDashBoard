import AVFoundation
import Foundation

/// 锁屏与后台保活（循环静音音频 + UIBackgroundModes=audio + 中断与路由自愈看门狗）。
/// 关键约束：必须在 App 处于前台时调用 `start()`，进后台后再启动会被 iOS 拒绝。
@MainActor
final class BackgroundKeepAlive {
    private var player: AVAudioPlayer?
    private var observers: [NSObjectProtocol] = []
    private var watchdog: Timer?
    private var restarts = 0
    private(set) var isRunning = false
    var onLog: (@Sendable (String) -> Void)?

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        guard play(reason: nil) else { return false }
        isRunning = true
        restarts = 0

        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard let raw, AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
                Task { @MainActor [weak self] in
                    self?.revive(reason: "音频中断结束")
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.player = nil
                    self?.revive(reason: "媒体服务重置")
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isRunning, self.player?.isPlaying != true else { return }
                    self.revive(reason: "音频路由切换")
                }
            }
        ]

        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.player?.isPlaying != true else { return }
                self.revive(reason: "看门狗检测到静音播放停止")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
        onLog?("后台静音保活已启动")
        return true
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        watchdog?.invalidate()
        watchdog = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        player?.stop()
        player = nil
        onLog?("后台静音保活已关闭")
    }

    private func revive(reason: String) {
        guard isRunning else { return }
        restarts += 1
        let ok = play(reason: reason)
        if restarts <= 3 || restarts % 10 == 0 {
            onLog?(ok ? "后台保活已恢复（\(reason)，第 \(restarts) 次）" : "后台保活恢复失败（\(reason)）")
        }
    }

    private func play(reason: String?) -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let audioPlayer = try player ?? AVAudioPlayer(data: Self.silentWAV)
            audioPlayer.numberOfLoops = -1
            audioPlayer.volume = 0
            self.player = audioPlayer
            guard audioPlayer.play() else {
                self.player = nil
                return false
            }
            return true
        } catch {
            if reason == nil {
                onLog?("后台保活启动失败：\(error.localizedDescription)")
            }
            return false
        }
    }

    /// 1 秒 8kHz 单声道 16-bit 静音 WAV
    private static let silentWAV: Data = {
        let rate: UInt32 = 8_000
        let dataBytes = rate * 2
        var wav = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataBytes)
        wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1)
        u32(rate); u32(rate * 2); u16(2); u16(16)
        wav.append(contentsOf: Array("data".utf8)); u32(dataBytes)
        wav.append(Data(count: Int(dataBytes)))
        return wav
    }()
}
