import Darwin
import Foundation

public struct ThermalStatus: Sendable {
    public let state: ProcessInfo.ThermalState
    /// Average CPU die temperature in °C; nil when the private sensor API is unavailable.
    public let cpuTemperatureC: Double?

    public var label: String {
        switch state {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Hot"
        case .critical: "Critical"
        @unknown default: "Normal"
        }
    }

    public init(state: ProcessInfo.ThermalState, cpuTemperatureC: Double?) {
        self.state = state
        self.cpuTemperatureC = cpuTemperatureC
    }
}

public enum ThermalReader {
    public static func read() -> ThermalStatus {
        ThermalStatus(state: ProcessInfo.processInfo.thermalState, cpuTemperatureC: cpuTemperature())
    }

    // MARK: - Best-effort sensor read (private IOHIDEventSystemClient API, resolved at runtime)

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    private typealias SetMatchingFn = @convention(c) (AnyObject, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    private typealias CopyEventFn = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    private typealias GetFloatFn = @convention(c) (AnyObject, Int32) -> Double
    private typealias CopyPropertyFn = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?

    private static let temperatureEventType: Int64 = 15  // kIOHIDEventTypeTemperature

    /// Average of the Apple Silicon `tdie` (CPU die) sensors; nil on any failure.
    static func cpuTemperature() -> Double? {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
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
        else { return nil }

        let matching: [String: Int] = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5]  // temperature sensors
        _ = setMatching(client, matching as CFDictionary)
        guard let services = copyServices(client)?.takeRetainedValue() else { return nil }

        var readings: [Double] = []
        for index in 0..<CFArrayGetCount(services) {
            let service = unsafeBitCast(CFArrayGetValueAtIndex(services, index), to: AnyObject.self)
            guard let product = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String,
                  product.localizedCaseInsensitiveContains("tdie"),
                  let event = copyEvent(service, temperatureEventType, 0, 0)?.takeRetainedValue()
            else { continue }
            let value = getFloat(event, Int32(temperatureEventType << 16))
            if value > 0, value < 150 { readings.append(value) }
        }
        guard !readings.isEmpty else { return nil }
        return readings.reduce(0, +) / Double(readings.count)
    }
}
