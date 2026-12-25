import Foundation
import VersaillesCore
import VersaillesRuntime

/// One window, as the shell tells it. In points of the screen, the same the mouse moves in.
struct ShellWindow: Sendable, Equatable {
    var id: UInt64
    var pid: Int32
    var title: String
    /// `MetaWindowType`: 0 normal, 1 desktop, 2 dock, 3 dialog, 4 modal dialog; the menus come from 8 on.
    var kind = 0
    /// The file that describes its application, `org.gnome.Calculator.desktop`.
    var app: String?
    var wmClass: String?
    var frame: Rect
    /// With the shadow around it. Nil from an older extension, and from Hyprland, which does not tell.
    var surface: Rect?
    var focused: Bool
    /// Drawn by the layer for old programs, which counts in pixels.
    var x11: Bool
    var shown: Bool

    /// A program's own window, not its menus nor the desktop.
    var isMain: Bool { [0, 3, 4, 5].contains(kind) }

    /// The window as its program counts it, told by the size the program gives: Chrome's has the shadow, most have not.
    /// Nil when it is the size of neither.
    func place(sized root: Rect?) -> Rect? { match(root)?.place }

    /// `scale`: the pixels an old program counts in each point, on a screen that shows everything larger.
    private func match(_ root: Rect?) -> (place: Rect, scale: Double)? {
        guard let root else { return nil }
        let places = [frame, surface].compactMap { $0 }.filter { $0.size.width > 0 && $0.size.height > 0 }
        if let place = places.first(where: { abs($0.size.width - root.size.width) < 2 && abs($0.size.height - root.size.height) < 2 }) { return (place, 1) }
        guard x11 else { return nil }
        for place in places {
            let scale = root.size.width / place.size.width
            if scale > 1, abs(root.size.height / place.size.height - scale) < 0.02 * scale { return (place, scale) }
        }
        return nil
    }

    /// From what a program says to the screen. Some count from the shadow around the window, and say so in the place of the
    /// window itself or in its size.
    func layout(root: Rect?) -> WindowLayout {
        let (place, scale) = match(root) ?? (frame, 1)
        return WindowLayout(offset: Point(x: place.minX - (root?.minX ?? 0) / scale, y: place.minY - (root?.minY ?? 0) / scale), scale: scale)
    }

    var appRef: AppRef { applicationReference(pid: pid, desktopFile: app, wmClass: wmClass, title: title) }
}

extension ShellWindow: Decodable {
    enum CodingKeys: CodingKey { case id, pid, title, kind, app, wmClass, frame, surface, focused, x11, shown }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UInt64.self, forKey: .id)
        pid = try values.decode(Int32.self, forKey: .pid)
        title = try values.decode(String.self, forKey: .title)
        kind = try values.decode(Int.self, forKey: .kind)
        app = try values.decodeIfPresent(String.self, forKey: .app)
        wmClass = try values.decodeIfPresent(String.self, forKey: .wmClass)
        frame = try Rect(numbers: values.decode([Double].self, forKey: .frame))
        surface = try values.decodeIfPresent([Double].self, forKey: .surface).map(Rect.init(numbers:))
        focused = try values.decode(Bool.self, forKey: .focused)
        x11 = try values.decode(Bool.self, forKey: .x11)
        shown = try values.decode(Bool.self, forKey: .shown)
    }
}

/// Where the window of a program is, for the places it tells.
struct WindowLayout: Equatable, Sendable {
    var offset: Point
    var scale = 1.0

    func onScreen(_ rect: Rect) -> Rect {
        let rect = rect.divided(by: scale)
        return Rect(x: rect.minX + offset.x, y: rect.minY + offset.y, width: rect.size.width, height: rect.size.height)
    }

    func inWindow(_ point: Point) -> Point { Point(x: (point.x - offset.x) * scale, y: (point.y - offset.y) * scale) }
}

extension Rect {
    func divided(by scale: Double) -> Rect {
        scale == 1 ? self : Rect(x: minX / scale, y: minY / scale, width: size.width / scale, height: size.height / scale)
    }

