import CWinNative
import Foundation
import Glibc
import VersaillesCore
import VersaillesRuntime

/// Hyprland, as Omarchy brings it. It lets a program do through Wayland itself what GNOME leaves to an extension, so everything is
/// done from here: the windows through its socket, the mouse, the keys and the pictures in `hyprland.c`, and what is shown by a
/// program of ours (`LinuxOverlay`). There is no name on the bus that another program could take, nor a door it could knock at.
final class HyprlandShell: ShellBackend, @unchecked Sendable {
    static let shared = HyprlandShell()

    private let hyprland = Hyprland(ProcessInfo.processInfo.environment)
    /// The name of its shortcuts. With the process in it, `versailles-linux` and the app do not hear each other's.
    private let application = "dev.versailles.\(getpid())"
    /// What acts and what shows, one thing at a time and in the order it was asked.
    private let hand = DispatchQueue(label: "versailles.hand", qos: .userInteractive)
    /// What the person does, apart from the hand: Esc is heard while a long text is being typed.
    private let ears = DispatchQueue(label: "versailles.ears", qos: .userInteractive)
    private let overlay = LinuxOverlay()
    private let lock = NSLock()
    private var listeners: [UUID: @Sendable (String, Data) -> Void] = [:]
    private var returns: [UUID: @Sendable () -> Void] = [:]
    private var isWatching = false, keys: String?

    private init() {
        overlay.onEvent = { [weak self] in self?.tell($0, $1) }
    }

    /// Opened with the first thing asked, and for as long as the program runs.
    private lazy var isOpen: Bool = versailles_hyprland_open(application) { what in HyprlandShell.shared.heard(what) } != 0
    private func opened() throws -> Hyprland {
        guard let hyprland, lock.withLock({ isOpen }) else { throw VersaillesError.unsupported("This Hyprland does not let a program see and act") }
        return hyprland
    }

    // MARK: What there is

    private func look() throws -> ShellState {
        ShellState(try opened().look()) { DesktopEntries.shared.entry(ofWindow: $0.class, orAtFirst: $0.initialClass)?.id }
    }

    func state() async throws -> ShellState { try look() }
    func stateNow() -> ShellState? { try? look() }

    /// Nothing is pressed, and no picture taken, while the system asks for a password or the screen is locked.
    private func whenFree() throws { _ = try look().whenFree() }

    /// Nor pressed while a menu or a bar has the keyboard: it would go there.
    private func whenFreeToAct() throws -> Hyprland.Scene {
        let scene = try opened().look()
        _ = try ShellState(scene) { _ in nil }.whenFree()
        guard scene.holders.isEmpty else { throw VersaillesError.unsupported("Something over the windows has the keyboard") }
        return scene
    }

    // MARK: What is asked

    private struct Place: Codable { var x: Double, y: Double }
    private struct Mouse: Decodable { var x: Double, y: Double, button: Int, count: Int, down: Bool, dx: Double, dy: Double }
    private struct Symbols: Decodable { var symbols: [UInt32] }
    private struct Text: Decodable { var text: String }
    private struct Number: Decodable { var id: UInt64 }
    private struct FullScreen: Decodable { var id: UInt64, on: Bool, byKey: Bool }
    private struct Program: Decodable { var app: String }
    private struct Address: Decodable { var address: String, app: String? }
    private struct Folder: Decodable { var folder: String }
    private struct Action: Decodable { var action: String }
    private struct Watch: Decodable { var on: Bool }
    private struct Keys: Decodable { var accelerator: String }

    func call(_ method: String, _ arguments: Data) async throws -> Data {
        if method == "Commit" { return try await type(JSONDecoder().decode(Text.self, from: arguments).text) }
        return try await withCheckedThrowingContinuation { done in
            hand.async { done.resume(with: Result { try self.perform(method, arguments) }) }
        }
    }

    func send(_ method: String, _ arguments: Data) { hand.async { _ = try? self.perform(method, arguments) } }

