import Darwin
import Foundation
import TestHostProtocol
import os

/// Runs an allowlisted child executable with streaming stdout/stderr, timeout, and clean disconnect handling.
final class JobRunner: Sendable {
    private let allowlist: ExecutableAllowlist
    private let logger: TestHostLogger

    init(allowlist: ExecutableAllowlist = ExecutableAllowlist(), logger: TestHostLogger) {
        self.allowlist = allowlist
        self.logger = logger
    }

    func execute(request: TestHostRequest, clientFD: Int32) {
        guard let executable = request.executable else {
            UnixSocket.writeJSONLine(TestHostMessage.error(code: 2, message: "Missing executable path."), to: clientFD)
            return
        }

        let decision = allowlist.validate(executable: executable, cwd: request.cwd)
        let resolvedPath: String
        let rule: String
        switch decision {
        case let .allowed(path, matchedRule):
            resolvedPath = path
            rule = matchedRule
        case let .denied(requested, resolved, reason):
            logger.log("WARN", "DENIED executable='\(requested)' resolved='\(resolved ?? "<none>")' reason='\(reason)'")
            UnixSocket.writeJSONLine(
                TestHostMessage.error(code: 126, message: "Refused by allowlist: \(reason) (path=\(requested))"),
                to: clientFD
            )
            return
        }

        let args = request.arguments ?? []
        if args.contains(where: { $0.contains("\0") }) {
            UnixSocket.writeJSONLine(TestHostMessage.error(code: 2, message: "Arguments contain null byte."), to: clientFD)
            return
        }

        let requestedTimeout = request.timeoutSeconds ?? TestHostPaths.defaultTimeoutSeconds
        let timeoutSeconds = max(0.5, min(requestedTimeout, TestHostPaths.maxTimeoutSeconds))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: resolvedPath)
        process.arguments = args

        if let cwd = request.cwd, !cwd.isEmpty {
            let expanded = (cwd as NSString).expandingTildeInPath
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue else {
                UnixSocket.writeJSONLine(TestHostMessage.error(code: 2, message: "Invalid working directory: \(cwd)"), to: clientFD)
                return
            }
            process.currentDirectoryURL = URL(fileURLWithPath: expanded)
        }

        // Start from the GUI session environment, applying explicit overrides without logging values.
        var env = ProcessInfo.processInfo.environment
        if let overrides = request.environment {
            for (k, v) in overrides where !k.contains("\0") && !v.contains("\0") {
                env[k] = v
            }
        }
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let writeLock = OSAllocatedUnfairLock(initialState: true)
        let clientAlive = OSAllocatedUnfairLock(initialState: true)
        let timedOutFlag = OSAllocatedUnfairLock(initialState: false)
        let startNanos = DispatchTime.now().uptimeNanoseconds

        @Sendable func sendMessage(_ msg: TestHostMessage) -> Bool {
            writeLock.withLock { _ in
                let ok = UnixSocket.writeJSONLine(msg, to: clientFD)
                if !ok {
                    clientAlive.withLock { $0 = false }
                }
                return ok
            }
        }

        @Sendable func terminateProcess(_ proc: Process) {
            guard proc.isRunning else { return }
            let pid = proc.processIdentifier
            // Try graceful termination first, then SIGKILL if still running.
            kill(pid, SIGTERM)
            let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
            while proc.isRunning && DispatchTime.now().uptimeNanoseconds < deadline {
                usleep(20_000)
            }
            if proc.isRunning {
                kill(pid, SIGKILL)
            }
        }

        logger.log("INFO", "RUN start rule='\(rule)' executable='\(resolvedPath)' argc=\(args.count) timeout=\(Int(timeoutSeconds))s")

        do {
            try process.run()
        } catch {
            logger.log("ERROR", "RUN launch failed executable='\(resolvedPath)' error='\(error.localizedDescription)'")
            UnixSocket.writeJSONLine(TestHostMessage.error(code: 127, message: "Failed to launch: \(error.localizedDescription)"), to: clientFD)
            return
        }

        let pipeGroup = DispatchGroup()

        func pump(pipe: Pipe, isStderr: Bool) {
            pipeGroup.enter()
            let handle = pipe.fileHandleForReading
            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    try? handle.close()
                    pipeGroup.leave()
                }
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    let msg = isStderr ? TestHostMessage.stderr(chunk) : TestHostMessage.stdout(chunk)
                    if !sendMessage(msg) {
                        terminateProcess(process)
                        break
                    }
                }
            }
        }

        pump(pipe: stdoutPipe, isStderr: false)
        pump(pipe: stderrPipe, isStderr: true)

        let timeoutWork = DispatchWorkItem { [weak process] in
            guard let process, process.isRunning else { return }
            timedOutFlag.withLock { $0 = true }
            terminateProcess(process)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutWork)

        process.waitUntilExit()
        timeoutWork.cancel()
        pipeGroup.wait()

        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0
        let timedOut = timedOutFlag.withLock { $0 }
        let reason = process.terminationReason
        let rawStatus = process.terminationStatus
        let signalNum: Int32? = (reason == .uncaughtSignal) ? rawStatus : nil
        let exitCode: Int32
        if timedOut {
            exitCode = 124
        } else if let sig = signalNum {
            exitCode = 128 + sig
        } else {
            exitCode = rawStatus
        }

        let connected = clientAlive.withLock { $0 }
        if connected {
            _ = sendMessage(.exit(code: exitCode, signal: signalNum, timedOut: timedOut, durationMs: elapsedMs))
        }

        logger.log(
            "INFO",
            String(format: "RUN end executable='%@' exit=%d timedOut=%@ duration=%.1fms", resolvedPath, exitCode, timedOut ? "true" : "false", elapsedMs)
        )
    }
}
