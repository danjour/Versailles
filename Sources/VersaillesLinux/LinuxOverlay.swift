import Foundation
import Glibc
import VersaillesCore

/// A window of ours drawn by a program of its own, in the language of the desktop's own programs. The two talk through its pipes,
/// a line of JSON at a time, and it ends with this one.
final class LinuxScript: @unchecked Sendable {
    private let program = Process()
    private let input = Pipe(), output = Pipe()
    private let lock = NSLock()
    private let heard: @Sendable (Data) -> Void
    private var unread = Data()

    /// Beside the program, or where whoever builds it says.
    private static func place(of file: String) -> String {
        if let folder = ProcessInfo.processInfo.environment["VERSAILLES_RESOURCES"] { return folder + "/" + file }
        return (processExecutablePath(pid: getpid()) ?? "").split(separator: "/").dropLast().reduce("") { $0 + "/" + $1 } + "/" + file
    }

    /// Nil when it did not start. `ended`: however it did.
    init?(_ file: String, environment: [String: String] = [:], heard: @escaping @Sendable (Data) -> Void, ended: @escaping @Sendable () -> Void) {
        self.heard = heard
        program.executableURL = URL(fileURLWithPath: "/usr/bin/gjs")
        program.arguments = ["-m", Self.place(of: file)]
        if !environment.isEmpty { program.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
        (program.standardInput, program.standardOutput) = (input, output)
        output.fileHandleForReading.readabilityHandler = { [weak self] in self?.read($0.availableData) }
        program.terminationHandler = { _ in ended() }
        do { try program.run() } catch {
            WindowsTrace.log("\(file) did not start")
            return nil
        }
    }

    var isRunning: Bool { program.isRunning }

    func tell(_ line: Data) { lock.withLock { try? input.fileHandleForWriting.write(contentsOf: line + [0x0A]) } }

    private func read(_ data: Data) {
        guard !data.isEmpty else { return output.fileHandleForReading.readabilityHandler = nil }
        let lines = lock.withLock { () -> [Data] in
            unread += data
            let lines = unread.split(separator: 0x0A, omittingEmptySubsequences: false)
            unread = Data(lines.last ?? Data())
            return lines.dropLast().map { Data($0) }
        }
        lines.forEach(heard)
    }

    /// It ends when it has read everything it was told.
    func close() { try? input.fileHandleForWriting.close() }
}

/// What is shown over the windows on Hyprland: the pill, the questions, the bar and the marks, as surfaces of the Wayland layers
/// (`Resources/linux/overlay.js`). It understands what the extension of GNOME does, and says the same back.
///
/// Whoever is asked something waits here, for a second at most, and takes no answer for a no.
final class LinuxOverlay: @unchecked Sendable {
    private let lock = NSLock()
    private var script: LinuxScript?
    private var options: Data?, theme: Data?
    private var lastAsked = 0
    private var waiting: [Int: (done: DispatchSemaphore, answer: Data?)] = [:]
    private var places: [[Double]] = []
    private var lastStart: ContinuousClock.Instant?
    var onEvent: (@Sendable (String, Data) -> Void)?

    private struct Heard: Decodable {
        struct Details: Codable { var id: String?, text: String? }
        var reply: Int?, value: Bool?, event: String?, details: Details?, places: [[Double]]?
    }

    /// GTK only puts a window in a layer when this library is there before the one of Wayland.
    private static let layers = ["lib", "lib/x86_64-linux-gnu", "lib/aarch64-linux-gnu", "lib64"].map { "/usr/\($0)/libgtk4-layer-shell.so.0" }
        .first { FileManager.default.isReadableFile(atPath: $0) }

    /// These windows are small, and drawn without the graphics card they are on the screen as soon as GTK says so: what has to be
    /// out of a picture is. And they stay out of the bus of accessibility, which the program itself reads and presses through: its
    /// own questions are not within its reach.
    private static let environment = ["LD_PRELOAD": layers ?? "", "GSK_RENDERER": "cairo", "GTK_A11Y": "none"]

