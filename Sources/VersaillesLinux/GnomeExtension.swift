import CLinux
import Foundation
import Glibc
import VersaillesCore

/// The extension of Versailles in the GNOME Shell (`Resources/linux`), the only one that may see the windows, press keys and
/// move the mouse there.
struct GnomeExtension: ShellBackend {
    private static let name = "dev.versailles.Shell", path = "/dev/versailles/Shell", extensionID = "versailles@versailles.dev"
    private let bus = SessionBus.session

    private static func arguments(_ method: String, _ arguments: Data) -> [BusArgument] {
        [.text(method), .text(String(decoding: arguments, as: UTF8.self))]
    }

    func call(_ method: String, _ arguments: Data) async throws -> Data {
        let reply = try await bus.call(Self.name, Self.path, Self.name, "Call", Self.arguments(method, arguments), timeout: .seconds(4))
        return Data((reply[0]?.text ?? "null").utf8)
    }

    func send(_ method: String, _ arguments: Data) {
        bus.send(Self.name, Self.path, Self.name, "Call", Self.arguments(method, arguments))
    }

    func callNow(_ method: String, _ arguments: Data) -> Data? {
        bus.callNow(Self.name, Self.path, Self.name, "Call", Self.arguments(method, arguments))?[0]?.text.map { Data($0.utf8) }
    }

    func state() async throws -> ShellState { try await JSONDecoder().decode(ShellState.self, from: call("Windows", Data("{}".utf8))) }
    func stateNow() -> ShellState? { callNow("Windows", Data("{}".utf8)).flatMap { try? JSONDecoder().decode(ShellState.self, from: $0) } }

    /// The whole desktop, in the pixels of the finest screen. The extension writes it as a PNG into memory.
    func picture(of _: Int, in state: ShellState, cursor: Bool) async throws -> ShellPicture {
        let file = memfd_create("versailles-screen", 1 /* closed in the programs this one starts */)
        guard file >= 0 else { throw VersaillesError.system(operation: "capture.memory", code: errno) }
        defer { close(file) }
        try await bus.call(Self.name, Self.path, Self.name, "Picture", [.handle(0), .flag(cursor)], files: [file], timeout: .seconds(5))
        let size = Int(lseek(file, 0, SEEK_END))
        var data = Data(count: max(0, size))
        let read = data.withUnsafeMutableBytes { pread(file, $0.baseAddress, size, 0) }
        guard size > 0, read == size else { throw VersaillesError.system(operation: "capture.read", code: errno) }
        guard let pixels = LinuxScreenSource.decode(data) else { throw VersaillesError.system(operation: "capture.decode", code: 0) }
        let screens = state.screens.map(\.rect)
        guard let left = screens.map(\.minX).min(), let top = screens.map(\.minY).min() else {
            throw VersaillesError.system(operation: "capture.displays", code: 0)
        }
        return ShellPicture(pixels: pixels, area: Rect(x: left, y: top, width: screens.map(\.maxX).max()! - left, height: screens.map(\.maxY).max()! - top))
    }

    func events(_ heard: @escaping @Sendable (String, Data) -> Void) -> SessionBus.Subscription {
        bus.listen(from: Self.name, interface: Self.name, member: "Event") { signal in
            guard let kind = signal.values[0]?.text, let details = signal.values[1]?.text else { return }
            heard(kind, Data(details.utf8))
        }
    }

    /// The extension leaves when the screen locks and comes back after: it knows nothing of us then.
    func returned(_ back: @escaping @Sendable () -> Void) -> SessionBus.Subscription {
        bus.listen(from: "org.freedesktop.DBus", interface: "org.freedesktop.DBus", member: "NameOwnerChanged") { signal in
            if signal.values[0]?.text == Self.name, signal.values[2]?.text?.isEmpty == false { back() }
        }
    }

    /// Adds the extension to the ones the person has on, the first time only: who turns it off later means it. GNOME finds a
    /// new extension at the next login. False while it is not there.
    func prepare(_ defaults: UserDefaults) async -> Bool {
        let key = "Versailles.extensionTurnedOn"
        // At login the two start together.
        for _ in 0..<10 {
            if (try? await state()) != nil { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        if !defaults.bool(forKey: key), versailles_extension_turn_on(Self.extensionID) != 0 {
            defaults.set(true, forKey: key)
            defaults.synchronize()
        }
        return false
    }

    /// The extension sees that this program left the bus.
    func leave() {}
}
