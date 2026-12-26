// GLaDiOS JIT tunnel, adapted from LocalDevVPN by Stossy11 and contributors.
// Copyright (c) 2025 SideStore Team. See LocalDevVPN-LICENSE.txt.
import NetworkExtension

/// Single-device development loopback. There is no remote server, DNS,
/// HTTP proxy, telemetry, user-supplied routing table or on-demand rule.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let queue = DispatchQueue(label: "GLaDiOS.JIT.loopback")
    private var run: UUID?

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        let ip = NEIPv4Settings(addresses: [DeckLoopback.host], subnetMasks: [DeckLoopback.mask])
        ip.includedRoutes = [NEIPv4Route(destinationAddress: DeckLoopback.peer, subnetMask: DeckLoopback.mask)]
        ip.excludedRoutes = [.default()]
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: DeckLoopback.peer)
        settings.ipv4Settings = ip
        let id = UUID()
        queue.async { self.run = id }
        setTunnelNetworkSettings(settings) { error in
            self.queue.async {
                guard self.run == id else {
                    completionHandler(CocoaError(.userCancelled))
                    return
                }
                if let error {
                    self.run = nil
                    completionHandler(error)
                    return
                }
                self.read(id)
                // This process outlives the host. Even if the host is killed
                // by iPadOS during a launch, the interface has a fixed lease.
                self.expire(id)
                completionHandler(nil)
            }
        }
    }

    private func expire(_ id: UUID) {
        queue.asyncAfter(wallDeadline: .now() + DeckLoopback.lifetime) { [weak self] in
            guard let self, self.run == id else { return }
            self.run = nil
            self.cancelTunnelWithError(nil)
        }
    }

    private func read(_ id: UUID) {
        packetFlow.readPackets { [weak self] packets, families in
            guard let self else { return }
            self.queue.async {
                guard self.run == id else { return }
                var replies: [Data] = []
                var types: [NSNumber] = []
                for (packet, family) in zip(packets, families) where family.int32Value == AF_INET {
                    if let reply = LocalLoopbackReflector.reflected(packet) {
                        replies.append(reply)
                        types.append(family)
                    }
                }
                if !replies.isEmpty { self.packetFlow.writePackets(replies, withProtocols: types) }
                self.read(id)
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        queue.async {
            self.run = nil
            completionHandler()
        }
    }
}
