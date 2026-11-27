import Foundation
import Network

/// Local WebSocket server the browser companion extension connects to.
///
/// Security model: the listener is bound to 127.0.0.1 only, and a WebSocket upgrade is accepted
/// only when its `Origin` header is exactly `chrome-extension://<extensionId>`. Browsers set
/// `Origin` themselves and web pages cannot forge it, so ordinary web content (including a page
/// that tries `new WebSocket("ws://127.0.0.1:47615")`) is refused. Non-browser local processes can
/// still fake the header; that is inherent to a localhost socket and is why the extension can only
/// list, close and measure tabs.
@MainActor
public final class ChromeBridge: ObservableObject {
    /// Fixed ID of the unpacked extension (derived from the public `key` in `extension/manifest.json`).
    public nonisolated static let extensionId = "gklcaoljioijakmfijegnoeldojflapi"
    public nonisolated static let port: UInt16 = 47615
    /// Largest message accepted from the extension.
    nonisolated static let maximumMessageSize = 8 * 1024 * 1024
    /// Longest a measurement may take before the UI is released.
    static let measureTimeout: Duration = .seconds(120)
    /// How long a new socket may stay silent before it is dropped. The extension sends `hello` on open.
    static let handshakeTimeout: Duration = .seconds(3)
    static let listenRetryDelay: Duration = .seconds(5)

    @Published public private(set) var connected = false
    @Published public private(set) var tabs: [ChromeTab] = []
    @Published public private(set) var metrics: [Int: TabMetrics] = [:]
    @Published public private(set) var measuredAt: Date?
    @Published public private(set) var measuring = false
    /// True while the listener is bound and accepting connections.
    @Published public private(set) var listening = false
    /// The port actually bound (differs from the requested one only when `port` was 0).
    @Published public private(set) var boundPort: UInt16?
    /// Extension version from the first connected browser's last `hello`.
    @Published public private(set) var extensionVersion: String?
    /// Names of the connected browsers (from `hello`), in connection-slot order.
    @Published public private(set) var browserNames: [String] = []

    private let requestedPort: UInt16
    private let queue = DispatchQueue(label: "terminator.chrome-bridge")
    private var listener: NWListener?
    private var nextConnectionId = 0
    private var pending: [Int: NWConnection] = [:]
    /// One session per connected browser, keyed by connection id.
    private var sessions: [Int: Session] = [:]
    /// Stable slot per browser id, so a browser keeps its tab-id namespace across reconnects.
    private var slots: [String: Int] = [:]

    /// State of one connected browser. Public tab ids are `slot << 32 | rawTabId` (slot 0, the first
    /// browser, keeps the raw ids), so tabs from several browsers never collide and `close` can be
    /// routed to the browser that owns the tab.
    private struct Session {
        var connection: NWConnection
        var browserId: String
        var browserName: String?
        var slot: Int
        var version: String?
        var tabs: [ChromeTab] = []
        var metrics: [Int: TabMetrics] = [:]
        var measuredAt: Date?
        var measuring = false
    }

    nonisolated static func composedId(slot: Int, tabId: Int) -> Int { slot << 32 | (tabId & 0xFFFF_FFFF) }
    nonisolated static func split(_ id: Int) -> (slot: Int, tabId: Int) { (id >> 32, id & 0xFFFF_FFFF) }
    /// Browser id used by an extension that does not send one (all such connections are "the same browser").
    nonisolated static let anonymousBrowser = "anonymous"
    private var started = false
    private var retryTask: Task<Void, Never>?
    private var measureTimeoutTask: Task<Void, Never>?

    public init(port: UInt16 = ChromeBridge.port) {
        self.requestedPort = port
    }

    // MARK: Public API

    public func start() {
        guard !started else { return }
        started = true
        startListener()
    }

    public func stop() {
        started = false
        retryTask?.cancel()
        retryTask = nil
        listener?.cancel()
        listener = nil
        listening = false
        boundPort = nil
        dropConnection()
    }

    /// Closes a tab by its (namespaced) id, on the browser that owns it.
    public func close(tabId: Int) {
        let (slot, raw) = Self.split(tabId)
        guard let session = sessions.values.first(where: { $0.slot == slot }) else { return }
        send(.close(tabId: raw), to: session.connection)
    }

