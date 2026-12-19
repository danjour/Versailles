import Darwin
import Foundation

/// High-resolution monotonic timestamp helper.
enum MonotonicClock {
    static func nowNanos() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    static func elapsedMillis(from start: UInt64, to end: UInt64) -> Double {
        guard end >= start else { return 0 }
        return Double(end - start) / 1_000_000.0
    }
}

/// ISO-8601 timestamp helper used consistently in reports and filenames.
enum Timestamp {
    static func iso8601(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    static func filenameSafe(_ date: Date = Date()) -> String {
        iso8601(date)
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".", with: "-")
    }
}

/// CPU, current resident memory, and high-water memory snapshot for the current process.
struct ResourceUsage: Sendable {
    let userSeconds: Double
    let systemSeconds: Double
    let residentMemoryBytes: UInt64
    let peakRSSBytes: UInt64

    static func current() -> ResourceUsage {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1_000_000.0
        let system = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1_000_000.0
        return ResourceUsage(
            userSeconds: user,
            systemSeconds: system,
            residentMemoryBytes: currentResidentMemoryBytes(),
            peakRSSBytes: UInt64(max(0, usage.ru_maxrss))
        )
    }

    private static func currentResidentMemoryBytes() -> UInt64 {
        var info = task_basic_info_64()
        var count = mach_msg_type_number_t(MemoryLayout<task_basic_info_64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { integerPointer in
                task_info(mach_task_self_, task_flavor_t(TASK_BASIC_INFO_64), integerPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return UInt64(info.resident_size)
    }
}

/// Small process execution helper used only for read-only system inspection commands.
enum ProcessInspection {
    struct Result {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    static func run(_ path: String, arguments: [String]) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do {
            try process.run()
            let outData = out.fileHandleForReading.readDataToEndOfFile()
            let errData = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Result(
                status: process.terminationStatus,
                stdout: String(data: outData, encoding: .utf8) ?? "",
                stderr: String(data: errData, encoding: .utf8) ?? ""
            )
        } catch {
            return nil
        }
    }

    static func output(_ path: String, arguments: [String]) -> String? {
        guard let result = run(path, arguments: arguments), result.status == 0 else { return nil }
        return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parentChain(startingAt startPID: Int32) -> [ProcessChainEntry] {
        var chain: [ProcessChainEntry] = []
        var currentPID = startPID
        var seen = Set<Int32>()

        while currentPID > 0 && !seen.contains(currentPID) {
            seen.insert(currentPID)
            guard let raw = output(
                "/bin/ps",
                arguments: ["-ww", "-o", "pid=,ppid=,uid=,user=,args=", "-p", "\(currentPID)"]
            ), !raw.isEmpty else {
                break
            }

            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.split(maxSplits: 4, whereSeparator: { $0.isWhitespace })
            guard parts.count >= 5,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  let uid = UInt32(parts[2]) else {
                break
            }
            chain.append(ProcessChainEntry(
                pid: pid,
                ppid: ppid,
                uid: uid,
                user: String(parts[3]),
                command: String(parts[4])
            ))
            if pid == 1 { break }
            currentPID = ppid
        }
        return chain
    }

    /// Reads only TCC rows that mention binaries in this remote execution chain.
    /// This is a read-only sqlite query; the spike never writes to or modifies TCC.db.
    static func relevantTCCRows() -> [TCCRow] {
        let query = "select service,client,client_type,auth_value,auth_reason,last_modified from access where service in ('kTCCServiceAccessibility','kTCCServiceScreenCapture') and (lower(client) like '%devin%' or lower(client) like '%node%' or lower(client) like '%sshd%' or lower(client) like '%elyra%' or lower(client) like '%eyes-spike%' or lower(client) like '%versailles%' or lower(client) like '%terminal%') order by service,last_modified desc;"
        guard let output = output(
            "/usr/bin/sqlite3",
            arguments: [
                "-noheader",
                "-separator", "|",
                "file:/Library/Application Support/com.apple.TCC/TCC.db?mode=ro",
                query,
            ]
        ), !output.isEmpty else {
            return []
        }

        return output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count >= 6,
                  let clientType = Int(fields[2]),
                  let authValue = Int(fields[3]),
                  let authReason = Int(fields[4]) else {
                return nil
            }
            return TCCRow(
                service: String(fields[0]),
                client: String(fields[1]),
                clientType: clientType,
                authValue: authValue,
                authReason: authReason,
                lastModifiedUnix: String(fields[5])
            )
        }
    }

    static func codeSigningIdentity(for executablePath: String) -> (identifier: String?, teamIdentifier: String?) {
        guard let result = run("/usr/bin/codesign", arguments: ["-dv", executablePath]) else {
            return (nil, nil)
        }
        let text = result.stdout + "\n" + result.stderr
        var identifier: String?
        var teamIdentifier: String?
        for line in text.split(separator: "\n") {
            if line.hasPrefix("Identifier=") {
                identifier = String(line.dropFirst("Identifier=".count))
            } else if line.hasPrefix("TeamIdentifier=") {
                teamIdentifier = String(line.dropFirst("TeamIdentifier=".count))
            }
        }
        return (identifier, teamIdentifier)
    }
}

/// JSON writing helpers.
enum ReportWriter {
    static func encodePretty<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    static func write<T: Encodable>(_ value: T, directory: URL, basename: String) throws -> (timestamped: URL, latest: URL) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encodePretty(value)
        let timestamped = directory.appendingPathComponent("\(basename)-\(Timestamp.filenameSafe()).json")
        let latest = directory.appendingPathComponent("\(basename)-latest.json")
        try data.write(to: timestamped, options: .atomic)
        try data.write(to: latest, options: .atomic)
        return (timestamped, latest)
    }
}
