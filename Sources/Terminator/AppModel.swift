import Foundation
import Observation
import TerminatorKit

enum Section: String, CaseIterable, Identifiable {
    case overview, chrome, vscode, claude, ports, sleep, runs, other, settings
    var id: String { rawValue }
}

typealias CaffeinateItem = (process: ProcessSnapshot, args: CaffeinateArgs, origin: CaffeinateOrigin)

/// Everything one refresh gathers. Built off the main actor, published on it.
struct Snapshot: Sendable {
    var processes: [ClassifiedProcess]
    var ports: (listening: [ListeningPort], connections: [SocketConnection])?
    var assertions: [PowerAssertion]
    var caffeinates: [CaffeinateItem]
    var sleepStates: [SleepSessionState]
    var runs: [RunRecord]
    var thermal: ThermalStatus?
    var system: SystemStats
    var gpu: GPUStatus?
}

@MainActor @Observable
final class AppModel {
    var processes: [ClassifiedProcess] = []
    var ports: [ListeningPort] = []
    var connections: [SocketConnection] = []
    /// False until the first port scan finishes, so the UI does not claim nothing is listening.
    var portsScanned = false
    var netBytes: [Int32: (UInt64, UInt64)] = [:]
    var assertions: [PowerAssertion] = []
    var caffeinates: [CaffeinateItem] = []
    var sleepStates: [SleepSessionState] = []
    var runs: [RunRecord] = []
    var thermal = ThermalStatus(state: ProcessInfo.processInfo.thermalState, cpuTemperatureC: nil)
    var system = SystemStats()
    var gpu: GPUStatus?
    var settings = TerminatorSettings.load() {
        didSet { if settings != oldValue { try? settings.save() } }
    }
    @ObservationIgnored let notifier = Notifier()
    @ObservationIgnored private var policy = NotificationPolicy()
    @ObservationIgnored let chrome = ChromeBridge()
    var selectedSection: Section = .overview {
        didSet { if selectedSection != oldValue { refresh(); startNetLoop() } }
    }
    var windowVisible = false {
        didSet { if windowVisible != oldValue { refresh(); startNetLoop() } }
    }
    /// True while the menu bar popover is on screen (it wants fresh data too).
    var popoverVisible = false
    /// Bumped to ask the always-alive menu bar label to open the main window.
    var windowRequests = 0
    /// Bumped to ask the menu bar label to open the setup window.
    var setupRequests = 0

    // Indexes rebuilt on every publish. Observed like `processes`: a view that reads memory or CPU through them
    // (menu bar culprits, Runs rows) must redraw when they change, or it keeps showing old numbers.
    private(set) var processIndex: [Int32: ClassifiedProcess] = [:]
    /// Processes grouped by `parentGroupPid`.
    private(set) var members: [Int32: [ClassifiedProcess]] = [:]
    private(set) var processesByParent: [Int32: [ClassifiedProcess]] = [:]
    /// Pids Terminator must never offer to kill: the chain that launched it.
    @ObservationIgnored let protectedPids = Set(ProcessTree.ancestorPids(of: getpid()))

    @ObservationIgnored private let sampler = ProcessSampler()
    @ObservationIgnored private let systemReader = SystemStatsReader()
    @ObservationIgnored private let runStore = RunStore()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var lastThermal = Date.distantPast
    @ObservationIgnored private var lastPortScan = Date.distantPast
    @ObservationIgnored private var netTask: Task<Void, Never>?

    init() {
        notifier.onAction = { [weak self] action in self?.performIfStillValid(action) }
        notifier.activate()
        chrome.start()
        startLoop()
    }

    // MARK: Refresh loop

    private var interval: Double {
        (windowVisible || popoverVisible) ? max(settings.refreshSeconds, 1) : 10
    }

    private var wantsPorts: Bool {
        windowVisible && (selectedSection == .overview || selectedSection == .ports)
    }