    init(numbers: [Double]) throws {
        guard numbers.count == 4 else { throw VersaillesError.system(operation: "shell.frame", code: 0) }
        self.init(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}

struct ShellState: Decodable, Sendable {
    /// Some screen shows everything larger, and then not every program counts the same way.
    var isEnlarged: Bool { screens.contains { $0.scale != 1 } }

    func scale(of window: ShellWindow) -> Double { screens.first { $0.rect.contains(window.frame.center) }?.scale ?? 1 }

    struct Screen: Decodable, Sendable {
        var frame: [Double]
        var primary: Bool
        var scale: Double
        /// What Hyprland calls it. GNOME takes the picture of all of them at once, and needs no name.
        var name: String?
        var rect: Rect { (try? Rect(numbers: frame)) ?? Rect(x: 0, y: 0, width: 0, height: 0) }
    }

    /// The one in front first.
    var windows: [ShellWindow]
    var screens: [Screen]
    var pointer: [Double]
    var overview = false
    /// The system asks the person something over everything, as the administrator's password. Nil from an older extension:
    /// after an update, the one GNOME loaded at the last login stays until the next.
    var asking: Bool?

    /// The window that has the keyboard. None does in the overview, which is how a session starts, nor while a balloon of a
    /// program is open: it is then the one on top.
    var front: ShellWindow? { windows.first { $0.focused } ?? windows.first { $0.shown && $0.isMain } }

    func whenFree() throws -> Self {
        guard asking != true else { throw VersaillesError.unsupported("The system is asking the person something") }
        return self
    }

    /// The window of a program to read: the one with the keyboard, else the one in front of its others.
    func window(of pid: Int32) -> ShellWindow? {
        let own = windows.filter { $0.pid == pid && $0.shown && $0.isMain }
        return own.first { $0.focused } ?? own.first
    }

    /// The window a click at `point` would reach.
    func window(at point: Point) -> ShellWindow? { windows.first { $0.shown && $0.frame.contains(point) } }
}

/// A picture of the screen, or of all of them together, and the place of what it shows.
struct ShellPicture: Sendable {
    var pixels: LinuxScreenSource.Pixels
    var area: Rect
}

/// What Wayland leaves only to the desktop: the windows, the mouse, the keys, the picture of the screen, and what is shown over
/// everything. Each desktop does it in its own way; what they are asked for is the same (`docs/arquitetura/linux.md`).
protocol ShellBackend: Sendable {
    /// Every window and screen, at the same instant.
    func state() async throws -> ShellState
    /// The same, waiting here for the answer. Nil without one.
    func stateNow() -> ShellState?
    /// The arguments and the answer are JSON.
    func call(_ method: String, _ arguments: Data) async throws -> Data
    /// Without waiting for it, and after everything asked before.
    func send(_ method: String, _ arguments: Data)
    func callNow(_ method: String, _ arguments: Data) -> Data?
    func picture(of screen: Int, in state: ShellState, cursor: Bool) async throws -> ShellPicture
    /// What the person does, told to this program and no other.
    func events(_ heard: @escaping @Sendable (String, Data) -> Void) -> SessionBus.Subscription
    /// The desktop is back after it was away, as when the screen was locked, and knows nothing of this program.
    func returned(_ back: @escaping @Sendable () -> Void) -> SessionBus.Subscription
    /// Gets it ready the first time. False when the person has something to do before.
    func prepare(_ defaults: UserDefaults) async -> Bool
    /// Before the program ends.
    func leave()
}

/// The desktop this program runs on.
struct DesktopShell: Sendable {
    static let isHyprland = Hyprland.isHere(ProcessInfo.processInfo.environment)
    private static let backend: any ShellBackend = isHyprland ? HyprlandShell.shared : GnomeExtension()
    /// As its programs name it in `OnlyShowIn`.
    static let name = isHyprland ? "Hyprland" : "GNOME"
    private var backend: any ShellBackend { Self.backend }

    /// Nothing to tell, which is answered with `null`. Read as an optional, `try?` would take it for a failure.
    struct None: Codable, Sendable {
        init() {}
        init(from _: Decoder) throws {}
    }

    @discardableResult
    func call<Answer: Decodable>(_ method: String, _ arguments: some Encodable & Sendable = None(),
                                 as answer: Answer.Type = None.self) async throws -> Answer {
        try await JSONDecoder().decode(Answer.self, from: backend.call(method, JSONEncoder().encode(arguments)))
    }

    /// Without waiting for it, and after everything asked before.
    func send(_ method: String, _ arguments: some Encodable & Sendable = None()) {
        guard let data = try? JSONEncoder().encode(arguments) else { return }
        backend.send(method, data)
    }

    /// Waiting here for the answer, for the few places that cannot wait otherwise. Nil without one.
    func callNow<Answer: Decodable>(_ method: String, _ arguments: some Encodable & Sendable = None(), as answer: Answer.Type) -> Answer? {
        guard let data = try? JSONEncoder().encode(arguments), let reply = backend.callNow(method, data) else { return nil }
        return try? JSONDecoder().decode(Answer.self, from: reply)
    }

    func stateNow() -> ShellState? { backend.stateNow() }

    /// Whether the desktop answers this program, waiting for it.
    func answersNow() -> Bool { stateNow() != nil }

    /// "" when nothing is copied, nil when it is something else than text or nobody knows.
    func copiedText() -> String? { callNow("Copied", as: String.self) }

    /// How many times something was copied. A clock when an older extension does not count: then no copy is said to have failed.
    func copies() -> Int { callNow("Copies", as: Int.self) ?? Int(DispatchTime.now().uptimeNanoseconds) }

    /// None while the system asks the person something: that is only for them, and what is behind it waits.
    func state() async throws -> ShellState { try await backend.state().whenFree() }

    func answers() async -> Bool { (try? await backend.state()) != nil }

    /// Of one screen, or of a larger area with it inside. It never becomes a file.
    func picture(of screen: Int, in state: ShellState, cursor: Bool) async throws -> ShellPicture {
        try await backend.picture(of: screen, in: state, cursor: cursor)
    }

    func events(_ heard: @escaping @Sendable (String, Data) -> Void) -> SessionBus.Subscription { backend.events(heard) }
    func returned(_ back: @escaping @Sendable () -> Void) -> SessionBus.Subscription { backend.returned(back) }
    func prepare(_ defaults: UserDefaults) async -> Bool { await backend.prepare(defaults) }
    func leave() { backend.leave() }
}
