import Foundation
import Metal
import IOKit

/// The parts of this Mac that decide which models fit and how fast they write.
struct Hardware: Equatable {
    let chip: String
    let memory: Int64
    /// How much memory Metal lets the GPU use comfortably.
    let gpuMemory: Int64
    /// Memory bandwidth in GB/s, or nil for a chip that is not in the table.
    let bandwidth: Double?

    static let current: Hardware = {
        let chip = sysctlString("machdep.cpu.brand_string") ?? "Unknown chip"
        let memory = Int64(ProcessInfo.processInfo.physicalMemory)
        let gpu = MTLCreateSystemDefaultDevice().map { Int64($0.recommendedMaxWorkingSetSize) } ?? memory * 2 / 3
        return Hardware(chip: chip, memory: memory, gpuMemory: gpu,
                        bandwidth: bandwidth(chip: chip, gpuCores: gpuCores()))
    }()

    /// Apple's published figures. Some Max chips come in two versions with
    /// different bandwidth, told apart by their number of GPU cores.
    static func bandwidth(chip: String, gpuCores: Int?) -> Double? {
        let name = chip.replacingOccurrences(of: "Apple ", with: "")
        let split: (limit: Int, lower: Double, upper: Double)? = switch name {
        case "M3 Max": (30, 300, 400)
        case "M4 Max": (32, 410, 546)
        case "M5 Max": (32, 460, 614)
        default: nil
        }
        if let split {
            guard let gpuCores else { return nil }
            return gpuCores <= split.limit ? split.lower : split.upper
        }
        let table: [String: Double] = [
            "M1": 68, "M1 Pro": 200, "M1 Max": 400, "M1 Ultra": 800,
            "M2": 100, "M2 Pro": 200, "M2 Max": 400, "M2 Ultra": 800,
            "M3": 100, "M3 Pro": 150, "M3 Ultra": 819,
            "M4": 120, "M4 Pro": 273,
            "M5": 153, "M5 Pro": 307,
        ]
        return table[name]
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func gpuCores() -> Int? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)
        return (value?.takeRetainedValue() as? NSNumber)?.intValue
    }
}

/// Whether a model fits in this Mac's memory.
enum Fit: Int, Comparable {
    case great, tight, tooBig

    static func < (a: Fit, b: Fit) -> Bool { a.rawValue < b.rawValue }

    var title: String {
        switch self {
        case .great: "Runs great"
        case .tight: "Runs, but close other apps"
        case .tooBig: "Too big for this Mac"
        }
    }

    var symbol: String {
        switch self {
        case .great: "checkmark.circle.fill"
        case .tight: "exclamationmark.circle.fill"
        case .tooBig: "xmark.octagon.fill"
        }
    }
}

enum Estimate {
    /// The context used unless the user chooses otherwise.
    static let defaultContext = 8192
    static let contextChoices = [2048, 4096, 8192, 16384, 32768, 65536, 131072, 262144]

    /// Engine, work buffers and tokenizer, on top of weights and cache.
    static let overhead: Int64 = 600_000_000

    static func context(limit: Int, modelMaximum: Int) -> Int {
        max(1, min(limit, modelMaximum))
    }

    /// Memory needed while writing: weights, the cache of the text read so far
    /// (16-bit keys and values) and overhead.
    static func memory(weights: Int64, traits: ModelTraits, contextLimit: Int) -> Int64 {
        let context = context(limit: contextLimit, modelMaximum: traits.contextLength)
        let cache = Int64(traits.cacheLayers) * Int64(context) * Int64(traits.cacheHeads)
            * Int64(traits.keyLength + traits.valueLength) * 2
        return weights + cache + overhead
    }

    static func fit(required: Int64, hardware: Hardware) -> Fit {
        // "Comfortable" leaves room for the system and a few other apps.
        let comfortable = min(Double(hardware.gpuMemory) * 0.8, Double(hardware.memory) * 0.6)
        if Double(required) <= comfortable { return .great }
        if required <= min(hardware.gpuMemory, hardware.memory - 2_000_000_000) { return .tight }
        return .tooBig
    }

    // Calibrated on an Apple M5 (8 GPU cores); see Decisions in the project notes.
    static let efficiency = 0.75
    static let secondsPerTokenOverhead = 0.002

    /// Writing speed: each word means reading the active weights once from memory.
    static func speed(weights: Int64, activeFraction: Double, hardware: Hardware) -> Double? {
        guard let bandwidth = hardware.bandwidth, weights > 0 else { return nil }
        let reading = Double(weights) * activeFraction / (bandwidth * 1e9 * efficiency)
        return 1 / (reading + secondsPerTokenOverhead)
    }
}