    /// Restarts the loop, which refreshes immediately.
    func refresh() {
        startLoop()
    }

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                try? await Task.sleep(for: .seconds(self.interval))
            }
        }
    }

    private func tick() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let now = Date()
        // Port scans walk every fd of every process: on the Overview they run at half rate.
        let scanPorts = wantsPorts && (selectedSection == .ports || now.timeIntervalSince(lastPortScan) >= 3.9)
        if scanPorts { lastPortScan = now }
        let readThermal = now.timeIntervalSince(lastThermal) > 9.9
        let sampler = sampler, reader = systemReader, store = runStore
        let snapshot = await Task.detached(priority: .utility) {
            Collector.collect(
                sampler: sampler, systemReader: reader, runStore: store, now: now,
                scanPorts: scanPorts, readThermal: readThermal)
        }.value
        guard !Task.isCancelled else { return }
        publish(snapshot, now: now, readThermal: readThermal)

    }

    private func publish(_ s: Snapshot, now: Date, readThermal: Bool) {
        processes = s.processes
        processIndex = Dictionary(s.processes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        members = Dictionary(grouping: s.processes.filter { $0.parentGroupPid != nil }, by: { $0.parentGroupPid! })
        processesByParent = Dictionary(grouping: s.processes, by: { $0.sample.snapshot.ppid })
        if let ports = s.ports {
            self.ports = ports.listening
            connections = ports.connections
            portsScanned = true
        }
        assertions = s.assertions
        caffeinates = s.caffeinates
        sleepStates = s.sleepStates
        runs = s.runs
        if let thermal = s.thermal {
            self.thermal = thermal
            lastThermal = now
        }
        system = s.system
        gpu = s.gpu
        evaluateNotifications(now: now)
    }

    func completeSetup() {
        if !settings.setupCompleted { settings.setupCompleted = true }
    }

    // MARK: Notifications

    /// `TERMINATOR_DEBUG_HOT=fair` makes "warm" count as hot, `=always` makes everything hot.
    /// Only for checking the notification flow by hand.
    private var thermalForPolicy: ThermalStatus {
        let debug = ProcessInfo.processInfo.environment["TERMINATOR_DEBUG_HOT"]
        let hot = debug == "always" || (debug == "fair" && thermal.state == .fair)
        return hot ? ThermalStatus(state: .serious, cpuTemperatureC: thermal.cpuTemperatureC, cpuAverageC: thermal.cpuAverageC) : thermal
    }

    private func evaluateNotifications(now: Date) {
        let lingering: [(target: ProcessTarget, description: String, runningFor: TimeInterval)] = caffeinates.compactMap { item in
            if case .claudeSession(_, let alive, _) = item.origin, alive { return nil }
            let a = item.args
            // A caffeinate with a timeout, a watched pid or a command of its own ends by itself.
            guard a.timeoutSeconds == nil, a.waitPid == nil, a.command == nil,
                  case .allowed = permission(for: item.process) else { return nil }
            return (
                ProcessTarget(pid: item.process.pid, startTime: item.process.startTime),
                a.plainDescription, now.timeIntervalSince(item.process.startTime))
        }
        let pending = policy.evaluate(
            now: now, thermal: thermalForPolicy, topCulprit: topCulprits(limit: 1).first,
            lingeringCaffeinates: lingering, settings: settings)
        for n in pending { notifier.deliver(n) }
    }

    /// The notification action handler: re-checks that the target is still the same live process
    /// (or tab) before acting.
    func performIfStillValid(_ action: CulpritAction) {
        switch action {
        case .kill(let t), .endCaffeinate(let t):
            guard ProcessTree.isRunning(pid: t.pid) else { return }
        case .closeTab(let id):
            guard chrome.connected, chrome.tabs.contains(where: { $0.id == id }) else { return }
        }
        perform(action)
    }

    // MARK: Network bytes (nettop is expensive: only while Ports is on screen)

    private func startNetLoop() {
        netTask?.cancel()
        guard windowVisible, selectedSection == .ports else { return }
        netTask = Task { [weak self] in
            while !Task.isCancelled {
                let bytes = await NettopRunner.run()
                guard !Task.isCancelled, let self else { return }
                self.netBytes = bytes.mapValues { ($0.bytesIn, $0.bytesOut) }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: Actions

    @discardableResult
    func kill(_ target: ProcessTarget) -> KillResult {
        let result = Killer.terminate(target)
        scheduleRefresh()
        return result
    }

    @discardableResult
    func forceKill(_ target: ProcessTarget) -> KillResult {
        let result = Killer.forceKill(target)
        scheduleRefresh()
        return result
    }

    func closeTab(_ id: Int) {
        chrome.close(tabId: id)
    }

    func perform(_ action: CulpritAction) {
        switch action {
        case .kill(let t), .endCaffeinate(let t): kill(t)
        case .closeTab(let id): closeTab(id)
        }
    }

    private func scheduleRefresh() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            self?.refresh()
        }
    }

    func permission(for p: ClassifiedProcess) -> KillPermission {
        Killer.permission(for: p.sample.snapshot, protectedPids: protectedPids)
    }

    func permission(for s: ProcessSnapshot) -> KillPermission {
        Killer.permission(for: s, protectedPids: protectedPids)
    }

    // MARK: Derived

    nonisolated static func score(_ p: ClassifiedProcess) -> Double {
        Double(p.sample.snapshot.physFootprint) / 1_073_741_824 + p.sample.cpuPercent / 50
    }

    nonisolated static func tabScore(_ m: TabMetrics) -> Double {
        Double(m.jsHeapBytes ?? 0) / 1_073_741_824 + (m.cpuPercent ?? 0) / 50
    }

    func processes(in family: AppFamily) -> [ClassifiedProcess] {
        processes.filter { $0.family == family }
    }

    /// The processes most likely to be heating the Mac, worst first. Measured tabs replace their
    /// renderer processes when the extension has measured them.
    func topCulprits(limit: Int) -> [Culprit] {
        var scored: [(Double, Culprit)] = []
        let measuredTabs = chrome.connected && !chrome.metrics.isEmpty
        for p in processes {
            if measuredTabs, p.role == .chromeRenderer { continue }
            guard case .allowed = permission(for: p) else { continue }
            let s = Self.score(p)
            guard s >= 0.1 else { continue }
            let snap = p.sample.snapshot
            scored.append((
                s,
                Culprit(
                    key: "\(snap.pid)-\(Int(snap.startTime.timeIntervalSince1970))", title: p.fullTitle,
                    action: .kill(ProcessTarget(pid: snap.pid, startTime: snap.startTime)),
                    memory: p.footprint, cpu: p.cpu)))
        }
        if measuredTabs {
            for tab in chrome.tabs {
                guard let m = chrome.metrics[tab.id], m.error == nil else { continue }
                let s = Self.tabScore(m)
                guard s >= 0.1 else { continue }
                scored.append((
                    s,
                    Culprit(key: "tab-\(tab.id)", title: "Tab: \(tab.title.isEmpty ? Format.domain(tab.url) : tab.title)",
                            action: .closeTab(tab.id), memory: m.jsHeapBytes, cpu: m.cpuPercent)))
            }
        }
        return scored.sorted { $0.0 > $1.0 }.prefix(limit).map(\.1)
    }

    /// Distinct owners of notable (non-system) sleep assertions.
    var notableBlockerPids: [Int32] {
        var seen = Set<Int32>()
        return assertions.filter(\.isNotable).compactMap { seen.insert($0.pid).inserted ? $0.pid : nil }
    }

    var sleepBlockerCount: Int { notableBlockerPids.count }

    func displayName(ofPid pid: Int32, fallback: String) -> String {
        guard let p = processIndex[pid] else { return fallback }
        return p.family == .other ? p.displayName : p.appName
    }
}

// MARK: - Collection (off the main actor)

enum Collector {
    static func collect(
        sampler: ProcessSampler, systemReader: SystemStatsReader, runStore: RunStore, now: Date,
        scanPorts: Bool, readThermal: Bool
    ) -> Snapshot {
        let processes = ProcessClassifier.classify(sampler.sample())

        var ports: (listening: [ListeningPort], connections: [SocketConnection])?
        if scanPorts {
            let uid = getuid()
            let skipped: Set<ProcessRole> = [.chromeRenderer, .chromeGPU, .vscodeWindow, .vscodeGPU]
            let pids = processes.filter { $0.sample.snapshot.uid == uid && !skipped.contains($0.role) }.map(\.id)
            ports = PortScanner.scan(pids: pids)
        }

        let states = SleepStateStore().all()
        let caffeinates: [CaffeinateItem] = processes.compactMap { p in
            let s = p.sample.snapshot
            guard s.name == "caffeinate", s.uid == getuid() else { return nil }
            return (
                s, CaffeinateArgs(arguments: s.arguments),
                CaffeinateTracer.origin(caffeinate: s, states: states, now: now))
        }

        runStore.prune(now: now, isAlive: { ProcessTree.isRunning(pid: $0) })

        return Snapshot(
            processes: processes, ports: ports, assertions: PowerAssertions.read(), caffeinates: caffeinates,
            sleepStates: states, runs: runStore.list(), thermal: readThermal ? ThermalReader.read() : nil,
            system: systemReader.read(), gpu: GPUReader.read())
    }
}

enum NettopRunner {
    static func run() async -> [Int32: (bytesIn: UInt64, bytesOut: UInt64)] {
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
            process.arguments = ["-P", "-L", "1", "-J", "bytes_in,bytes_out", "-x"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return [:] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return NettopParser.parse(String(decoding: data, as: UTF8.self))
        }.value
    }
}

// MARK: - ClassifiedProcess conveniences

extension ClassifiedProcess {
    var snapshot: ProcessSnapshot { sample.snapshot }
    var target: ProcessTarget { ProcessTarget(pid: snapshot.pid, startTime: snapshot.startTime) }
    var footprint: UInt64 { snapshot.physFootprint }
    var cpu: Double { sample.cpuPercent }

    /// "Renderer · Google Chrome" unless the name already says it.
    var fullTitle: String {
        family == .other || displayName.localizedCaseInsensitiveContains(appName)
            ? displayName : "\(displayName) · \(appName)"
    }
}
