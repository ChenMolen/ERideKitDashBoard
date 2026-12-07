// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room POSIX Darwin UDP + reverse-TCP listener/connection primitives for Zeeho PXC.

import Darwin
import ERideDomain
import Foundation

public enum ZeehoSocketError: LocalizedError, Equatable, Sendable {
    case invalidAddress(String)
    case operation(String, Int32)
    case shortWrite(expected: Int, actual: Int)
    case closed

    public var isPortInUse: Bool {
        guard case .operation(_, let code) = self else { return false }
        return code == EADDRINUSE
    }

    public var isTransient: Bool {
        guard case .operation(_, let code) = self else { return false }
        return code == EAGAIN || code == EWOULDBLOCK || code == ENOBUFS || code == EINTR || code == ECONNREFUSED
    }

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let address):
            return "IPv4 地址无效：\(address)"
        case .operation(let op, let code):
            if code == EADDRINUSE {
                return "\(op)失败：端口被占用"
            }
            return "\(op)失败：\(String(cString: strerror(code))) (errno \(code))"
        case .shortWrite(let expected, let actual):
            return "TCP 发送不完整：期望 \(expected) 字节，实际 \(actual) 字节"
        case .closed:
            return "Socket 已关闭"
        }
    }
}

/// Non-blocking POSIX UDP socket for PXC 10930 discovery & reachability probing.
public final class ZeehoUDPSocket: @unchecked Sendable {
    public let actualLocalPort: UInt16

    private let lock = NSLock()
    private var descriptor: Int32 = -1

    public init(
        localIP: String,
        localPort: UInt16,
        remoteIP: String? = nil,
        remotePort: UInt16? = nil,
        allowReusePort: Bool = false
    ) throws {
        let (fd, boundPort) = try Self.makeBoundSocket(
            type: SOCK_DGRAM,
            label: "UDP",
            localIP: localIP,
            port: localPort,
            allowReusePort: allowReusePort
        ) { sock in
            if let remoteIP, let remotePort {
                var remoteAddr = try Self.makeSockaddr(ip: remoteIP, port: remotePort)
                let connectResult = withUnsafePointer(to: &remoteAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                guard connectResult == 0 else {
                    throw ZeehoSocketError.operation("连接 UDP \(remoteIP):\(remotePort)", errno)
                }
            }
        }
        self.actualLocalPort = boundPort
        self.descriptor = fd
    }

    deinit { close() }

    public func send(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw ZeehoSocketError.closed }
        let bytes = [UInt8](data)
        let sent = bytes.withUnsafeBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.send(descriptor, base, bytes.count, 0)
        }
        if sent < 0 {
            throw ZeehoSocketError.operation("发送 UDP 数据", errno)
        }
        guard sent == bytes.count else {
            throw ZeehoSocketError.shortWrite(expected: bytes.count, actual: sent)
        }
    }

    public func receive() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw ZeehoSocketError.closed }
        var buf = [UInt8](repeating: 0, count: 4_096)
        let count = Darwin.recv(descriptor, &buf, buf.count, MSG_DONTWAIT)
        if count > 0 {
            return Data(buf.prefix(count))
        }
        if count == 0 { return nil }
        let code = errno
        if code == EAGAIN || code == EWOULDBLOCK || code == EINTR || code == ECONNREFUSED {
            return nil
        }
        throw ZeehoSocketError.operation("接收 UDP 数据", code)
    }

    public func close() {
        lock.lock()
        let fd = descriptor
        descriptor = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }

    fileprivate static func makeBoundSocket(
        type: Int32,
        label: String,
        localIP: String,
        port: UInt16,
        allowReusePort: Bool,
        afterBind: ((Int32) throws -> Void)? = nil
    ) throws -> (fd: Int32, actualPort: UInt16) {
        let bindIP = localIP.isEmpty ? "0.0.0.0" : localIP
        guard LocalNetworkContext.isValidIPv4(bindIP) else {
            throw ZeehoSocketError.invalidAddress(localIP)
        }
        let fd = Darwin.socket(AF_INET, type, 0)
        guard fd >= 0 else {
            throw ZeehoSocketError.operation("创建 \(label) socket", errno)
        }
        do {
            var noSigPipe: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))
            var reuseAddr: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuseAddr, socklen_t(MemoryLayout.size(ofValue: reuseAddr)))
            if allowReusePort {
                var reusePort: Int32 = 1
                _ = setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reusePort, socklen_t(MemoryLayout.size(ofValue: reusePort)))
            }
            var addr = try makeSockaddr(ip: bindIP, port: port)
            let bindResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindResult == 0 else {
                throw ZeehoSocketError.operation("绑定 \(label) \(bindIP):\(port)", errno)
            }
            try afterBind?(fd)
            let flags = fcntl(fd, F_GETFL, 0)
            if flags >= 0 {
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
            var boundAddr = sockaddr_in()
            var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let nameResult = withUnsafeMutablePointer(to: &boundAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.getsockname(fd, $0, &boundLen)
                }
            }
            return (fd, nameResult == 0 ? UInt16(bigEndian: boundAddr.sin_port) : port)
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    fileprivate static func makeSockaddr(ip: String, port: UInt16) throws -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else {
            throw ZeehoSocketError.invalidAddress(ip)
        }
        return addr
    }
}

