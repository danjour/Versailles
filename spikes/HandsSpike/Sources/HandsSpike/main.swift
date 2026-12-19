import AppKit
import Foundation

@main
struct HandsSpikeCLI {
    @MainActor
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let command = args.first ?? "all"
        let prompt = args.contains("--prompt")
        let skipCalculator = args.contains("--skip-calculator")
        let jsonPath = optionValue(after: "--json", in: args)

        switch command {
        case "probe":
            let probe = PermissionProbe.run(promptIfRequested: prompt)
            let report = FullSpikeReport(
                probe: probe,
                click: nil,
                typing: nil,
                selectAll: nil,
                eventTag: nil,
                killSwitch: nil,
                calculator: nil,
                totalInjectedDurationMs: nil,
                abortedReason: nil,
                verdict: verdictForProbeOnly(probe)
            )
            emit(report, jsonPath: jsonPath)

        case "window":
            let _ = NSApplication.shared
            let wc = TestWindowController()
            let focused = wc.bringToFrontAndVerify()
            print("Window open (focused=\(focused)). Press Ctrl+C to close.")
            RunLoop.main.run()

        case "calculator":
            let probe = PermissionProbe.run(promptIfRequested: false)
            let calc = CalculatorBenchmark.run()
            let report = FullSpikeReport(
                probe: probe,
                click: nil,
                typing: nil,
                selectAll: nil,
                eventTag: nil,
                killSwitch: nil,
                calculator: calc,
                totalInjectedDurationMs: nil,
                abortedReason: nil,
                verdict: calc.launchToFrontmostMs.map { String(format: "CALCULATOR_OK (%.1f ms)", $0) } ?? "CALCULATOR_FAILED"
            )
            emit(report, jsonPath: jsonPath)

        case "input", "all":
            let probe = PermissionProbe.run(promptIfRequested: prompt)
            let canRunInput = probe.axIsProcessTrusted
                && probe.cgPreflightPostEventAccess
                && probe.cgPreflightListenEventAccess
                && (probe.sessionListenOnlyTapCreated || probe.hidListenOnlyTapCreated)
                && probe.launchctlManagerName != "Background"
                && probe.guiSessionOnConsole == true

            guard canRunInput else {
                let reason = buildBlockReason(probe)
                let report = FullSpikeReport(
                    probe: probe,
                    click: nil,
                    typing: nil,
                    selectAll: nil,
                    eventTag: nil,
                    killSwitch: nil,
                    calculator: nil,
                    totalInjectedDurationMs: nil,
                    abortedReason: reason,
                    verdict: "BLOCKED_BY_TCC_OR_SESSION"
                )
                emit(report, jsonPath: jsonPath)
                return
            }

            let _ = NSApplication.shared
            let wc = TestWindowController()
            let monitor = EventTapMonitor()
            var abortedReason: String?
            var results: InputBenchmark.Results?

            defer {
                monitor.stop()
                wc.closeWindow()
            }

            if !monitor.start(location: .cgSessionEventTap) {
                abortedReason = SpikeAbort.tapUnavailable.description
            } else if !wc.bringToFrontAndVerify(timeoutSeconds: 3.0) {
                abortedReason = "Aborted: could not bring HandsSpike window to front as key window."
            } else {
                let bench = InputBenchmark(windowController: wc, monitor: monitor)
                do {
                    results = try bench.runAll()
                } catch {
                    abortedReason = "\(error)"
                }
            }

            monitor.stop()
            wc.closeWindow()

            let calc: CalculatorMeasurement? = (command == "all" && !skipCalculator)
                ? CalculatorBenchmark.run()
                : nil

            let verdict: String
            if let reason = abortedReason {
                verdict = "ABORTED: \(reason)"
            } else if let r = results {
                let ok = r.typing.allExactMatch
                    && r.selectAll.successCount == r.selectAll.trials
                    && r.eventTag.distinguishedCleanly
                    && r.killSwitch.fastUntaggedDoubleEscTriggered
                    && r.killSwitch.taggedDoubleEscIgnored
                    && r.killSwitch.slowUntaggedDoubleEscIgnored
                verdict = ok ? "PASS" : "PASS_WITH_WARNINGS"
            } else {
                verdict = "INCOMPLETE"
            }

            let report = FullSpikeReport(
                probe: probe,
                click: results?.click,
                typing: results?.typing,
                selectAll: results?.selectAll,
                eventTag: results?.eventTag,
                killSwitch: results?.killSwitch,
                calculator: calc,
                totalInjectedDurationMs: results?.totalInjectedDurationMs,
                abortedReason: abortedReason,
                verdict: verdict
            )
            emit(report, jsonPath: jsonPath)

        default:
            fputs("Usage: hands-spike [probe|input|calculator|window|all] [--prompt] [--skip-calculator] [--json <path>]\n", stderr)
            Foundation.exit(2)
        }
    }

    private static func optionValue(after flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func verdictForProbeOnly(_ p: ProbeReport) -> String {
        if p.canPostEvents && p.canListenEvents && p.launchctlManagerName != "Background" {
            return "PERMISSIONS_GRANTED"
        }
        return "PERMISSIONS_MISSING_OR_BACKGROUND_SESSION"
    }

    private static func buildBlockReason(_ p: ProbeReport) -> String {
        var missing: [String] = []
        if p.launchctlManagerName == "Background" {
            missing.append("launchctl manager is Background (must run from Aqua GUI session)")
        }
        if p.guiSessionOnConsole != true {
            missing.append("GUI console session unavailable")
        }
        if !p.axIsProcessTrusted {
            missing.append("Accessibility (AXIsProcessTrusted=false)")
        }
        if !p.cgPreflightPostEventAccess {
            missing.append("PostEvent (CGPreflightPostEventAccess=false)")
        }
        if !p.cgPreflightListenEventAccess {
            missing.append("Input Monitoring (CGPreflightListenEventAccess=false)")
        }
        if !p.sessionListenOnlyTapCreated && !p.hidListenOnlyTapCreated {
            missing.append("listen-only CGEventTap creation returned nil")
        }
        return missing.joined(separator: "; ")
    }

    private static func emit(_ report: FullSpikeReport, jsonPath: String?) {
        let p = report.probe
        print("=== HandsSpike Report ===")
        print("Verdict: \(report.verdict)")
        print("Timestamp: \(p.timestampISO8601)")
        print("macOS: \(p.macOSVersion) (\(p.architecture))")
        print("launchctl manager: \(p.launchctlManagerName)")
        print("CGSession onConsole=\(String(describing: p.guiSessionOnConsole)) loginDone=\(String(describing: p.guiSessionLoginDone))")
        print("")
        print("Permissions:")
        print("  AXIsProcessTrusted():            \(p.axIsProcessTrusted)")
        print("  CGPreflightPostEventAccess():    \(p.cgPreflightPostEventAccess)")
        print("  CGPreflightListenEventAccess():  \(p.cgPreflightListenEventAccess)")
        print("  CGEventTap (.cgSession, listen): \(p.sessionListenOnlyTapCreated)")
        print("  CGEventTap (.cghid, listen):     \(p.hidListenOnlyTapCreated)")
        print("")
        print("Parent Process Chain (PID -> PPID):")
        for entry in p.parentChain {
            print("  [\(entry.pid) -> \(entry.ppid)] (\(entry.user)) \(entry.command)")
        }
        if !p.notes.isEmpty {
            print("")
            print("Notes:")
            for note in p.notes {
                print("  - \(note)")
            }
        }
        if let reason = report.abortedReason {
            print("")
            print("Status: \(reason)")
        }
        if let click = report.click {
            print("")
            print(String(format: "Click (%d trials, target CG %.1f,%.1f):", click.trials, click.targetButtonCGX, click.targetButtonCGY))
            print(String(format: "  move->action:  median=%.2f ms  p95=%.2f ms  min=%.2f  max=%.2f", click.moveToActionMs.medianMs, click.moveToActionMs.p95Ms, click.moveToActionMs.minMs, click.moveToActionMs.maxMs))
            print(String(format: "  down->action:  median=%.2f ms  p95=%.2f ms  min=%.2f  max=%.2f", click.mouseDownToActionMs.medianMs, click.mouseDownToActionMs.p95Ms, click.mouseDownToActionMs.minMs, click.mouseDownToActionMs.maxMs))
            print(String(format: "  up->action:    median=%.2f ms  p95=%.2f ms  min=%.2f  max=%.2f", click.mouseUpToActionMs.medianMs, click.mouseUpToActionMs.p95Ms, click.mouseUpToActionMs.minMs, click.mouseUpToActionMs.maxMs))
        }
        if let typing = report.typing {
            print("")
            print("Unicode Typing (\"\(typing.sample)\"):")
            print(String(format: "  allExactMatch=%@  median=%.1f chars/s  medianDuration=%.2f ms", typing.allExactMatch ? "true" : "false", typing.medianCharsPerSecond, typing.medianDurationMs))
            for (i, t) in typing.trials.enumerated() {
                print(String(format: "  trial %d: match=%@ utf8=%@ %.1f chars/s (%.2f ms)", i + 1, t.exactMatch ? "true" : "false", t.utf8Match ? "true" : "false", t.charsPerSecond, t.durationMs))
            }
        }
        if let sa = report.selectAll {
            print("")
            print(String(format: "Cmd+A (%d/%d ok, len=%d/%d): median=%.2f ms  p95=%.2f ms", sa.successCount, sa.trials, sa.lastSelectedLength, sa.expectedLength, sa.postToSelectedMs.medianMs, sa.postToSelectedMs.p95Ms))
        }
        if let tag = report.eventTag {
            print("")
            print("Event Tag (\(tag.tagValueHex)):")
            print("  tapActive=\(tag.tapActive) distinguishedCleanly=\(tag.distinguishedCleanly)")
            print("  agentPosted=\(tag.agentEventsPosted) seenTagged=\(tag.agentEventsSeenTagged)")
            print("  untaggedPosted=\(tag.untaggedSyntheticPosted) seenUntagged=\(tag.untaggedSyntheticSeenUntagged)")
        }
        if let ks = report.killSwitch {
            print("")
            print("Kill Switch (Esc x 2 in \(Int(ks.windowMs)) ms):")
            print("  taggedDoubleEscIgnored=\(ks.taggedDoubleEscIgnored)")
            print("  slowUntaggedDoubleEscIgnored=\(ks.slowUntaggedDoubleEscIgnored)")
            print("  fastUntaggedDoubleEscTriggered=\(ks.fastUntaggedDoubleEscTriggered)")
            if let ms = ks.postSecondEscToCallbackMs {
                print(String(format: "  post2ndEsc->callback: %.3f ms", ms))
            }
            if let rx = ks.tapReceiveToCallbackMs {
                print(String(format: "  tapReceive->callback: %.3f ms", rx))
            }
            print(String(format: "  interTapGap: %.2f ms", ks.interTapGapMs))
        }
        if let calc = report.calculator {
            print("")
            print("Calculator NSWorkspace:")
            print("  alreadyRunning=\(calc.alreadyRunningBefore) launched=\(calc.launched) terminated=\(calc.terminatedAfterTest)")
            if let ms = calc.launchToFrontmostMs {
                print(String(format: "  launch->frontmost: %.1f ms", ms))
            }
            if let err = calc.error {
                print("  error: \(err)")
            }
        }

        if let jsonPath {
            let url = URL(fileURLWithPath: (jsonPath as NSString).expandingTildeInPath)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                let data = try encoder.encode(report)
                try data.write(to: url, options: .atomic)
                print("")
                print("Saved JSON report to: \(url.path)")
            } catch {
                fputs("Failed to write JSON report to \(url.path): \(error)\n", stderr)
            }
        }
    }
}
