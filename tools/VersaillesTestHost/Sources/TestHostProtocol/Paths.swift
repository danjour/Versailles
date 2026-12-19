import Foundation

/// Shared filesystem paths and identifiers for VersaillesTestHost.
public enum TestHostPaths {
    public static let bundleIdentifier = "dev.versailles.testhost"
    public static let version = "0.1.0"
    public static let launchAgentLabel = "dev.versailles.testhost"
    public static let defaultTimeoutSeconds: Double = 120.0
    public static let maxTimeoutSeconds: Double = 1800.0
    public static let maxRequestLineBytes = 4 * 1024 * 1024
    public static let streamChunkSize = 32 * 1024

    public static var homeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    public static var applicationSupportDirectory: URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Versailles", isDirectory: true)
    }

    public static var socketURL: URL {
        applicationSupportDirectory.appendingPathComponent("testhost.sock")
    }

    public static var repoRootURL: URL {
        homeDirectory
            .appendingPathComponent("Developer", isDirectory: true)
            .appendingPathComponent("Versailles", isDirectory: true)
    }

    public static var configDirectory: URL {
        homeDirectory
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("versailles", isDirectory: true)
    }

    public static var allowlistFileURL: URL {
        configDirectory.appendingPathComponent("testhost-allow.txt")
    }

    public static var logDirectory: URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("VersaillesTestHost", isDirectory: true)
    }

    public static var logFileURL: URL {
        logDirectory.appendingPathComponent("testhost.log")
    }
}
