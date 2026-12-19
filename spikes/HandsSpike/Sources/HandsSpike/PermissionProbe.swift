import ApplicationServices
import CoreGraphics
import Foundation

/// Probes macOS TCC permissions and session state without bypassing or modifying TCC.
enum PermissionProbe {
    static func run(promptIfRequested: Bool = false) -> ProbeReport {
        var notes: [String] = []

        if promptIfRequested {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            _ = CGRequestPostEventAccess()
            _ = CGRequestListenEventAccess()
            notes.append("Explicit --prompt flag was passed; system dialogs may have been requested.")
        }

        let axTrusted = AXIsProcessTrusted()
        let postAccess = CGPreflightPostEventAccess()
        let listenAccess = CGPreflightListenEventAccess()

        let sessionTapOK = probeListenOnlyTap(location: .cgSessionEventTap)
        let hidTapOK = probeListenOnlyTap(location: .cghidEventTap)

        let sessionDict = CGSessionCopyCurrentDictionary() as? [String: Any]
        let onConsole = sessionDict?[kCGSessionOnConsoleKey as String] as? Bool
        let loginDone = sessionDict?[kCGSessionLoginDoneKey as String] as? Bool
        let dictKeys = sessionDict.map { Array($0.keys).sorted() } ?? []

        let managerName = runShortCommand("/bin/launchctl", arguments: ["managername"]) ?? "unknown"
        let parentChain = traceParentChain(startingAt: getpid())

        if managerName == "Background" {
            notes.append("Current launchctl manager is Background (remote/detached session, outside Aqua GUI bootstrap).")
        }
        if sessionDict == nil {
            notes.append("CGSessionCopyCurrentDictionary() returned nil; WindowServer session is unavailable from this context.")
        }
        if !axTrusted && !postAccess {
            notes.append("Neither Accessibility (AXIsProcessTrusted) nor PostEvent (CGPreflightPostEventAccess) is granted.")
        } else if axTrusted != postAccess {
            notes.append("AXIsProcessTrusted=\(axTrusted) differs from CGPreflightPostEventAccess=\(postAccess).")
        }
        if !listenAccess && !sessionTapOK && !hidTapOK {
            notes.append("Input Monitoring is denied or unavailable: preflight=false and listen-only CGEventTap creation returned nil.")
        } else if listenAccess && !sessionTapOK {
            notes.append("CGPreflightListenEventAccess() is true, but cgSessionEventTap creation returned nil (check session context).")
        }

        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        let versionString = "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
        let arch: String = {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }()

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        return ProbeReport(
            timestampISO8601: formatter.string(from: Date()),
            macOSVersion: versionString,
            architecture: arch,
            executablePath: CommandLine.arguments.first ?? "hands-spike",
            pid: getpid(),
            launchctlManagerName: managerName,
            guiSessionOnConsole: onConsole,
            guiSessionLoginDone: loginDone,
            sessionDictionaryKeys: dictKeys,
            axIsProcessTrusted: axTrusted,
            cgPreflightPostEventAccess: postAccess,
            cgPreflightListenEventAccess: listenAccess,
            sessionListenOnlyTapCreated: sessionTapOK,
            hidListenOnlyTapCreated: hidTapOK,
            canPostEvents: postAccess && axTrusted,
            canListenEvents: listenAccess && (sessionTapOK || hidTapOK),
            parentChain: parentChain,
            notes: notes
        )
    }

    private static func probeListenOnlyTap(location: CGEventTapLocation) -> Bool {
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, _, event, _ in
            Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: location,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: nil
        ) else {
            return false
        }
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
        return true
    }

    private static func traceParentChain(startingAt startPID: Int32) -> [ProcessChainEntry] {
        var chain: [ProcessChainEntry] = []
        var currentPID = startPID
        var seen = Set<Int32>()

        while currentPID > 0 && !seen.contains(currentPID) {
            seen.insert(currentPID)
            guard let raw = runShortCommand(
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
            let entry = ProcessChainEntry(
                pid: pid,
                ppid: ppid,
                uid: uid,
                user: String(parts[3]),
                command: String(parts[4])
            )
            chain.append(entry)
            if pid == 1 { break }
            currentPID = ppid
        }
        return chain
    }

    private static func runShortCommand(_ path: String, arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = Pipe()
        do {
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }
}
