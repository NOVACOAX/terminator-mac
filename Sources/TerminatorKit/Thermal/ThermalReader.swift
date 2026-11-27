import Darwin
import Foundation

public struct ThermalStatus: Sendable {
    public let state: ProcessInfo.ThermalState
    /// Hottest CPU die sensor in °C (what most monitoring apps call "CPU temperature"); nil when the
    /// private sensor API is unavailable.
    public let cpuTemperatureC: Double?
    /// Average of all CPU die sensors in °C. Lower than the hottest one, since idle cores and the
    /// efficiency cluster pull it down.
    public let cpuAverageC: Double?

    public var label: String {
        switch state {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Critical"
        @unknown default: "Normal"
        }
    }

    public init(state: ProcessInfo.ThermalState, cpuTemperatureC: Double?, cpuAverageC: Double? = nil) {
        self.state = state
        self.cpuTemperatureC = cpuTemperatureC
        self.cpuAverageC = cpuAverageC
    }
}

public enum ThermalReader {
    public static func read() -> ThermalStatus {
        let die = summarize(sensorReadings())
        return ThermalStatus(
            state: ProcessInfo.processInfo.thermalState, cpuTemperatureC: die?.hottest, cpuAverageC: die?.average)
    }

    /// Hottest and average of the CPU die (`tdie`) sensors among `readings`; implausible values (an unused
    /// sensor can report -9000) are ignored. Nil when there are none.
    static func summarize(_ readings: [(name: String, celsius: Double)]) -> (hottest: Double, average: Double)? {
        let die = readings.filter { $0.name.localizedCaseInsensitiveContains("tdie") && $0.celsius > 0 && $0.celsius < 150 }
            .map(\.celsius)
        guard let hottest = die.max() else { return nil }
        return (hottest, die.reduce(0, +) / Double(die.count))
    }

    // MARK: - Best-effort sensor read (private IOHIDEventSystemClient API, resolved at runtime)

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double
    private typealias CopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?

    private static let temperatureEventType: Int64 = 15  // kIOHIDEventTypeTemperature

    /// Every temperature sensor's product name and reading; empty on any failure.
    static func sensorReadings() -> [(name: String, celsius: Double)] {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return [] }
        func symbol<T>(_ name: String, as _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let create = symbol("IOHIDEventSystemClientCreate", as: CreateFn.self),
              let setMatching = symbol("IOHIDEventSystemClientSetMatching", as: SetMatchingFn.self),
              let copyServices = symbol("IOHIDEventSystemClientCopyServices", as: CopyServicesFn.self),
              let copyEvent = symbol("IOHIDServiceClientCopyEvent", as: CopyEventFn.self),
              let getFloat = symbol("IOHIDEventGetFloatValue", as: GetFloatFn.self),
              let copyProperty = symbol("IOHIDServiceClientCopyProperty", as: CopyPropertyFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue()
        else { return [] }

        let matching: [String: Int] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]  // temperature sensors
        _ = setMatching(client, matching as CFDictionary)
        guard let services = copyServices(client)?.takeRetainedValue() else { return [] }

        var readings: [(name: String, celsius: Double)] = []
        for index in 0..<CFArrayGetCount(services) {
            let service = unsafeBitCast(CFArrayGetValueAtIndex(services, index), to: AnyObject.self)
            guard let product = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                  let event = copyEvent(service, temperatureEventType, 0, 0)?.takeRetainedValue()
            else { continue }
            readings.append((product, getFloat(event, Int32(temperatureEventType << 16))))
        }
        return readings
    }
}
