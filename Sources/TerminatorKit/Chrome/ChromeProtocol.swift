import Foundation

/// One browser tab as reported by the companion extension.
public struct ChromeTab: Codable, Sendable, Hashable, Identifiable {
    public let id: Int
    public let windowId: Int
    public let title: String
    public let url: String
    public let active: Bool
    public let audible: Bool
    public let discarded: Bool

    public init(
        id: Int, windowId: Int, title: String, url: String,
        active: Bool, audible: Bool, discarded: Bool
    ) {
        self.id = id
        self.windowId = windowId
        self.title = title
        self.url = url
        self.active = active
        self.audible = audible
        self.discarded = discarded
    }
}

/// Per-tab measurement taken on demand through `chrome.debugger`.
public struct TabMetrics: Codable, Sendable, Hashable {
    public let tabId: Int
    public let jsHeapBytes: UInt64?
    public let cpuPercent: Double?
    public let domNodes: Int?
    /// Set when the tab could not be measured, e.g. "Can't measure Chrome's own pages".
    public let error: String?

    public init(
        tabId: Int, jsHeapBytes: UInt64? = nil, cpuPercent: Double? = nil,
        domNodes: Int? = nil, error: String? = nil
    ) {
        self.tabId = tabId
        self.jsHeapBytes = jsHeapBytes
        self.cpuPercent = cpuPercent
        self.domNodes = domNodes
        self.error = error
    }
}

/// JSON messages exchanged with the extension, discriminated by a `type` field.
public enum ChromeMessage: Codable, Sendable, Equatable {
    // extension -> app
    /// `browser` is a random per-install id and `browserName` a brand such as "Brave"; both are optional so
    /// an older extension still works (it is then treated as one anonymous browser).
    case hello(version: String, browser: String? = nil, browserName: String? = nil)
    case tabs([ChromeTab])
    case metrics(measuredAt: Double, results: [TabMetrics])
    case ping
    // app -> extension
    case close(tabId: Int)
    case measure

    private enum CodingKeys: String, CodingKey {
        case type, version, browser, browserName, tabs, measuredAt, results, tabId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "hello":
            self = .hello(
                version: try c.decode(String.self, forKey: .version),
                browser: try c.decodeIfPresent(String.self, forKey: .browser),
                browserName: try c.decodeIfPresent(String.self, forKey: .browserName))
        case "tabs": self = .tabs(try c.decode([ChromeTab].self, forKey: .tabs))
        case "metrics":
            self = .metrics(
                measuredAt: try c.decode(Double.self, forKey: .measuredAt),
                results: try c.decode([TabMetrics].self, forKey: .results))
        case "ping": self = .ping
        case "close": self = .close(tabId: try c.decode(Int.self, forKey: .tabId))
        case "measure": self = .measure
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: c, debugDescription: "Unknown message type \(type)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .hello(let version, let browser, let browserName):
            try c.encode("hello", forKey: .type)
            try c.encode(version, forKey: .version)
            try c.encodeIfPresent(browser, forKey: .browser)
            try c.encodeIfPresent(browserName, forKey: .browserName)
        case .tabs(let tabs):
            try c.encode("tabs", forKey: .type)
            try c.encode(tabs, forKey: .tabs)
        case .metrics(let measuredAt, let results):
            try c.encode("metrics", forKey: .type)
            try c.encode(measuredAt, forKey: .measuredAt)
            try c.encode(results, forKey: .results)
        case .ping:
            try c.encode("ping", forKey: .type)
        case .close(let tabId):
            try c.encode("close", forKey: .type)
            try c.encode(tabId, forKey: .tabId)
        case .measure:
            try c.encode("measure", forKey: .type)
        }
    }
}