    func callNow(_ method: String, _ arguments: Data) -> Data? {
        switch method {
        case "Copies":
            guard (try? opened()) != nil else { return nil }
            return try? JSONEncoder().encode(versailles_hyprland_copies())
        case "Copied":
            guard (try? opened()) != nil else { return nil }
            var text: UnsafeMutablePointer<CChar>?
            let answer = versailles_hyprland_copied(&text)
            return answer < 0 ? nil : try? JSONEncoder().encode(nativeString(text) ?? "")
        case "GiveWay": return overlay.ask(method, arguments)
        default: return try? perform(method, arguments)
        }
    }

    private static let nothing = Data("null".utf8)
    private static func answer(_ yes: Bool) -> Data { Data((yes ? "true" : "false").utf8) }

    private func perform(_ method: String, _ arguments: Data) throws -> Data {
        func read<Arguments: Decodable>(_: Arguments.Type) throws -> Arguments { try JSONDecoder().decode(Arguments.self, from: arguments) }
        // Whatever came of it, the mouse was let go of by now.
        defer { if ["Move", "Button", "Click", "Scroll"].contains(method) { overlay.send("Solid", Data("{}".utf8)) } }
        switch method {
        case "Move":
            let place = try read(Place.self)
            try go(to: Point(x: place.x, y: place.y))
        case "Button":
            let mouse = try read(Mouse.self)
            try go(to: Point(x: mouse.x, y: mouse.y))
            try Self.check(versailles_hyprland_button(Int32(mouse.button), mouse.down ? 1 : 0), "button")
        case "Click":
            let mouse = try read(Mouse.self)
            try go(to: Point(x: mouse.x, y: mouse.y))
            for _ in 0..<mouse.count {
                let pressed = versailles_hyprland_button(Int32(mouse.button), 1)
                // Whatever came of the press, no button stays down.
                try Self.check(versailles_hyprland_button(Int32(mouse.button), 0) & pressed, "click")
            }
        case "Scroll":
            let mouse = try read(Mouse.self)
            try go(to: Point(x: mouse.x, y: mouse.y))
            try Self.check(versailles_hyprland_scroll(mouse.dx, mouse.dy), "scroll")
        case "Keys":
            _ = try whenFreeToAct()
            try takeKeyboard()
            let symbols = try read(Symbols.self).symbols
            guard versailles_hyprland_keys(symbols, symbols.count) != 0 else { throw VersaillesError.unsupported("The keyboard has no such key") }
        case "Window": try act(read(Action.self).action)
        case "Activate": try bringForward(read(Number.self).id)
        case "FullScreen":
            let wanted = try read(FullScreen.self)
            guard let window = try whenFreeToAct().windows.first(where: { $0.id == wanted.id }) else { throw VersaillesError.invalidInput("No such window") }
            if !wanted.on, !window.fillsScreen { return Self.answer(false) }
            if !wanted.on, wanted.byKey {
                // The browser knows then that it left, and brings its own bars back.
                try takeKeyboard()
                try Self.check(versailles_hyprland_keys([0xFFC8], 1), "full-screen")
            } else {
                try dispatch("window.fullscreen({ mode = \"fullscreen\", action = \"\(wanted.on ? "set" : "unset")\", window = \(Hyprland.window(window.id)) })")
            }
            return Self.answer(true)
        case "Open":
            let name = try read(Program.self).app
            guard let entry = DesktopEntries.shared.entry(name) else { throw VersaillesError.invalidInput("No such application") }
            if let window = try window(of: entry) { try bringForward(window) } else { try launch(entry) }
        case "OpenAddress":
            let wanted = try read(Address.self)
            guard wanted.address.range(of: "^(https?|mailto):", options: [.regularExpression, .caseInsensitive]) != nil else {
                throw VersaillesError.invalidInput("Only pages and mail addresses are opened")
            }
            let kind = wanted.address.lowercased().hasPrefix("mailto") ? "mailto" : "https"
            guard let entry = DesktopEntries.shared.entry(wanted.app) ?? DesktopEntries.shared.entry(defaultHandler(of: "x-scheme-handler/" + kind)) else {
                throw VersaillesError.unsupported("No program opens this address")
            }
            // A browser already open puts the page in the window used last, and does not come forward by itself.
            let window = try window(of: entry)
            try launch(entry, with: wanted.address)
            if let window { try bringForward(window) }
        case "OpenFolder":
            let folder = try read(Folder.self).folder
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else { throw VersaillesError.invalidInput("Not a folder") }
            guard let entry = DesktopEntries.shared.entry(defaultHandler(of: "inode/directory")) else {
                throw VersaillesError.unsupported("No program opens folders")
            }
            try launch(entry, with: folder)
        case "SoundSettings": try execute("omarchy-shell shell toggle omarchy.audio")
        case "Watch":
            let on = try read(Watch.self).on
            lock.withLock { isWatching = on }
            try install()
        case "Shortcut": return Self.answer(try takeShortcut(read(Keys.self).accelerator))
        case "Attach":
            overlay.start(arguments)
        default: overlay.send(method, arguments)
        }
        return Self.nothing
    }

