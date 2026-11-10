import Darwin
import Foundation

public enum PortProtocol: String, Sendable { case tcp, udp }

public struct ListeningPort: Sendable, Hashable, Identifiable {
    public let port: UInt16
    public let proto: PortProtocol
    /// "127.0.0.1", "::1", "::" (IPv6 any), "*" (IPv4 any) ...
    public let address: String
    public let pid: Int32
    /// True when the socket is bound to a loopback address only.
    public var isLocalOnly: Bool { address == "::1" || address.hasPrefix("127.") }
    public var id: String { "\(pid)-\(proto.rawValue)-\(address)-\(port)" }

    public init(port: UInt16, proto: PortProtocol, address: String, pid: Int32) {
        self.port = port
        self.proto = proto
        self.address = address
        self.pid = pid
    }
}

public struct SocketConnection: Sendable, Hashable {
    public let localPort: UInt16
    public let remoteAddress: String
    public let remotePort: UInt16
    public let state: String
    public let pid: Int32

    public init(localPort: UInt16, remoteAddress: String, remotePort: UInt16, state: String, pid: Int32) {
        self.localPort = localPort
        self.remoteAddress = remoteAddress
        self.remotePort = remotePort
        self.state = state
        self.pid = pid
    }
}

/// Lists a process's TCP/UDP sockets through `PROC_PIDLISTFDS` / `PROC_PIDFDSOCKETINFO`.
public enum PortScanner {
    public static func scan(pids: [Int32]) -> (listening: [ListeningPort], connections: [SocketConnection]) {
        var listening: [ListeningPort] = []
        var connections: [SocketConnection] = []
        var seen = Set<String>()
        for pid in pids {
            for socket in sockets(of: pid) {
                switch socket {
                case .listening(let port):
                    if seen.insert(port.id).inserted { listening.append(port) }
                case .connection(let connection):
                    connections.append(connection)
                }
            }
        }
        return (listening, connections)
    }

    public static func hasListeningSocket(pid: Int32) -> Bool {
        sockets(of: pid).contains { if case .listening = $0 { true } else { false } }
    }

    // MARK: - Internals

    private enum Found {
        case listening(ListeningPort)
        case connection(SocketConnection)
    }

    private static func sockets(of pid: Int32) -> [Found] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
        guard bytes > 0 else { return [] }

        var found: [Found] = []
        for fd in fds.prefix(Int(bytes) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { continue }
            if let item = classify(info, pid: pid) { found.append(item) }
        }
        return found
    }

    private static func classify(_ info: socket_fdinfo, pid: Int32) -> Found? {
        let soi = info.psi
        switch Int(soi.soi_kind) {
        case SOCKINFO_TCP:
            let tcp = soi.soi_proto.pri_tcp
            let ini = tcp.tcpsi_ini
            let local = port(ini.insi_lport)
            if tcp.tcpsi_state == TSI_S_LISTEN {
                return .listening(ListeningPort(port: local, proto: .tcp, address: localAddress(ini), pid: pid))
            }
            if tcp.tcpsi_state == TSI_S_ESTABLISHED {
                return .connection(
                    SocketConnection(
                        localPort: local, remoteAddress: remoteAddress(ini), remotePort: port(ini.insi_fport),
                        state: "ESTABLISHED", pid: pid))
            }
            return nil
        case SOCKINFO_IN:
            guard soi.soi_protocol == IPPROTO_UDP else { return nil }
            let ini = soi.soi_proto.pri_in
            let local = port(ini.insi_lport)
            guard local != 0 else { return nil }
            return .listening(ListeningPort(port: local, proto: .udp, address: localAddress(ini), pid: pid))
        default:
            return nil
        }
    }

    /// Ports are stored in network byte order in the low 16 bits of an Int32.
    private static func port(_ raw: Int32) -> UInt16 {
        UInt16(bigEndian: UInt16(truncatingIfNeeded: raw))
    }

    private static func isIPv6(_ ini: in_sockinfo) -> Bool {
        let v = Int32(ini.insi_vflag)
        return v & INI_IPV6 != 0 && v & INI_IPV4 == 0
    }

    private static func localAddress(_ ini: in_sockinfo) -> String {
        format(withUnsafeBytes(of: ini.insi_laddr) { Array($0) }, ipv6: isIPv6(ini), anyV4: "*")
    }

    private static func remoteAddress(_ ini: in_sockinfo) -> String {
        format(withUnsafeBytes(of: ini.insi_faddr) { Array($0) }, ipv6: isIPv6(ini), anyV4: "0.0.0.0")
    }

    /// The address union is 16 bytes: an `in6_addr`, or an IPv4 address in its last four bytes.
    private static func format(_ raw: [UInt8], ipv6: Bool, anyV4: String) -> String {
        guard raw.count >= 16 else { return "?" }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if ipv6 {
            var bytes = Array(raw[0..<16])
            inet_ntop(AF_INET6, &bytes, &buffer, socklen_t(buffer.count))
        } else {
            var bytes = Array(raw[12..<16])
            if bytes.allSatisfy({ $0 == 0 }) { return anyV4 }
            inet_ntop(AF_INET, &bytes, &buffer, socklen_t(buffer.count))
        }
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}
