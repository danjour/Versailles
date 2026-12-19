import Darwin
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Supplies local hardware information for onboarding decisions.
public struct MacHardwareProfileProvider: HardwareProfileProvider, Sendable {
    public init() {}

    public func current() async -> HardwareInfo {
        let architecture = Self.sysctlString("hw.machine") ?? "unknown"
        let chip = Self.sysctlString("machdep.cpu.brand_string") ?? Self.sysctlString("hw.model") ?? "unknown"
        let memory = Self.sysctlUInt64("hw.memsize") ?? UInt64(ProcessInfo.processInfo.physicalMemory)
        let performanceCores = Self.sysctlInt("hw.perflevel0.physicalcpu")
        let efficiencyCores = Self.sysctlInt("hw.perflevel1.physicalcpu")
        let version = ProcessInfo.processInfo.operatingSystemVersion

        return HardwareInfo(
            chip: chip,
            architecture: architecture,
            physicalMemoryBytes: memory,
            performanceCores: performanceCores,
            efficiencyCores: efficiencyCores,
            hasNeuralEngine: Self.hasNeuralEngine(architecture: architecture),
            osName: "macOS",
            osVersion: OSVersion(
                major: version.majorVersion,
                minor: version.minorVersion,
                patch: version.patchVersion
            )
        )
    }

    static func hasNeuralEngine(architecture: String) -> Bool {
        if let value = sysctlInt("hw.optional.neural_engine") {
            return value != 0
        }
        // Every Apple Silicon Mac shipping in the supported range has a Neural Engine. Intel rows
        // are absent too, so the architecture fallback is conservative and simple.
        return architecture.lowercased() == "arm64"
    }

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        let contentBytes = bytes.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        return String(decoding: contentBytes, as: UTF8.self)
    }

    static func sysctlInt(_ name: String) -> Int? {
        guard let value = sysctlUInt64(name) else { return nil }
        return value <= UInt64(Int.max) ? Int(value) : nil
    }

    static func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        if size == MemoryLayout<UInt64>.size { return value }
        if size == MemoryLayout<UInt32>.size {
            var small: UInt32 = 0
            var smallSize = MemoryLayout<UInt32>.size
            guard sysctlbyname(name, &small, &smallSize, nil, 0) == 0 else { return nil }
            return UInt64(small)
        }
        return nil
    }
}
