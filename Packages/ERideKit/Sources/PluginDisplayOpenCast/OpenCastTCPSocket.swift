// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room non-blocking POSIX Darwin TCP listener & queued connection for OpenCast.

import Darwin
import ERideDomain
import Foundation

public enum OpenCastSocketError: LocalizedError, Equatable, Sendable {
    case invalidAddress(String)
    case operation(String, Int32)
    case closed

    public var isPortInUse: Bool {
        if case .operation(_, let code) = self { return code == EADDRINUSE }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let address): return "IPv4 地址无效：\(address)"
        case .operation(let op, let code): return code == EADDRINUSE ? "\(op)失败：端口被占用" : "\(op)失败：\(String(cString: strerror(code))) (errno \(code))"
        case .closed: return "Socket 已关闭"
        }
    }
}

/// Non-blocking POSIX TCP connection with queued outbound write buffer for slow-client backpressure.
public final class OpenCastTCPConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32
    private var sendBuffer: [UInt8] = []
    private var sendOffset = 0

    public init(fileDescriptor: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one)))
        _ = setsockopt(fileDescriptor, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout.size(ofValue: one)))
        let flags = fcntl(fileDescriptor, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK) }
        self.descriptor = fileDescriptor
    }

    deinit { close() }

    public var isOpen: Bool { lock.withLock { descriptor >= 0 } }
    public var hasPendingSend: Bool { lock.withLock { sendOffset < sendBuffer.count } }

    public func readAvailable() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw OpenCastSocketError.closed }
        var buf = [UInt8](repeating: 0, count: 16_384)
        let count = Darwin.recv(descriptor, &buf, buf.count, MSG_DONTWAIT)
        if count > 0 { return Data(buf.prefix(count)) }
        if count == 0 { throw OpenCastSocketError.closed }
        let code = errno
        if code == EAGAIN || code == EWOULDBLOCK || code == EINTR { return nil }
        throw OpenCastSocketError.operation("读取 TCP 数据", code)
    }

    @discardableResult
    public func enqueueSend(_ bytes: [UInt8]) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw OpenCastSocketError.closed }
        if !bytes.isEmpty { sendBuffer.append(contentsOf: bytes) }
        return try flushPendingLocked()
    }

    @discardableResult
    public func flushPending() throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw OpenCastSocketError.closed }
        return try flushPendingLocked()
    }

    private func flushPendingLocked() throws -> Bool {
        while sendOffset < sendBuffer.count {
            let remaining = sendBuffer.count - sendOffset
            let offset = sendOffset
            let sent = sendBuffer.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.send(descriptor, base.advanced(by: offset), remaining, 0)
            }
            if sent > 0 { sendOffset += sent; continue }
            let code = sent == 0 ? EPIPE : errno
            if code == EAGAIN || code == EWOULDBLOCK || code == EINTR {
                if sendOffset > 0 && (sendOffset >= 65_536 || sendOffset * 2 >= sendBuffer.count) {
                    sendBuffer.removeFirst(sendOffset); sendOffset = 0
                }
                return false
            }
            sendBuffer.removeAll(keepingCapacity: false); sendOffset = 0
            throw OpenCastSocketError.operation("发送 TCP 数据", code)
        }
        sendBuffer.removeAll(keepingCapacity: false); sendOffset = 0
        return true
    }

    public func close() {
        lock.lock()
        let fd = descriptor
        descriptor = -1
        sendBuffer.removeAll(keepingCapacity: false)
        sendOffset = 0
        lock.unlock()
        if fd >= 0 { Darwin.close(fd) }
    }
}

/// Non-blocking POSIX TCP listener supporting `allowReusePort`, `port == 0` discovery, and synchronous `EADDRINUSE`.
public final class OpenCastTCPListener: @unchecked Sendable {
    public let actualPort: UInt16
    private let lock = NSLock()
    private var descriptor: Int32 = -1

    public init(localIP: String, port: UInt16, allowReusePort: Bool = false) throws {
        let bindIP = localIP.isEmpty ? "0.0.0.0" : localIP
        guard LocalNetworkContext.isValidIPv4(bindIP) else { throw OpenCastSocketError.invalidAddress(localIP) }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw OpenCastSocketError.operation("创建 TCP socket", errno) }

        do {
            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one)))
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout.size(ofValue: one)))
            if allowReusePort { _ = setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout.size(ofValue: one))) }

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            guard inet_pton(AF_INET, bindIP, &addr.sin_addr) == 1 else { throw OpenCastSocketError.invalidAddress(bindIP) }

            let bindResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bindResult == 0 else { throw OpenCastSocketError.operation("绑定 TCP \(bindIP):\(port)", errno) }
            guard Darwin.listen(fd, 16) == 0 else { throw OpenCastSocketError.operation("监听 TCP \(bindIP):\(port)", errno) }

            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

            var boundAddr = sockaddr_in()
            var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let nameResult = withUnsafeMutablePointer(to: &boundAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.getsockname(fd, $0, &boundLen) }
            }
            self.actualPort = nameResult == 0 ? UInt16(bigEndian: boundAddr.sin_port) : port
            self.descriptor = fd
        } catch {
            Darwin.close(fd); throw error
        }
    }

    deinit { close() }

    public func accept() throws -> OpenCastTCPConnection? {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw OpenCastSocketError.closed }
        let clientFD = Darwin.accept(descriptor, nil, nil)
        if clientFD >= 0 { return OpenCastTCPConnection(fileDescriptor: clientFD) }
        let code = errno
        if code == EAGAIN || code == EWOULDBLOCK || code == EINTR { return nil }
        throw OpenCastSocketError.operation("接收 TCP 连接", code)
    }

    public func close() {
        lock.lock()
        let fd = descriptor
        descriptor = -1
        lock.unlock()
        if fd >= 0 { Darwin.close(fd) }
    }
}
