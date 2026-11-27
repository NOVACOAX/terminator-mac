import Foundation
import IOKit

/// The GPU's load and memory, from the `IOAccelerator` service's `PerformanceStatistics` (public IOKit,
/// no special permission). macOS does not label a GPU temperature sensor, so none is reported.
public struct GPUStatus: Sendable, Equatable {
    /// e.g. "Apple M5".
    public var model: String?
    public var cores: Int?
    /// Share of time the GPU was busy, 0...100.
    public var utilization: Double
    /// Busy time of the shading (renderer) and geometry (tiler) parts, 0...100, when reported.
    public var renderer: Double?
    public var tiler: Double?
    /// Memory the GPU is using right now (shared with the CPU on Apple silicon).
    public var memoryInUse: UInt64?

    public init(
        model: String? = nil, cores: Int? = nil, utilization: Double, renderer: Double? = nil, tiler: Double? = nil,
        memoryInUse: UInt64? = nil
    ) {
        self.model = model
        self.cores = cores
        self.utilization = utilization
        self.renderer = renderer
        self.tiler = tiler
        self.memoryInUse = memoryInUse
    }
}

public enum GPUReader {
    /// The busiest GPU (Macs with several report one entry each); nil when none reports statistics.
    public static func read() -> GPUStatus? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var found: [GPUStatus] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = props?.takeRetainedValue() as? [String: Any],
                  let status = parse(dict) else { continue }
            found.append(status)
        }
        return found.max { $0.utilization < $1.utilization }
    }

    /// Builds a status from an accelerator's registry properties; nil without `PerformanceStatistics`.
    static func parse(_ properties: [String: Any]) -> GPUStatus? {
        guard let stats = properties["PerformanceStatistics"] as? [String: Any],
              let utilization = number(stats["Device Utilization %"]) else { return nil }
        return GPUStatus(
            model: properties["model"] as? String,
            cores: number(properties["gpu-core-count"]).map { Int($0) },
            utilization: min(max(utilization, 0), 100),
            renderer: number(stats["Renderer Utilization %"]),
            tiler: number(stats["Tiler Utilization %"]),
            memoryInUse: number(stats["In use system memory"]).map { UInt64(max($0, 0)) })
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }
}
