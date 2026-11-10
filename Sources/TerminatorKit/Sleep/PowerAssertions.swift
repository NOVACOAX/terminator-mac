import Darwin
import Foundation
import IOKit.pwr_mgt

public struct PowerAssertion: Sendable, Hashable, Identifiable {
    public let pid: Int32
    public let processName: String
    public let type: String
    public let name: String
    public let details: String?
    public let since: Date?
    public let onBehalfOfPid: Int32?

    public var id: String { "\(pid)-\(type)-\(name)" }

    /// A sleep-preventing assertion worth showing the user (not one of the system's own).
    public var isNotable: Bool {
        Self.notableTypes.contains(type) && !Self.systemProcesses.contains(processName)
    }

    static let notableTypes: Set<String> = [
        "PreventUserIdleSystemSleep", "PreventSystemSleep", "NoIdleSleepAssertion", "PreventUserIdleDisplaySleep",
    ]
    static let systemProcesses: Set<String> = ["powerd", "WindowServer", "sharingd", "kernel_task"]

    public init(
        pid: Int32, processName: String, type: String, name: String,
        details: String? = nil, since: Date? = nil, onBehalfOfPid: Int32? = nil
    ) {
        self.pid = pid
        self.processName = processName
        self.type = type
        self.name = name
        self.details = details
        self.since = since
        self.onBehalfOfPid = onBehalfOfPid
    }
}

public enum PowerAssertions {
    /// Every power assertion currently held, via `IOPMCopyAssertionsByProcess`.
    public static func read() -> [PowerAssertion] {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let dict = raw?.takeRetainedValue() else {
            return []
        }
        guard let byPid = dict as? [NSNumber: [[String: Any]]] else { return [] }
        var result: [PowerAssertion] = []
        for (pidNumber, assertions) in byPid {
            let pid = pidNumber.int32Value
            for item in assertions {
                guard let type = item["AssertType"] as? String else { continue }
                let processName =
                    (item["Process Name"] as? String) ?? ProcessTree.processName(of: pid) ?? "pid \(pid)"
                result.append(
                    PowerAssertion(
                        pid: pid, processName: processName, type: type,
                        name: (item["AssertName"] as? String) ?? "",
                        details: (item["Details"] as? String) ?? (item["HumanReadableReason"] as? String),
                        since: item["AssertStartWhen"] as? Date,
                        onBehalfOfPid: (item["AssertionOnBehalfOfPID"] as? NSNumber)?.int32Value))
            }
        }
        return result.sorted { ($0.pid, $0.type, $0.name) < ($1.pid, $1.type, $1.name) }
    }
}