    private static func check(_ done: Int32, _ what: String) throws {
        guard done != 0 else { throw VersaillesError.system(operation: "hyprland.\(what)", code: 0) }
    }

    /// One of the dispatchers of Hyprland, as its configuration writes them after `hl.dsp.`.
    private func dispatch(_ dispatcher: String) throws { try opened().run("hl.dispatch(hl.dsp.\(dispatcher))") }

    // MARK: The hand

    /// The mouse, once nothing that is ours is under it: a click of the program never answers a question of its own.
    private func go(to point: Point) throws {
        let screens = try whenFreeToAct().screens.map(\.frame)
        guard overlay.letInputThrough() else { throw VersaillesError.system(operation: "hyprland.through", code: 0) }
        guard let left = screens.map(\.minX).min(), let top = screens.map(\.minY).min() else { throw VersaillesError.system(operation: "hyprland.screens", code: 0) }
        try Self.check(versailles_hyprland_move(point.x - left, point.y - top, screens.map(\.maxX).max()! - left, screens.map(\.maxY).max()! - top), "move")
    }

    private struct Devices: Decodable {
        struct Keyboard: Decodable { var name: String, rules: String, model: String, layout: String, variant: String, options: String, main: Bool }
        var keyboards: [Keyboard]
    }

    /// Presses keys on a keyboard like the person's, so that each is the one they would press.
    private func takeKeyboard() throws {
        let hyprland = try opened()
        let own = try JSONDecoder().decode(Devices.self, from: hyprland.ask("j/devices")).keyboards.filter { !$0.name.contains("virtual-keyboard") }
        let names: [String]
        if let keyboard = own.first(where: \.main) ?? own.first {
            names = [keyboard.rules, keyboard.model, keyboard.layout, keyboard.variant, keyboard.options]
        } else {
            names = try ["rules", "model", "layout", "variant", "options"].map { try hyprland.value("tostring(hl.get_config(\"input.kb_\($0)\"))") }
        }
        try Self.check(versailles_hyprland_keyboard(names[0], names[1], names[2], names[3], names[4]), "keyboard")
    }

