import Foundation

/// Minimal append-only file logger (never writes environment variables or secret values).
public final class TestHostLogger: Sendable {
    private let logFileURL: URL
    private let queue = DispatchQueue(label: "dev.versailles.testhost.logger")

    public init(logFileURL: URL = TestHostPaths.logFileURL) {
        self.logFileURL = logFileURL
        try? FileManager.default.createDirectory(
            at: logFileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    public func log(_ level: String, _ message: String) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let line = "[\(formatter.string(from: Date()))] [\(level)] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }

        queue.async { [logFileURL] in
            if !FileManager.default.fileExists(atPath: logFileURL.path) {
                FileManager.default.createFile(
                    atPath: logFileURL.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
            }
            guard let handle = try? FileHandle(forWritingTo: logFileURL) else { return }
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                // Best-effort logging; avoid crashing the daemon on disk write failures.
            }
        }
    }
}
