// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from xmz28/CarWithin & xmz28/ninebot_pro (GPL-3.0-or-later); uses MIT-licensed skywind3000/kcp via CKCP.
import CKCP
import Foundation

public final class NinebotKCPVideo: @unchecked Sendable {
    public static let mtu: Int32 = 1_400
    public static let maxPendingSegments = 256
    public static let throttleSegments = 64
    public static let responseTimeout: TimeInterval = 8

    private let socket: NinebotUDPSocket
    private let connection: UnsafeMutablePointer<ikcpcb>
    private let lock = NSLock()
    private var outputError: Error?
    private var waitingSince: TimeInterval?

    public init(socket: NinebotUDPSocket, conversation: UInt32) throws {
        self.socket = socket
        guard let connection = ikcp_create(conversation, nil) else { throw Failure.setup }
        self.connection = connection
        guard ikcp_setmtu(connection, Self.mtu) == 0 else {
            ikcp_release(connection)
            throw Failure.setup
        }
        ikcp_wndsize(connection, 256, 256)
        ikcp_nodelay(connection, 1, 10, 2, 1)
        connection.pointee.user = Unmanaged.passUnretained(self).toOpaque()
        ikcp_setoutput(connection) { buffer, length, _, context in
            guard let buffer, let context, length > 0 else { return -1 }
            return Unmanaged<NinebotKCPVideo>.fromOpaque(context).takeUnretainedValue()
                .sendDatagram(Data(bytes: buffer, count: Int(length)))
        }
    }

    deinit { ikcp_release(connection) }

    public var canAcceptFrame: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ikcp_waitsnd(connection) < Self.throttleSegments
    }

    public var pendingSegmentsCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return Int(ikcp_waitsnd(connection))
    }

    public func enqueueFrame(_ packets: [Data]) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }

        let payloadLimit = Int(connection.pointee.mss)
        guard payloadLimit > 0 else { throw Failure.enqueue }
        let segments = packets.reduce(0) { acc, packet in
            guard !packet.isEmpty else { return acc }
            return acc + (packet.count + payloadLimit - 1) / payloadLimit
        }
        guard Int(ikcp_waitsnd(connection)) + segments <= Self.maxPendingSegments else { return false }
        for packet in packets {
            guard !packet.isEmpty else { continue }
            let result = packet.withUnsafeBytes { bytes -> Int32 in
                guard let base = bytes.bindMemory(to: CChar.self).baseAddress else { return -1 }
                return ikcp_send(connection, base, Int32(bytes.count))
            }
            guard result == packet.count else { throw Failure.enqueue }
        }
        return true
    }

    public func poll(at uptime: TimeInterval) throws -> Bool {
        guard uptime.isFinite, uptime >= 0 else { return false }

        lock.lock()
        defer { lock.unlock() }

        let before = ikcp_waitsnd(connection)
        for _ in 0..<64 {
            guard let datagram = try socket.receive() else { break }
            guard !datagram.isEmpty, datagram.count <= Self.mtu else { continue }
            _ = datagram.withUnsafeBytes { bytes -> Int32 in
                guard let base = bytes.bindMemory(to: CChar.self).baseAddress else { return -1 }
                return ikcp_input(connection, base, bytes.count)
            }
        }
        let pending = ikcp_waitsnd(connection)
        let acknowledged = pending < before
        if pending == 0 {
            waitingSince = nil
        } else {
            if acknowledged || waitingSince == nil { waitingSince = uptime }
            if let waitingSince, uptime - waitingSince >= Self.responseTimeout { throw Failure.noAcknowledgement }
        }

        let clampedSeconds = min(uptime, Double(UInt64.max / 2_000))
        let milliseconds = UInt32(truncatingIfNeeded: UInt64(clampedSeconds * 1_000.0))
        ikcp_update(connection, milliseconds)
        if let outputError { throw outputError }
        return acknowledged
    }

    private func sendDatagram(_ data: Data) -> Int32 {
        do {
            try socket.send(data, retryOnBackpressure: false)
            return 0
        } catch let error as NinebotSocketError where error.isTransient {
            return -1
        } catch {
            if outputError == nil { outputError = error }
            return -1
        }
    }

    public enum Failure: LocalizedError, Equatable, Sendable {
        case setup
        case enqueue
        case noAcknowledgement

        public var errorDescription: String? {
            switch self {
            case .setup: return "无法创建七寸 KCP 视频连接"
            case .enqueue: return "七寸 KCP 视频分包入队失败"
            case .noAcknowledgement: return "七寸仪表 8 秒内未确认 KCP 视频数据，请检查仪表 Wi-Fi 和投屏状态"
            }
        }
    }
}