    func start(_ options: Data) {
        stop()
        lock.withLock { self.options = options }
        begin()
    }

    private func begin() {
        let began = LinuxScript("overlay.js", environment: Self.environment, heard: { [weak self] in self?.heard($0) },
                                ended: { [weak self] in self?.answerAll() })
        lock.withLock {
            (script, places, lastStart) = (began, [], .now)
            if let options { began?.tell(Self.line("Attach", options)) }
            if let theme { began?.tell(Self.line("Theme", theme)) }
        }
    }

    /// Started again when it ended by itself, but not over and over.
    private func running() -> LinuxScript? {
        let (script, mayBegin) = lock.withLock { (self.script, options != nil && lastStart.map { $0.duration(to: .now) > .seconds(5) } ?? false) }
        if let script, script.isRunning { return script }
        guard mayBegin else { return nil }
        begin()
        return lock.withLock { self.script }
    }

    func stop() {
        let script = lock.withLock { defer { (self.script, options, places) = (nil, nil, []) }; return self.script }
        script?.close()
        answerAll()
    }

    /// Every call is written as JSON already, and goes inside of this one as it is.
    private static func line(_ method: String, _ arguments: Data, id: Int? = nil) -> Data {
        Data("{\"method\":\"\(method)\",\(id.map { "\"id\":\($0)," } ?? "")\"arguments\":".utf8) + arguments + Data("}".utf8)
    }

    func send(_ method: String, _ arguments: Data) {
        if method == "Theme" { lock.withLock { theme = arguments } }
        running()?.tell(Self.line(method, arguments))
    }

    /// Nil without an answer.
    func ask(_ method: String, _ arguments: Data = Data("{}".utf8)) -> Data? {
        guard let script = lock.withLock({ script }), script.isRunning else { return nil }
        let done = DispatchSemaphore(value: 0)
        let id = lock.withLock { () -> Int in
            lastAsked += 1
            waiting[lastAsked] = (done, nil)
            return lastAsked
        }
        script.tell(Self.line(method, arguments, id: id))
        _ = done.wait(timeout: .now() + 1)
        return lock.withLock { waiting.removeValue(forKey: id)?.answer }
    }

    private func answerAll() { lock.withLock { waiting.values.forEach { $0.done.signal() } } }

    /// Whether there is nothing of ours on the screen, or it does what was asked. No answer from what may be there is a no.
    private func agrees(to method: String) -> Bool {
        guard lock.withLock({ script })?.isRunning == true else { return true }
        return ask(method) == Data("true".utf8)
    }

    /// For a moment the mouse reaches what is under the pill, never the pill.
    func letInputThrough() -> Bool { agrees(to: "Through") }
    /// Out of the picture, until it is told to appear.
    func vanish() -> Bool { agrees(to: "Vanish") }

    /// Whether a point is on the pill, the answer or the bar.
    func holds(_ point: Point, in layers: [Hyprland.Layer]) -> Bool {
        guard let layer = layers.first(where: { $0.namespace == "versailles" }) else { return false }
        return lock.withLock { places }.contains { place in
            place.count == 4 && Rect(x: layer.x + place[0], y: layer.y + place[1], width: place[2], height: place[3]).contains(point)
        }
    }

    private func heard(_ line: Data) {
        guard let said = try? JSONDecoder().decode(Heard.self, from: line) else { return }
        if let reply = said.reply {
            lock.withLock {
                waiting[reply]?.answer = Data((said.value == false ? "false" : "true").utf8)
                waiting[reply]?.done.signal()
            }
        }
        if let places = said.places { lock.withLock { self.places = places } }
        if let event = said.event, let details = try? JSONEncoder().encode(said.details ?? .init()) { onEvent?(event, details) }
    }
}