    /// Asks every connected browser to measure its tabs.
    public func measure() {
        guard connected, !measuring else { return }
        for id in sessions.keys { sessions[id]?.measuring = true }
        for session in sessions.values { send(.measure, to: session.connection) }
        publish()
        measureTimeoutTask?.cancel()
        measureTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: ChromeBridge.measureTimeout)
            guard !Task.isCancelled else { return }
            self?.endMeasuring()
        }
    }

    private func endMeasuring() {
        for id in sessions.keys { sessions[id]?.measuring = false }
        measureTimeoutTask?.cancel()
        measureTimeoutTask = nil
        publish()
    }

    // MARK: Origin check

    /// The only `Origin` value an upgrade request may carry.
    nonisolated static var allowedOrigin: String { "chrome-extension://\(extensionId)" }

    nonisolated static func isAllowed(origin: String?) -> Bool {
        origin == allowedOrigin
    }

    // MARK: Listener

    private func startListener() {
        guard started, listener == nil else { return }
        let nwPort = NWEndpoint.Port(rawValue: requestedPort) ?? .any
        let params = Self.makeParameters(port: nwPort, queue: queue)
        do {
            let listener = try NWListener(using: params)
            self.listener = listener
            Self.configure(
                listener, queue: queue,
                onState: { [weak self] state, port in
                    Task { @MainActor in self?.listenerStateChanged(state, port: port) }
                },
                onConnection: { [weak self] connection in
                    Task { @MainActor in self?.adopt(connection) }
                })
        } catch {
            scheduleListenRetry()
        }
    }

    private func scheduleListenRetry() {
        guard started else { return }
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: ChromeBridge.listenRetryDelay)
            guard !Task.isCancelled else { return }
            self?.startListener()
        }
    }

    private func listenerStateChanged(_ state: NWListener.State, port: UInt16?) {
        switch state {
        case .ready:
            listening = true
            boundPort = port
        case .failed, .cancelled:
            listening = false
            boundPort = nil
            listener?.cancel()
            listener = nil
            scheduleListenRetry()  // e.g. port busy because another copy is running
        default:
            break
        }
    }

    nonisolated private static func makeParameters(port: NWEndpoint.Port, queue: DispatchQueue)
        -> NWParameters
    {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = maximumMessageSize
        ws.setClientRequestHandler(queue) { _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }?.value
            let status: NWProtocolWebSocket.Response.Status =
                isAllowed(origin: origin) ? .accept : .reject
            return NWProtocolWebSocket.Response(status: status, subprotocol: nil)
        }
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        // Loopback only: never reachable from another machine or interface.
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        params.allowLocalEndpointReuse = true
        return params
    }

    nonisolated private static func configure(
        _ listener: NWListener, queue: DispatchQueue,
        onState: @escaping @Sendable (NWListener.State, UInt16?) -> Void,
        onConnection: @escaping @Sendable (NWConnection) -> Void
    ) {
        listener.stateUpdateHandler = { [weak listener] state in
            onState(state, listener?.port?.rawValue)
        }
        listener.newConnectionHandler = { connection in onConnection(connection) }
        listener.start(queue: queue)
    }

    // MARK: Connection

    /// A connection stays "pending" until it delivers a valid message. Network.framework still
    /// hands us sockets whose upgrade was rejected (it answers 400 but does not close them), so a
    /// pending connection must never displace the active one and is dropped after a short grace period.
    private func adopt(_ newConnection: NWConnection) {
        nextConnectionId += 1
        let id = nextConnectionId
        pending[id] = newConnection
        Self.run(
            newConnection, queue: queue,
            onData: { [weak self] data in
                Task { @MainActor in self?.received(data, from: id) }
            },
            onEnd: { [weak self] in
                Task { @MainActor in self?.connectionEnded(id) }
            })
        Task { [weak self] in
            try? await Task.sleep(for: ChromeBridge.handshakeTimeout)
            self?.expirePending(id)
        }
    }

    private func expirePending(_ id: Int) {
        guard let stale = pending.removeValue(forKey: id) else { return }
        stale.cancel()
    }

    private func connectionEnded(_ id: Int) {
        pending.removeValue(forKey: id)?.cancel()
        if let session = sessions.removeValue(forKey: id) {
            session.connection.stateUpdateHandler = nil
            session.connection.cancel()
            publish()
        }
    }

    private func dropConnection() {
        for (_, c) in pending { c.cancel() }
        pending = [:]
        for (_, session) in sessions {
            session.connection.stateUpdateHandler = nil
            session.connection.cancel()
        }
        sessions = [:]
        publish()
    }

    /// Recomputes the published, aggregated state from all sessions.
    private func publish() {
        let ordered = sessions.values.sorted { $0.slot < $1.slot }
        connected = !ordered.isEmpty
        tabs = ordered.flatMap { session in
            session.tabs.map {
                ChromeTab(
                    id: Self.composedId(slot: session.slot, tabId: $0.id), windowId: $0.windowId, title: $0.title,
                    url: $0.url, active: $0.active, audible: $0.audible, discarded: $0.discarded)
            }
        }
        var merged: [Int: TabMetrics] = [:]
        for session in ordered {
            for (raw, m) in session.metrics {
                let id = Self.composedId(slot: session.slot, tabId: raw)
                merged[id] = TabMetrics(
                    tabId: id, jsHeapBytes: m.jsHeapBytes, cpuPercent: m.cpuPercent, domNodes: m.domNodes,
                    error: m.error)
            }
        }
        metrics = merged
        measuredAt = ordered.compactMap(\.measuredAt).max()
        measuring = ordered.contains { $0.measuring }
        extensionVersion = ordered.first?.version
        browserNames = ordered.compactMap(\.browserName)
        if !measuring {
            measureTimeoutTask?.cancel()
            measureTimeoutTask = nil
        }
    }

    nonisolated private static func run(
        _ connection: NWConnection, queue: DispatchQueue,
        onData: @escaping @Sendable (Data) -> Void,
        onEnd: @escaping @Sendable () -> Void
    ) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled: onEnd()
            default: break
            }
        }
        connection.start(queue: queue)
        receiveLoop(connection, onData: onData, onEnd: onEnd)
    }

    nonisolated private static func receiveLoop(
        _ connection: NWConnection,
        onData: @escaping @Sendable (Data) -> Void,
        onEnd: @escaping @Sendable () -> Void
    ) {
        connection.receiveMessage { data, context, _, error in
            if error != nil {
                connection.cancel()
                onEnd()
                return
            }
            let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                as? NWProtocolWebSocket.Metadata
            if meta?.opcode == .close {
                connection.cancel()
                onEnd()
                return
            }
            if let data, !data.isEmpty { onData(data) }
            receiveLoop(connection, onData: onData, onEnd: onEnd)
        }
    }

    // MARK: Messages

    private func received(_ data: Data, from id: Int) {
        guard let message = try? JSONDecoder().decode(ChromeMessage.self, from: data) else { return }
        if sessions[id] == nil {
            // First valid message from a pending connection: it becomes a session. A browser that
            // reconnects (same browser id) replaces its own older session; other browsers coexist.
            guard let promoted = pending.removeValue(forKey: id) else { return }
            var browserId = Self.anonymousBrowser
            if case .hello(_, let announced?, _) = message, !announced.isEmpty { browserId = announced }
            sessions[id] = Session(connection: promoted, browserId: browserId, slot: slot(for: browserId))
            dropOtherSessions(ofBrowser: browserId, keeping: id)
        }
        switch message {
        case .hello(let version, let browser, let browserName):
            sessions[id]?.version = version
            sessions[id]?.browserName = browserName
            if let browser, !browser.isEmpty, browser != sessions[id]?.browserId {
                // A hello after other traffic names the browser late: re-key and dedupe.
                sessions[id]?.browserId = browser
                sessions[id]?.slot = slot(for: browser)
                dropOtherSessions(ofBrowser: browser, keeping: id)
            }
        case .tabs(let newTabs):
            let live = Set(newTabs.map(\.id))
            let kept = (sessions[id]?.metrics ?? [:]).filter { live.contains($0.key) }
            sessions[id]?.tabs = newTabs
            sessions[id]?.metrics = kept
        case .metrics(let at, let results):
            sessions[id]?.metrics = Dictionary(results.map { ($0.tabId, $0) }, uniquingKeysWith: { _, last in last })
            sessions[id]?.measuredAt = Date(timeIntervalSince1970: at / 1000)  // JS Date.now() is milliseconds
            sessions[id]?.measuring = false
        case .ping, .close, .measure:
            break
        }
        publish()
    }

    private func slot(for browserId: String) -> Int {
        if let existing = slots[browserId] { return existing }
        let next = (slots.values.max() ?? -1) + 1
        slots[browserId] = next
        return next
    }

    private func dropOtherSessions(ofBrowser browserId: String, keeping keep: Int) {
        for (other, session) in sessions where other != keep && session.browserId == browserId {
            session.connection.stateUpdateHandler = nil
            session.connection.cancel()
            sessions[other] = nil
        }
    }

    private func send(_ message: ChromeMessage, to connection: NWConnection) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(
            content: data, contentContext: context, isComplete: true,
            completion: .contentProcessed({ _ in }))
    }
}
