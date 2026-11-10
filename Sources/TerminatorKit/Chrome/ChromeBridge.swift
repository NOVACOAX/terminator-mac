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
    /// Extension version from its last `hello`.
    @Published public private(set) var extensionVersion: String?

    private let requestedPort: UInt16
    private let queue = DispatchQueue(label: "terminator.chrome-bridge")
    private var listener: NWListener?
    private var connection: NWConnection?
    private var nextConnectionId = 0
    private var activeId: Int?
    private var pending: [Int: NWConnection] = [:]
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

    public func close(tabId: Int) {
        send(.close(tabId: tabId))
    }

    public func measure() {
        guard connected, !measuring else { return }
        measuring = true
        send(.measure)
        measureTimeoutTask?.cancel()
        measureTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: ChromeBridge.measureTimeout)
            guard !Task.isCancelled else { return }
            self?.measuring = false
        }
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
        if id == activeId { dropActive() }
    }

    private func dropActive() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        activeId = nil
        connected = false
        tabs = []
        metrics = [:]
        measuredAt = nil
        measuring = false
        extensionVersion = nil
        measureTimeoutTask?.cancel()
        measureTimeoutTask = nil
    }

    private func dropConnection() {
        for (_, c) in pending { c.cancel() }
        pending = [:]
        dropActive()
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
        if id != activeId {
            // First valid message from a pending connection: it becomes the active one, and a
            // newer extension session replaces the older.
            guard let promoted = pending.removeValue(forKey: id) else { return }
            dropActive()
            connection = promoted
            activeId = id
            connected = true
        }
        switch message {
        case .hello(let version):
            extensionVersion = version
        case .tabs(let newTabs):
            tabs = newTabs
            let live = Set(newTabs.map(\.id))
            metrics = metrics.filter { live.contains($0.key) }
        case .metrics(let at, let results):
            metrics = Dictionary(results.map { ($0.tabId, $0) }, uniquingKeysWith: { _, last in last })
            measuredAt = Date(timeIntervalSince1970: at / 1000)  // JS Date.now() is milliseconds
            measuring = false
            measureTimeoutTask?.cancel()
            measureTimeoutTask = nil
        case .ping, .close, .measure:
            break
        }
    }

    private func send(_ message: ChromeMessage) {
        guard let connection, let data = try? JSONEncoder().encode(message) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [meta])
        connection.send(
            content: data, contentContext: context, isComplete: true,
            completion: .contentProcessed({ _ in }))
    }
}
