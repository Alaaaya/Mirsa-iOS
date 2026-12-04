import Foundation
import Darwin

enum NetworkCheck {
    /// LocalDevVPN exposes a utun interface with 10.7.0.x.
    static func tunnelActive() -> Bool {
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0, let first = ifa else { return false }
        defer { freeifaddrs(ifa) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let c = p {
            defer { p = c.pointee.ifa_next }
            guard let a = c.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: c.pointee.ifa_name)
            guard name.hasPrefix("utun") else { continue }
            let sin = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            let ip = UInt32(bigEndian: sin.sin_addr.s_addr)
            if ip >> 8 == 0x0A0700 { return true }
        }
        return false
    }
}
