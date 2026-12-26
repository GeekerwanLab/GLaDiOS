// GLaDiOS JIT tunnel, based on LocalDevVPN (jkcoxson/LocalDevVPN 7b4ebe7)
// by Stossy11 and contributors. Copyright (c) 2025 SideStore Team.
// See Extensions/JITTunnel/LocalDevVPN-LICENSE.txt.
import Foundation

enum LocalLoopbackReflector {
    /// Reflect only packets from this fixed local endpoint to the JIT peer.
    /// The two IPv4 addresses are interchanged, so both the IPv4 header sum
    /// and the TCP/UDP pseudo-header sum are preserved. No payload is copied out.
    static func reflected(_ packet: Data) -> Data? {
        guard packet.count >= 20 else { return nil }
        let valid = packet.withUnsafeBytes { (p: UnsafeRawBufferPointer) -> Bool in
            let hlen = Int(p[0] & 15) * 4
            let size = (Int(p[2]) << 8) | Int(p[3])
            return p[0] >> 4 == 4 && hlen >= 20 && hlen <= size && size == p.count &&
                   p[12] == 10 && p[13] == 7 && p[14] == 1 && p[15] == 1 &&
                   p[16] == 10 && p[17] == 7 && p[18] == 0 && p[19] == 1
        }
        guard valid else { return nil }
        var reply = packet
        reply.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
            p[14] = 0
            p[18] = 1
        }
        return reply
    }
}
