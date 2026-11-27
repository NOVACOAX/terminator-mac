import Foundation
import Testing

@testable import TerminatorKit

@MainActor
private func startedBridge() async throws -> (ChromeBridge, UInt16) {
    let bridge = ChromeBridge(port: 0)  // any free port, so a running Terminator never collides
    bridge.start()
    for _ in 0..<200 where bridge.boundPort == nil {
        try await Task.sleep(for: .milliseconds(25))
    }
    let port = try #require(bridge.boundPort)
    return (bridge, port)
}

private func socket(port: UInt16, origin: String?) -> URLSessionWebSocketTask {
    var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)")!)
    if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
    let task = URLSession(configuration: .ephemeral).webSocketTask(with: request)
    task.resume()
    return task
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<200 where !condition() {
        try await Task.sleep(for: .milliseconds(25))
    }
}

private func text(_ message: ChromeMessage) throws -> URLSessionWebSocketTask.Message {
    .string(String(decoding: try JSONEncoder().encode(message), as: UTF8.self))
}

private let sampleTab = ChromeTab(
    id: 7, windowId: 1, title: "Example", url: "https://example.com",
    active: true, audible: false, discarded: false)

@MainActor
struct ChromeBridgeTests {
    @Test func rejectsWrongOrigin() async throws {
        let (bridge, port) = try await startedBridge()
        defer { bridge.stop() }
        // A good session must survive a rejected socket opened later.
        let good = socket(port: port, origin: "chrome-extension://\(ChromeBridge.extensionId)")
        defer { good.cancel(with: .goingAway, reason: nil) }
        try await good.send(text(.hello(version: "1")))
        try await waitUntil { bridge.connected }

        let bad = [socket(port: port, origin: "https://evil.example"), socket(port: port, origin: nil)]
        for task in bad {
            await #expect(throws: (any Error).self) {
                try await task.send(text(.tabs([sampleTab])))
                _ = try await task.receive()
            }
            task.cancel(with: .goingAway, reason: nil)
        }
        #expect(bridge.tabs.isEmpty)
        #expect(bridge.connected)
    }

    @Test func acceptsExtensionOrigin() async throws {
        let (bridge, port) = try await startedBridge()
        defer { bridge.stop() }
        let task = socket(port: port, origin: "chrome-extension://\(ChromeBridge.extensionId)")
        defer { task.cancel(with: .goingAway, reason: nil) }
        try await task.send(text(.hello(version: "0.1.0")))
        try await task.send(text(.tabs([sampleTab])))
        try await waitUntil { bridge.tabs == [sampleTab] }
        #expect(bridge.tabs == [sampleTab])
        #expect(bridge.connected)
        #expect(bridge.extensionVersion == "0.1.0")
    }

    @Test func closeAndMeasureEncode() async throws {
        let (bridge, port) = try await startedBridge()
        defer { bridge.stop() }
        let task = socket(port: port, origin: "chrome-extension://\(ChromeBridge.extensionId)")
        defer { task.cancel(with: .goingAway, reason: nil) }
        try await task.send(text(.hello(version: "0.1.0")))
        try await waitUntil { bridge.connected }

        bridge.close(tabId: 7)
        guard case .string(let closeJSON) = try await task.receive() else {
            Issue.record("expected a text frame")
            return
        }
        let object = try #require(
            JSONSerialization.jsonObject(with: Data(closeJSON.utf8)) as? [String: Any])
        #expect(object["type"] as? String == "close")
        #expect(object["tabId"] as? Int == 7)
        #expect(object.count == 2)

        bridge.measure()
        #expect(bridge.measuring)
        guard case .string(let measureJSON) = try await task.receive() else {
            Issue.record("expected a text frame")
            return
        }
        #expect(try JSONDecoder().decode(ChromeMessage.self, from: Data(measureJSON.utf8)) == .measure)

        let result = TabMetrics(tabId: 7, jsHeapBytes: 1_000, cpuPercent: 2.5, domNodes: 40)
        try await task.send(text(.metrics(measuredAt: 1_700_000_000_000, results: [result])))
        try await task.send(text(.tabs([sampleTab])))
        try await waitUntil { !bridge.measuring }
        #expect(bridge.metrics[7] == result)
        #expect(bridge.measuredAt == Date(timeIntervalSince1970: 1_700_000_000))
    }

    @Test func clearsStateOnDisconnect() async throws {
        let (bridge, port) = try await startedBridge()
        defer { bridge.stop() }
        let task = socket(port: port, origin: "chrome-extension://\(ChromeBridge.extensionId)")
        try await task.send(text(.tabs([sampleTab])))
        try await waitUntil { bridge.connected && !bridge.tabs.isEmpty }
        task.cancel(with: .goingAway, reason: nil)
        try await waitUntil { !bridge.connected }
        #expect(!bridge.connected)
        #expect(bridge.tabs.isEmpty)
    }

    @Test func twoBrowsersCoexistAndRouteByOwner() async throws {
        let (bridge, port) = try await startedBridge()
        defer { bridge.stop() }
        let origin = "chrome-extension://\(ChromeBridge.extensionId)"
        let a = socket(port: port, origin: origin), b = socket(port: port, origin: origin)
        defer { a.cancel(with: .goingAway, reason: nil); b.cancel(with: .goingAway, reason: nil) }
        let tabA = ChromeTab(id: 7, windowId: 1, title: "A", url: "https://a.example", active: true, audible: false, discarded: false)
        let tabB = ChromeTab(id: 7, windowId: 2, title: "B", url: "https://b.example", active: true, audible: false, discarded: false)
        try await a.send(text(.hello(version: "1", browser: "install-a", browserName: "Chrome")))
        try await a.send(text(.tabs([tabA])))
        try await waitUntil { bridge.tabs.count == 1 }
        try await b.send(text(.hello(version: "1", browser: "install-b", browserName: "Brave")))
        try await b.send(text(.tabs([tabB])))
        try await waitUntil { bridge.tabs.count == 2 }

        // Same raw tab id in both browsers, distinct public ids; the first connection survived.
        #expect(bridge.tabs.count == 2)
        #expect(Set(bridge.tabs.map(\.id)).count == 2)
        #expect(bridge.browserNames == ["Chrome", "Brave"])
        let idB = try #require(bridge.tabs.first { $0.title == "B" }?.id)
        let idA = try #require(bridge.tabs.first { $0.title == "A" }?.id)

        // close is delivered only to the owning browser, with the raw id.
        bridge.close(tabId: idB)
        guard case .string(let closeJSON) = try await b.receive() else { Issue.record("expected text"); return }
        #expect(try JSONDecoder().decode(ChromeMessage.self, from: Data(closeJSON.utf8)) == .close(tabId: 7))

        // measure reaches both; metrics are merged under the namespaced ids.
        bridge.measure()
        for socket in [a, b] {
            guard case .string(let json) = try await socket.receive() else { Issue.record("expected text"); return }
            #expect(try JSONDecoder().decode(ChromeMessage.self, from: Data(json.utf8)) == .measure)
        }
        try await a.send(text(.metrics(measuredAt: 1_000, results: [TabMetrics(tabId: 7, jsHeapBytes: 1)])))
        try await waitUntil { bridge.metrics[idA] != nil }
        #expect(bridge.measuring)  // B has not answered yet
        try await b.send(text(.metrics(measuredAt: 2_000, results: [TabMetrics(tabId: 7, jsHeapBytes: 2)])))
        try await waitUntil { !bridge.measuring }
        #expect(bridge.metrics[idA]?.jsHeapBytes == 1)
        #expect(bridge.metrics[idB]?.jsHeapBytes == 2)

        // One browser leaving keeps the other.
        b.cancel(with: .goingAway, reason: nil)
        try await waitUntil { bridge.tabs.count == 1 }
        #expect(bridge.connected)
        #expect(bridge.tabs.first?.title == "A")
    }

    @Test func sameBrowserReconnectReplacesItsOldSession() async throws {
        let (bridge, port) = try await startedBridge()
        defer { bridge.stop() }
        let origin = "chrome-extension://\(ChromeBridge.extensionId)"
        let first = socket(port: port, origin: origin), second = socket(port: port, origin: origin)
        defer { first.cancel(with: .goingAway, reason: nil); second.cancel(with: .goingAway, reason: nil) }
        try await first.send(text(.hello(version: "1", browser: "same", browserName: "Chrome")))
        try await first.send(text(.tabs([sampleTab])))
        try await waitUntil { bridge.tabs == [sampleTab] }
        try await second.send(text(.hello(version: "1", browser: "same", browserName: "Chrome")))
        try await second.send(text(.tabs([])))
        try await waitUntil { bridge.tabs.isEmpty }
        #expect(bridge.connected)
        #expect(bridge.browserNames == ["Chrome"])
    }

    @Test func codecRoundTrip() throws {
        let messages: [ChromeMessage] = [
            .hello(version: "1"), .hello(version: "1", browser: "b", browserName: "Brave"), .tabs([sampleTab]), .ping, .close(tabId: 3), .measure,
            .metrics(
                measuredAt: 12.5,
                results: [
                    TabMetrics(tabId: 1, jsHeapBytes: 9, cpuPercent: 1.5, domNodes: 3),
                    TabMetrics(tabId: 2, error: "Can't measure Chrome's own pages"),
                ]),
        ]
        for message in messages {
            let data = try JSONEncoder().encode(message)
            #expect(try JSONDecoder().decode(ChromeMessage.self, from: data) == message)
        }
        let json = #"{"type":"close","tabId":7}"#
        #expect(try JSONDecoder().decode(ChromeMessage.self, from: Data(json.utf8)) == .close(tabId: 7))
        let old = #"{"type":"hello","version":"0.1.0"}"#
        #expect(try JSONDecoder().decode(ChromeMessage.self, from: Data(old.utf8)) == .hello(version: "0.1.0"))
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(ChromeMessage.self, from: Data(#"{"type":"nope"}"#.utf8))
        }
    }
}
