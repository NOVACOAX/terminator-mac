import Darwin
import Foundation
import Testing
@testable import TerminatorKit

@Suite struct PortScannerTests {
    private func makeSocket(type: Int32, loopback: Bool) throws -> (fd: Int32, port: UInt16) {
        let fd = socket(AF_INET, type, 0)
        try #require(fd >= 0)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = loopback ? UInt32(0x7f00_0001).bigEndian : 0
        addr.sin_port = 0
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(rc == 0)
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        return (fd, UInt16(bigEndian: bound.sin_port))
    }

    @Test func findsOwnListeningSocket() throws {
        let (fd, port) = try makeSocket(type: SOCK_STREAM, loopback: true)
        defer { close(fd) }
        try #require(listen(fd, 4) == 0)
        let result = PortScanner.scan(pids: [getpid()])
        let match = try #require(result.listening.first { $0.port == port })
        #expect(match.proto == .tcp)
        #expect(match.address == "127.0.0.1")
        #expect(match.isLocalOnly)
        #expect(match.pid == getpid())
        #expect(PortScanner.hasListeningSocket(pid: getpid()))
    }

    @Test func anyAddressIsNotLocalOnlyAndUdpIsListed() throws {
        let (fd, port) = try makeSocket(type: SOCK_DGRAM, loopback: false)
        defer { close(fd) }
        let match = try #require(PortScanner.scan(pids: [getpid()]).listening.first { $0.port == port })
        #expect(match.proto == .udp)
        #expect(match.address == "*")
        #expect(!match.isLocalOnly)
    }

    @Test func establishedConnectionIsReported() throws {
        let (server, port) = try makeSocket(type: SOCK_STREAM, loopback: true)
        defer { close(server) }
        try #require(listen(server, 4) == 0)
        let client = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        addr.sin_port = port.bigEndian
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(rc == 0)
        let connections = PortScanner.scan(pids: [getpid()]).connections
        #expect(connections.contains { $0.remotePort == port && $0.remoteAddress == "127.0.0.1" && $0.state == "ESTABLISHED" })
    }

    @Test func noSocketsForMissingPid() {
        let result = PortScanner.scan(pids: [999_999])
        #expect(result.listening.isEmpty && result.connections.isEmpty)
        #expect(!PortScanner.hasListeningSocket(pid: 999_999))
    }
}

@Suite struct NettopParserTests {
    @Test func nettopParse() throws {
        let url = try #require(Bundle.module.url(forResource: "nettop", withExtension: "csv", subdirectory: "Fixtures"))
        let parsed = NettopParser.parse(try String(contentsOf: url, encoding: .utf8))
        #expect(parsed[1234]?.bytesIn == 5)
        #expect(parsed[1234]?.bytesOut == 6)
        #expect(parsed[1]?.bytesOut == 200)
        #expect(parsed[4242]?.bytesIn == 18_446_744_073_709)
        #expect(parsed.count == 3)
    }
}
