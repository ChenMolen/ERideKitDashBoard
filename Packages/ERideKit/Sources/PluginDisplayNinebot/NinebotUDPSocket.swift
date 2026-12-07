// SPDX-License-Identifier: GPL-3.0-or-later
// Adapted from xmz28/CarWithin & xmz28/ninebot_pro (GPL-3.0-or-later).
import Darwin
import Foundation

/// Low-latency UDP socket bound to a specific local IPv4 address (preserving cellular for navigation).
public final class NinebotUDPSocket: @unchecked Sendable {
    public let localPort: UInt16
    public let remotePort: UInt16

    private let lock = NSLock()
    private var descriptor: Int32 = -1

    public init(localIP: String, localPort: UInt16, remoteIP: String, remotePort: UInt16, allowReusePort: Bool = false) throws {
        self.localPort = localPort
        self.remotePort = remotePort

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { throw NinebotSocketError.operation("创建 UDP socket", errno) }

        do {
            var sendBuffer: Int32 = 256 * 1_024
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &sendBuffer, socklen_t(MemoryLayout.size(ofValue: sendBuffer)))
            var noSigPipe: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))
            var reuseAddr: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuseAddr, socklen_t(MemoryLayout.size(ofValue: reuseAddr)))
            if allowReusePort {
                var reusePort: Int32 = 1
                _ = setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reusePort, socklen_t(MemoryLayout.size(ofValue: reusePort)))
            }

            var localAddress = try Self.address(ip: localIP, port: localPort)
            let bindResult = withUnsafePointer(to: &localAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindResult == 0 else { throw NinebotSocketError.operation("绑定 \(localIP):\(localPort)", errno) }

            var remoteAddress = try Self.address(ip: remoteIP, port: remotePort)
            let connectResult = withUnsafePointer(to: &remoteAddress) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connectResult == 0 else { throw NinebotSocketError.operation("连接 \(remoteIP):\(remotePort)", errno) }

            let currentFlags = fcntl(fd, F_GETFL, 0)
            if currentFlags >= 0 { _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK) }
            descriptor = fd
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    deinit { close() }

    public func send(_ data: Data, retryOnBackpressure: Bool = true) throws {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw NinebotSocketError.closed }
        var attempt = 0
        while true {
            let (sent, code) = data.withUnsafeBytes { bytes -> (Int, Int32) in
                guard let baseAddress = bytes.baseAddress else { return (0, 0) }
                let sent = Darwin.send(descriptor, baseAddress, bytes.count, 0)
                return (sent, sent < 0 ? errno : 0)
            }
            if sent >= 0 {
                guard sent == data.count else { throw NinebotSocketError.shortWrite(expected: data.count, actual: sent) }
                return
            }
            let retryable = code == EAGAIN || code == EWOULDBLOCK || code == ENOBUFS || code == EINTR
            guard retryOnBackpressure, retryable, attempt < 4 else { throw NinebotSocketError.operation("发送 UDP 数据", code) }
            attempt += 1
            usleep(useconds_t(1_000 * attempt))
        }
    }

    public func receive() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw NinebotSocketError.closed }
        var bytes = [UInt8](repeating: 0, count: 2_048)
        let count = Darwin.recv(descriptor, &bytes, bytes.count, MSG_DONTWAIT)
        if count > 0 { return Data(bytes.prefix(count)) }
        if count == 0 { return nil }
        let code = errno
        if code == EAGAIN || code == EWOULDBLOCK || code == EINTR { return nil }
        if code == ECONNREFUSED { return nil }
        throw NinebotSocketError.operation("接收 UDP 数据", code)
    }

    public func close() {
        lock.lock()
        let fd = descriptor
        descriptor = -1
        lock.unlock()
        if fd >= 0 { Darwin.close(fd) }
    }

    private static func address(ip: String, port: UInt16) throws -> sockaddr_in {
        var value = sockaddr_in()
        value.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        value.sin_family = sa_family_t(AF_INET)
        value.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &value.sin_addr) == 1 else { throw NinebotSocketError.invalidAddress(ip) }
        return value
    }
}

public enum NinebotSocketError: LocalizedError, Equatable, Sendable {
    case invalidAddress(String)
    case operation(String, Int32)
    case shortWrite(expected: Int, actual: Int)
    case closed

    public var isTransient: Bool {
        guard case .operation(_, let code) = self else { return false }
        return code == EAGAIN || code == EWOULDBLOCK || code == ENOBUFS || code == EINTR || code == ECONNREFUSED
    }

    public var isPortInUse: Bool {
        guard case .operation(_, let code) = self else { return false }
        return code == EADDRINUSE
    }

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let address):
            return "IPv4 地址无效：\(address)"
        case .operation(let operation, let code):
            if code == EADDRINUSE {
                return "\(operation)失败：端口被占用（请先划掉后台「九号出行」或 CarWithin）"
            }
            return "\(operation)失败：\(String(cString: strerror(code))) (errno \(code))"
        case .shortWrite(let expected, let actual):
            return "UDP 数据发送不完整：应发送 \(expected) 字节，实际 \(actual) 字节"
        case .closed:
            return "UDP socket 已关闭"
        }
    }
}