/// Non-blocking POSIX TCP connection used by accepted reverse-TCP dashboard clients.
public final class ZeehoTCPConnection: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32

    public init(fileDescriptor: Int32) {
        var noSigPipe: Int32 = 1
        _ = setsockopt(fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))
        var noDelay: Int32 = 1
        _ = setsockopt(fileDescriptor, IPPROTO_TCP, TCP_NODELAY, &noDelay, socklen_t(MemoryLayout.size(ofValue: noDelay)))
        let flags = fcntl(fileDescriptor, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK)
        }
        self.descriptor = fileDescriptor
    }

    deinit { close() }

    public var isOpen: Bool {
        lock.withLock { descriptor >= 0 }
    }

    public func readAvailable() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw ZeehoSocketError.closed }
        var buf = [UInt8](repeating: 0, count: 16_384)
        let count = Darwin.recv(descriptor, &buf, buf.count, MSG_DONTWAIT)
        if count > 0 {
            return Data(buf.prefix(count))
        }
        if count == 0 {
            throw ZeehoSocketError.closed
        }
        let code = errno
        if code == EAGAIN || code == EWOULDBLOCK || code == EINTR {
            return nil
        }
        throw ZeehoSocketError.operation("读取 TCP 数据", code)
    }

    public func sendAll(_ data: Data) throws {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw ZeehoSocketError.closed }

        var offset = 0
        var waitAttempts = 0
        while offset < bytes.count {
            let remaining = bytes.count - offset
            let sent = bytes.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.send(descriptor, base.advanced(by: offset), remaining, 0)
            }
            if sent > 0 {
                offset += sent
                waitAttempts = 0
                continue
            }
            let code = sent == 0 ? EPIPE : errno
            if (code == EAGAIN || code == EWOULDBLOCK || code == EINTR) && waitAttempts < 20 {
                waitAttempts += 1
                var pfd = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                _ = Darwin.poll(&pfd, 1, 10)
                continue
            }
            throw ZeehoSocketError.operation("发送 TCP 数据", code)
        }
    }

    public func close() {
        lock.lock()
        let fd = descriptor
        descriptor = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }
}

/// Non-blocking POSIX TCP listener supporting `allowReusePort`, `port == 0` ephemeral bind, and `EADDRINUSE` reporting.
public final class ZeehoTCPListener: @unchecked Sendable {
    public let actualPort: UInt16

    private let lock = NSLock()
    private var descriptor: Int32 = -1

    public init(localIP: String, port: UInt16, allowReusePort: Bool = false) throws {
        let (fd, boundPort) = try ZeehoUDPSocket.makeBoundSocket(
            type: SOCK_STREAM,
            label: "TCP 监听",
            localIP: localIP,
            port: port,
            allowReusePort: allowReusePort
        ) { sock in
            guard Darwin.listen(sock, 8) == 0 else {
                throw ZeehoSocketError.operation("监听 TCP \(localIP.isEmpty ? "0.0.0.0" : localIP):\(port)", errno)
            }
        }
        self.actualPort = boundPort
        self.descriptor = fd
    }

    deinit { close() }

    public func accept() throws -> ZeehoTCPConnection? {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw ZeehoSocketError.closed }
        let clientFD = Darwin.accept(descriptor, nil, nil)
        if clientFD >= 0 {
            return ZeehoTCPConnection(fileDescriptor: clientFD)
        }
        let code = errno
        if code == EAGAIN || code == EWOULDBLOCK || code == EINTR {
            return nil
        }
        throw ZeehoSocketError.operation("接收 TCP 连接", code)
    }

    public func close() {
        lock.lock()
        let fd = descriptor
        descriptor = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.close(fd)
        }
    }
}
