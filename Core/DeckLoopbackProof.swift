// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
import Darwin
import Foundation

/// A proxy can accept any TCP connection to the JIT peer. A local reflector
/// must deliver that connection, including its bytes, to our own listener.
enum DeckLoopbackProof {
    /// Synchronous. Call off the main thread after checking the selected route.
    static func verify(localAddress: String, timeout: TimeInterval) -> Bool {
        viaTunnel(localAddress, timeout: timeout, operation: exchange)
    }

    /// Only check service availability after verifying the reflector on this
    /// route. No challenge, pairing data or other payload goes to the service.
    static func serviceAvailable(localAddress: String, timeout: TimeInterval) -> Bool {
        viaTunnel(localAddress, timeout: timeout) { local, peer, interface, deadline in
            guard let client = boundSocket(local: local, interface: interface) else { return false }
            defer { close(client) }
            return connect(client, peer: peer, port: 62078, deadline: deadline)
        }
    }

    private static func viaTunnel(_ localAddress: String, timeout: TimeInterval,
                                  operation: (in_addr, in_addr, UInt32, TimeInterval) -> Bool) -> Bool {
        guard timeout.isFinite, timeout > 0 else { return false }
        let deadline = ProcessInfo.processInfo.systemUptime + min(timeout, 2)
        var local = in_addr(), peer = in_addr()
        guard !localAddress.utf8.contains(0),
              inet_pton(AF_INET, localAddress, &local) == 1,
              inet_pton(AF_INET, DeckLoopback.peer, &peer) == 1,
              local.s_addr != 0, local.s_addr != peer.s_addr,
              let index = tunnelIndex(for: local) else { return false }
        return operation(local, peer, index, deadline)
    }

    // Pin the sockets to the tunnel so a concurrent disconnect cannot move
    // the challenge to Wi-Fi or cellular.
    private static func tunnelIndex(for local: in_addr) -> UInt32? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(first) }
        var cursor = list
        while let entry = cursor?.pointee {
            cursor = entry.ifa_next
            guard let address = entry.ifa_addr, address.pointee.sa_family == AF_INET,
                  address.withMemoryRebound(to: sockaddr_in.self, capacity: 1, {
                      $0.pointee.sin_addr.s_addr == local.s_addr
                  }) else { continue }
            let name = String(cString: entry.ifa_name)
            guard ["utun", "ipsec", "ppp"].contains(where: name.hasPrefix) else { continue }
            let index = if_nametoindex(entry.ifa_name)
            if index != 0 { return index }
        }
        return nil
    }

    private static func withAddress(_ address: inout sockaddr_in,
                                    _ body: (UnsafeMutablePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private static func endpoint(_ ip: in_addr, port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = ip
        address.sin_port = port.bigEndian
        return address
    }

    private static func boundSocket(local: in_addr, interface: UInt32) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        var address = endpoint(local, port: 0)
        var index = interface, one: Int32 = 1
        let size = socklen_t(MemoryLayout<UInt32>.size)
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, size) == 0,
              withAddress(&address, { Darwin.bind(fd, $0, $1) }) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    private static func wait(_ fd: Int32, _ events: Int32, until deadline: TimeInterval) -> Bool {
        var item = pollfd(fd: fd, events: Int16(events), revents: 0)
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0 else { return false }
        return poll(&item, 1, Int32(ceil(remaining * 1000))) > 0 && item.revents & item.events != 0
    }

    private static func connect(_ client: Int32, peer: in_addr, port: UInt16, deadline: TimeInterval) -> Bool {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
        var target = endpoint(peer, port: port)
        let result = withAddress(&target) { Darwin.connect(client, $0, $1) }
        guard result == 0 || errno == EINPROGRESS, wait(client, POLLOUT, until: deadline) else { return false }
        var error: Int32 = 0
        var size = socklen_t(MemoryLayout<Int32>.size)
        return getsockopt(client, SOL_SOCKET, SO_ERROR, &error, &size) == 0 && error == 0
    }

    private static func exchange(local: in_addr, peer: in_addr, interface: UInt32, deadline: TimeInterval) -> Bool {
        guard let listener = boundSocket(local: local, interface: interface) else { return false }
        defer { close(listener) }
        guard let client = boundSocket(local: local, interface: interface) else { return false }
        defer { close(client) }
        var target = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard listen(listener, 1) == 0,
              withAddress(&target, { address, _ in getsockname(listener, address, &size) }) == 0,
              target.sin_port != 0 else { return false }

        // A reflected packet swaps the IPv4 addresses and preserves the ports.
        guard connect(client, peer: peer, port: UInt16(bigEndian: target.sin_port), deadline: deadline),
              wait(listener, POLLIN, until: deadline) else { return false }
        var source = sockaddr_in()
        let incoming = withAddress(&source) { address, _ in accept(listener, address, &size) }
        guard incoming >= 0 else { return false }
        defer { close(incoming) }
        guard source.sin_addr.s_addr == peer.s_addr, fcntl(incoming, F_SETFL, O_NONBLOCK) == 0 else { return false }
        return challenge(client: client, incoming: incoming, deadline: deadline)
    }

    // Never read the proof on the outbound socket. Even a perfect external
    // echo would only send the bytes back to that socket.
    static func challenge(client: Int32, incoming: Int32, deadline: TimeInterval) -> Bool {
        var nonce = UUID().uuid
        return withUnsafeBytes(of: &nonce) { bytes in
            guard send(client, bytes.baseAddress, bytes.count, 0) == bytes.count else { return false }
            var received = [UInt8](repeating: 0, count: bytes.count)
            var offset = 0
            while offset < bytes.count {
                guard wait(incoming, POLLIN, until: deadline) else { return false }
                let count = received.withUnsafeMutableBytes {
                    recv(incoming, $0.baseAddress?.advanced(by: offset), $0.count - offset, 0)
                }
                guard count > 0 else { return false }
                offset += count
            }
            return received.elementsEqual(bytes)
        }
    }

    #if SWIFT_PACKAGE
    static func verifyLocalhost() -> Bool {
        let local = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        return exchange(local: local, peer: local, interface: if_nametoindex("lo0"),
                        deadline: ProcessInfo.processInfo.systemUptime + 0.5)
    }
    #endif
}