    /// Types the text, in pieces: between them the request may be stopped, or the system may ask for a password.
    private func type(_ text: String) async throws -> Data {
        var rest = text[...]
        while !rest.isEmpty {
            try Task.checkCancellation()
            let piece = String(rest.prefix(32))
            rest = rest.dropFirst(piece.count)
            let reader = try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int32?, Error>) in
                hand.async {
                    done.resume(with: Result {
                        _ = try self.whenFreeToAct()
                        try self.takeKeyboard()
                        // A new line in a text is not the order to send it. In a terminal it is what runs the command, as anywhere.
                        let front = try self.look().front?.appRef
                        let runs = KnownApplications.isTerminal(front?.bundleID)
                        guard versailles_hyprland_type(piece, runs ? 0 : 1) != 0 else { throw VersaillesError.unsupported("This text could not be typed") }
                        return front?.pid
                    })
                }
            }
            if let reader { try await Self.untilRead(by: reader) }
        }
        return Self.answer(true)
    }

    /// Hyprland keeps what a program has not read yet, and past 1 MB, about 10 000 letters, it cuts the program off: it closes,
    /// with whatever the person had in it. So nothing more goes to one that is behind, long before that.
    private static func untilRead(by program: Int32) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while versailles_hyprland_unread(program) > 16_384 {
            guard .now < end else { throw VersaillesError.unsupported("The program does not take the text") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Windows and programs

    /// The last used of the windows of a program.
    private func window(of entry: DesktopEntry) throws -> UInt64? {
        try whenFreeToAct().windows.filter {
            $0.mapped && DesktopEntries.shared.entry(ofWindow: $0.class, orAtFirst: $0.initialClass)?.id == entry.id
        }.min { $0.focusHistoryID < $1.focusHistoryID }?.id
    }

    private func bringForward(_ id: UInt64) throws {
        let scene = try whenFreeToAct()
        guard let window = scene.windows.first(where: { $0.id == id }) else { throw VersaillesError.invalidInput("No such window") }
        // Minimized, it waits where the dock of Omarchy leaves it, and comes back to where the person is.
        if window.workspace.name == Self.minimized, let here = (scene.screens.first(where: \.focused) ?? scene.screens.first)?.activeWorkspace.name {
            try dispatch("window.move({ workspace = \(Hyprland.quoted(Int(here) == nil ? "name:" + here : here)), window = \(Hyprland.window(id)) })")
        }
        try dispatch("focus({ window = \(Hyprland.window(id)) })")
    }

    private static let minimized = "special:minimized"

    /// As the desktop starts them: from Hyprland, so that a program outlives this one, and in a unit of its own on Omarchy.
    private func execute(_ command: String) throws {
        let launcher = Self.isInstalled("omarchy-launch-app") ? "omarchy-launch-app -- " : ""
        try dispatch("exec_cmd(\(Hyprland.quoted(launcher + command)))")
    }

    private func launch(_ entry: DesktopEntry, with address: String? = nil) throws {
        try whenFree()
        try execute(entry.launching(address).map(Hyprland.argument).joined(separator: " "))
    }

    private static func isInstalled(_ program: String) -> Bool {
        (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin").split(separator: ":").contains { access("\($0)/\(program)", X_OK) == 0 }
    }

    /// What the keys of GNOME do to the window in front, and here nobody's keys do.
    private func act(_ action: String) throws {
        let scene = try whenFreeToAct()
        func omarchy(_ command: String) throws {
            guard Self.isInstalled(String(command.prefix { $0 != " " })) else { throw VersaillesError.unsupported("Only Omarchy has this") }
            try execute(command)
        }
        switch action {
        case "show-desktop": return try dispatch("focus({ workspace = \"empty\" })")
        case "start-menu": return try omarchy("omarchy-menu toggle root")
        case "print-screen": return try omarchy("omarchy-capture-screenshot fullscreen save")
        default: break
        }
        let front = ShellState(scene) { _ in nil }.front
        guard let window = scene.windows.first(where: { $0.id == front?.id }) else { throw VersaillesError.invalidInput("No window in front") }
        let target = "window = \(Hyprland.window(window.id))"
        switch action {
        case "close": try dispatch("window.close({ \(target) })")
        case "maximize": try dispatch("window.fullscreen({ mode = \"maximized\", action = \"set\", \(target) })")
        case "minimize":
            // As Omarchy's own command leaves it, for its dock to bring it back.
            if Int(window.workspace.name) != nil { try dispatch("window.tag({ tag = \"+omarchy-minimized-from-\(window.workspace.name)\", \(target) })") }
            try dispatch("window.move({ workspace = \"\(Self.minimized)\", follow = false, \(target) })")
        case "half-left", "half-right":
            let isLeft = action == "half-left"
            if window.fullscreen != 0 { try dispatch("window.fullscreen({ mode = \"\(window.fillsScreen ? "fullscreen" : "maximized")\", action = \"unset\", \(target) })") }
            guard window.floating else { return try dispatch("window.move({ direction = \"\(isLeft ? "left" : "right")\", \(target) })") }
            guard let free = scene.screens.first(where: { $0.frame.contains(window.frame?.center ?? scene.pointer) })?.free else { return }
            let width = (free.size.width / 2).rounded(.down)
            try dispatch("window.resize({ x = \(Int(width)), y = \(Int(free.size.height)), \(target) })")
            try dispatch("window.move({ x = \(Int(isLeft ? free.minX : free.maxX - width)), y = \(Int(free.minY)), \(target) })")
        default: throw VersaillesError.invalidInput("No such action")
        }
    }

    // MARK: The picture

    func picture(of screen: Int, in state: ShellState, cursor: Bool) async throws -> ShellPicture {
        guard state.screens.indices.contains(screen), let name = state.screens[screen].name else { throw VersaillesError.system(operation: "capture.displays", code: 0) }
        let area = state.screens[screen].rect
        return try await withCheckedThrowingContinuation { done in
            hand.async {
                done.resume(with: Result {
                    try self.whenFree()
                    // The picture for the model shows only the person's screen.
                    guard self.overlay.vanish() else { throw VersaillesError.system(operation: "capture.overlay", code: 0) }
                    defer { self.overlay.send("Appear", Data("{}".utf8)) }
                    var bytes: UnsafeMutablePointer<UInt8>?, width: Int32 = 0, height: Int32 = 0
                    guard versailles_hyprland_picture(name, cursor ? 1 : 0, &bytes, &width, &height) != 0, let bytes else {
                        throw VersaillesError.system(operation: "capture.screen", code: 0)
                    }
                    defer { free(bytes) }
                    let pixels = LinuxScreenSource.Pixels(bytes: Array(UnsafeBufferPointer(start: bytes, count: Int(width) * Int(height) * 4)), width: Int(width), height: Int(height))
                    return ShellPicture(pixels: pixels, area: area)
                })
            }
        }
    }

    // MARK: What the person does

    func events(_ heard: @escaping @Sendable (String, Data) -> Void) -> SessionBus.Subscription {
        let id = UUID()
        lock.withLock { listeners[id] = heard }
        return SessionBus.Subscription { [self] in _ = lock.withLock { listeners.removeValue(forKey: id) } }
    }

    func returned(_ back: @escaping @Sendable () -> Void) -> SessionBus.Subscription {
        let id = UUID()
        lock.withLock { returns[id] = back }
        return SessionBus.Subscription { [self] in _ = lock.withLock { returns.removeValue(forKey: id) } }
    }

    private func tell(_ kind: String, _ details: Data) { for heard in lock.withLock({ Array(listeners.values) }) { heard(kind, details) } }

    /// From the thread of `hyprland.c`, which must not wait.
    fileprivate func heard(_ what: Int32) {
        func has(_ kind: Int) -> Bool { Int(what) & kind != 0 }
        let (key, escape, click) = (has(Int(VERSAILLES_HYPRLAND_KEY)), has(Int(VERSAILLES_HYPRLAND_ESCAPE)), has(Int(VERSAILLES_HYPRLAND_CLICK)))
        let (talk, reloaded) = (has(Int(VERSAILLES_HYPRLAND_TALK)), has(Int(VERSAILLES_HYPRLAND_RELOADED)))
        let (locked, unlocked) = (has(Int(VERSAILLES_HYPRLAND_LOCKED)), has(Int(VERSAILLES_HYPRLAND_UNLOCKED)))
        ears.async { [self] in
            if escape { tell("escape", Data("{}".utf8)) }
            if key { tell("key", Data("{}".utf8)) }
            if click, let scene = try? opened().look() {
                // What is done on the pill or in the bar is said by them.
                if !overlay.holds(scene.pointer, in: scene.layers), let place = try? JSONEncoder().encode(Place(x: scene.pointer.x, y: scene.pointer.y)) { tell("click", place) }
            }
            if talk { overlay.send("Talk", Data("{}".utf8)) }
            // The configuration starts again from nothing, and forgets what was put in it.
            if reloaded { try? install() }
            if locked {
                // Nobody is at the computer any more, and nothing of the conversation stays on it.
                overlay.stop()
                tell("left", Data("{}".utf8))
            }
            if unlocked { for back in lock.withLock({ Array(returns.values) }) { back() } }
        }
    }

    /// Puts in the configuration of Hyprland, only while it runs, the shortcut and, while a request is under way, what tells of
    /// a key and of a click. It says that there was one, to this program alone, and never which. What a program that ended
    /// without a word left there goes away.
    private func install() throws {
        let (isWatching, keys) = lock.withLock { (self.isWatching, self.keys) }
        try opened().run(Self.script(application, isWatching: isWatching, keys: keys))
    }

    static func script(_ application: String, isWatching: Bool, keys: String?) -> String {
        let name = Hyprland.quoted(application)
        return """
            versailles = versailles or {}
            local function drop(id) for _, held in pairs(versailles[id] or {}) do held:remove() end versailles[id] = nil end
            for id in pairs(versailles) do
                local process = io.open("/proc/" .. id:match("%d+$") .. "/stat")
                if process then process:close() else drop(id) end
            end
            drop(\(name))
            local function shortcut(kind) return hl.dsp.global(\(name) .. ":" .. kind) end
            local function tell(kind) hl.dispatch(shortcut(kind)) end
            local mine = { reloaded = hl.on("config.unload", function() tell("reloaded") end) }
            """ + (keys.map { "\nmine.talk = hl.bind(\(Hyprland.quoted($0)), shortcut(\"talk\"), { description = \"\(Hyprland.ownBind)\" })" } ?? "") + (isWatching ? """

            local quietly = { non_consuming = true, ignore_mods = true, transparent = true }
            mine.key = hl.on("input.keyboard.key", function(_, _, state) if state == 1 then tell("key") end end)
            mine.escape = hl.bind("Escape", shortcut("escape"), quietly)
            for button = 272, 276 do mine[button] = hl.bind("mouse:" .. button, shortcut("click"), quietly) end
            """ : "") + "\nversailles[\(name)] = mine"
    }

    /// False when the person or the desktop already uses them: the ones before stay.
    private func takeShortcut(_ accelerator: String) throws -> Bool {
        let hyprland = try opened()
        guard let wanted = Hyprland.keys(accelerator, named: { character in
            var name = [CChar](repeating: 0, count: 64)
            guard versailles_hyprland_key_name(0, character, &name, name.count) != 0 else { return nil }
            return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }) else { return false }
        let binds = try JSONDecoder().decode([Hyprland.Bind].self, from: hyprland.ask("j/binds"))
        guard !Hyprland.isTaken(wanted.key, wanted.modifiers, by: binds) else { return false }
        let before = lock.withLock { defer { keys = wanted.bind }; return keys }
        do { try install() } catch {
            lock.withLock { keys = before }
            try? install()
            return false
        }
        return true
    }

    // MARK: Beginning and end

    /// There is nothing to install: it works from the first time, on a Hyprland that has all this.
    func prepare(_: UserDefaults) async -> Bool {
        // Browsers and Qt only tell what they show to who was there first. Omarchy opens one by itself soon after the login.
        await AccessibilityBus.shared.open()
        return stateNow() != nil
    }

    func leave() {
        overlay.stop()
        guard let hyprland else { return }
        try? hyprland.run("""
            if versailles then
                for _, held in pairs(versailles[\(Hyprland.quoted(application))] or {}) do held:remove() end
                versailles[\(Hyprland.quoted(application))] = nil
            end
            """)
    }
}
