import Foundation
import Glibc
import VersaillesCore
import VersaillesRuntime

/// The socket where Hyprland answers `hyprctl`. Each question is a connection of its own, answered in about a millisecond.
struct Hyprland: Sendable {
    private let socket: String

    static func isHere(_ environment: [String: String]) -> Bool { Hyprland(environment) != nil }

    init?(_ environment: [String: String]) {
        guard let session = environment["HYPRLAND_INSTANCE_SIGNATURE"], !session.isEmpty, let folder = environment["XDG_RUNTIME_DIR"], !folder.isEmpty else { return nil }
        socket = "\(folder)/hypr/\(session)/.socket.sock"
    }

    /// Waits here for the answer, for a second at most.
    func ask(_ question: String) throws -> Data {
        func failure(_ step: String) -> VersaillesError { .system(operation: "hyprland.\(step)", code: errno) }
        let file = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard file >= 0 else { throw failure("socket") }
        defer { close(file) }
        var limit = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(file, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(file, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(socket.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { throw VersaillesError.system(operation: "hyprland.path", code: ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(file, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { throw failure("connect") }
        var left = Array(question.utf8)[...]
        while !left.isEmpty {
            let sent = left.withUnsafeBytes { Glibc.send(file, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL)) }
            guard sent > 0 else { throw failure("send") }
            left = left.dropFirst(sent)
        }
        var answer = Data(), block = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(file, &block, block.count)
            guard count >= 0 else { throw failure("read") }
            if count == 0 { return answer }
            answer.append(contentsOf: block[..<count])
        }
    }

    /// Runs Lua in its configuration, where everything it can do is. Hyprland says "ok", or what is wrong with it.
    func run(_ lua: String) throws {
        let answer = String(decoding: try ask("eval " + lua), as: UTF8.self)
        guard answer.trimmingCharacters(in: .whitespacesAndNewlines) == "ok" else { throw VersaillesError.system(operation: "hyprland.lua", code: 0) }
    }

    /// The text a piece of Lua gives back.
    func value(_ lua: String) throws -> String {
        let answer = String(decoding: try ask("repl " + lua), as: UTF8.self)
        guard !answer.hasPrefix("error") else { throw VersaillesError.system(operation: "hyprland.lua", code: 0) }
        return answer
    }

    /// A text inside a piece of Lua, whatever is in it.
    static func quoted(_ text: String) -> String {
        "\"" + text.utf8.map { byte in
            switch byte {
            case UInt8(ascii: "\""), UInt8(ascii: "\\"): "\\" + String(UnicodeScalar(byte))
            case 0x20...0x7E: String(UnicodeScalar(byte))
            default: String(format: "\\%03d", Int(byte))
            }
        }.joined() + "\""
    }

    /// An argument of a command, for the shell that Hyprland hands commands to.
    static func argument(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func window(_ id: UInt64) -> String { quoted("address:0x" + String(id, radix: 16)) }

    // MARK: What it shows

    /// Everything about the screen in one question, so that it is all of the same instant.
    static let everything = "[[BATCH]]j/clients;j/monitors;j/activewindow;j/cursorpos;j/locked;j/layers;repl " + exclusive
    /// The surfaces that hold the keyboard for themselves, such as a menu or a question. Without a semicolon, which ends a question.
    private static let exclusive = """
        (function() local names = {} for _, layer in ipairs(hl.get_layers()) do \
        if layer.mapped and layer.keyboard_interactivity == 1 then names[#names + 1] = layer.namespace end end return table.concat(names, string.char(10)) end)()
        """

    struct Scene {
        var windows: [Client], screens: [Monitor], front: UInt64?, pointer: Point, isLocked: Bool, layers: [Layer]
        /// Who holds the keyboard over the windows.
        var holders: [String]
    }

    struct Client: Decodable {
        struct Workspace: Decodable { var name: String }
        var address: String, mapped: Bool, hidden: Bool, visible: Bool?
        var at: [Double], size: [Double], workspace: Workspace
        var floating: Bool, pinned: Bool, fullscreen: Int, focusHistoryID: Int
        var `class`: String, initialClass: String, title: String, pid: Int32, xwayland: Bool
        var id: UInt64 { UInt64(address.dropFirst(2), radix: 16) ?? 0 }
        var frame: Rect? { at.count == 2 && size.count == 2 ? Rect(x: at[0], y: at[1], width: size[0], height: size[1]) : nil }
        var isSpecial: Bool { workspace.name.hasPrefix("special:") }
        /// Alone on the screen, and not only as large as it may be.
        var fillsScreen: Bool { fullscreen & 2 != 0 }

        /// What is drawn over what. Hyprland lists the windows of each kind from the one behind to the one in front.
        var height: Int { (isSpecial ? 10 : 0) + (pinned ? 4 : fillsScreen ? 3 : floating ? 2 : fullscreen != 0 ? 1 : 0) }
    }

    struct Monitor: Decodable {
        var name: String, x: Double, y: Double, width: Double, height: Double, scale: Double, transform: Int, focused: Bool
        var reserved: [Double]?, disabled: Bool?, mirrorOf: String?
        var activeWorkspace: Client.Workspace, specialWorkspace: Client.Workspace
        /// In points. A screen on its side says its size as if it were not.
        var frame: Rect {
            let across = (width / scale).rounded(), down = (height / scale).rounded()
            return transform % 2 == 0 ? Rect(x: x, y: y, width: across, height: down) : Rect(x: x, y: y, width: down, height: across)
        }
        /// Without the bars.
        var free: Rect {
            guard let reserved, reserved.count == 4 else { return frame }
            return Rect(x: frame.minX + reserved[0], y: frame.minY + reserved[1], width: frame.size.width - reserved[0] - reserved[2],
                        height: frame.size.height - reserved[1] - reserved[3])
        }
    }

    struct Layer: Decodable { var namespace: String, pid: Int32, x: Double, y: Double }
    private struct Levels: Decodable { var levels: [String: [Layer]] }
    private struct Active: Decodable { var address: String? }
    private struct Pointer: Decodable { var x: Double, y: Double }
    private struct Locked: Decodable { var locked: Bool }

    func look() throws -> Scene { try Self.scene(ask(Self.everything)) }

    static func scene(_ answer: Data) throws -> Scene {
        let (parts, rest) = split(answer, into: 6)
        guard parts.count == 6 else { throw VersaillesError.system(operation: "hyprland.state", code: 0) }
        let decoder = JSONDecoder()
        let pointer = try decoder.decode(Pointer.self, from: parts[3])
        let holders = String(decoding: rest, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // Whether the keyboard is free is not guessed at.
        guard !holders.hasPrefix("error") else { throw VersaillesError.system(operation: "hyprland.layers", code: 0) }
        return Scene(
            windows: try decoder.decode([Client].self, from: parts[0]),
            screens: try decoder.decode([Monitor].self, from: parts[1]).filter { $0.disabled != true && ($0.mirrorOf ?? "none") == "none" && $0.scale > 0 },
            front: try decoder.decode(Active.self, from: parts[2]).address.flatMap { UInt64($0.dropFirst(2), radix: 16) },
            pointer: Point(x: pointer.x, y: pointer.y), isLocked: try decoder.decode(Locked.self, from: parts[4]).locked,
            layers: try decoder.decode([String: Levels].self, from: parts[5]).values.flatMap { $0.levels.values.flatMap { $0 } },
            holders: holders.split(separator: "\n").map(String.init))
    }

    /// The first `count` JSON values of an answer to several questions, and what comes after them. Only blank lines are between.
    static func split(_ answer: Data, into count: Int) -> (parts: [Data], rest: Data) {
        var parts: [Data] = [], depth = 0, isText = false, isEscaped = false, start = answer.startIndex
        for index in answer.indices {
            let byte = answer[index]
            if isText {
                if isEscaped { isEscaped = false } else if byte == UInt8(ascii: "\\") { isEscaped = true } else if byte == UInt8(ascii: "\"") { isText = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): isText = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                if depth == 0 { start = index }
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                guard depth == 0 else { continue }
                parts.append(answer[start...index])
                if parts.count == count { return (parts, answer[(index + 1)...]) }
            default: break
            }
        }
        return (parts, Data())
    }

    // MARK: The keys

    /// The names of the keys, `CTRL + ALT + space`, from the way GTK writes them, `<Control><Alt>space`.
    /// - Parameter named: what XKB calls the key of a character.
    static func keys(_ accelerator: String, named: (UInt32) -> String?) -> (modifiers: Int, key: String, bind: String)? {
        var rest = accelerator[...], modifiers = 0, names: [String] = []
        for (tag, name, bit) in [("<Control>", "CTRL", 4), ("<Alt>", "ALT", 8), ("<Shift>", "SHIFT", 1), ("<Super>", "SUPER", 64)] where rest.hasPrefix(tag) {
            rest = rest.dropFirst(tag.count)
            modifiers |= bit
            names.append(name)
        }
        var key = String(rest)
        if key.hasPrefix("U"), key.count > 1, let character = UInt32(key.dropFirst(), radix: 16) {
            guard let name = named(character) else { return nil }
            key = name
        }
        guard !key.isEmpty else { return nil }
        return (modifiers, key, (names + [key]).joined(separator: " + "))
    }

    struct Bind: Decodable {
        var modmask: Int, submap: String, key: String, description: String
        /// Whether it is told of a press before anybody else and keeps it.
        var non_consuming: Bool?
    }

    static let ownBind = "Versailles"

    /// Whether the person, or their desktop, already gave these keys something to do.
    static func isTaken(_ key: String, _ modifiers: Int, by binds: [Bind]) -> Bool {
        binds.contains {
            $0.submap.isEmpty && $0.modmask == modifiers && $0.key.lowercased() == key.lowercased() && $0.non_consuming != true && $0.description != ownBind
        }
    }
}

// MARK: - As the rest of the app knows it

extension ShellState {
    /// - Parameter desktopFile: of the program a window is of, by its class.
    init(_ scene: Hyprland.Scene, desktopFile: (Hyprland.Client) -> String?) {
        let showing = Set(scene.screens.flatMap { [$0.activeWorkspace.name, $0.specialWorkspace.name] })
        let shown = Set(scene.windows.filter {
            $0.mapped && !$0.hidden && $0.visible != false && ($0.pinned || showing.contains($0.workspace.name))
        }.map(\.id))
        // While a bar or a menu has the keyboard no window does: the last one that had it gets it back.
        let front = scene.front.flatMap { shown.contains($0) ? $0 : nil }
            ?? scene.windows.filter { shown.contains($0.id) && $0.focusHistoryID >= 0 }.min { $0.focusHistoryID < $1.focusHistoryID }?.id
        let ordered = scene.windows.enumerated().filter(\.element.mapped).sorted {
            ($0.element.height, $0.offset) > ($1.element.height, $1.offset)
        }.map(\.element)
        windows = ordered.compactMap { window in
            guard let frame = window.frame else { return nil }
            // Hyprland does not tell a dialog. One floats over a larger window of its own program.
            let isDialog = window.floating && ordered.contains {
                $0.pid == window.pid && $0.id != window.id && shown.contains($0.id) && ($0.frame?.contains(frame.center) ?? false)
                    && ($0.size[0] * $0.size[1]) > frame.size.width * frame.size.height
            }
            return ShellWindow(id: window.id, pid: window.pid, title: window.title, kind: isDialog ? 3 : 0, app: desktopFile(window),
                               wmClass: window.class.isEmpty ? window.initialClass : window.class, frame: frame, focused: window.id == front,
                               x11: window.xwayland, shown: shown.contains(window.id))
        }
        screens = scene.screens.map {
            let frame = $0.frame
            return Screen(frame: [frame.minX, frame.minY, frame.size.width, frame.size.height], primary: $0.focused, scale: $0.scale, name: $0.name)
        }
        pointer = [scene.pointer.x, scene.pointer.y]
        asking = scene.isLocked || Self.asks(scene)
    }

    /// Whether the system asks for a password: the one of the administrator, of the keyring or of a key. Omarchy asks over
    /// everything, and the others in a window of a program that does only that.
    private static func asks(_ scene: Hyprland.Scene) -> Bool {
        let layers = ["polkit", "disk-lock", "recovery-key"]
        let programs = ["polkit", "policykit", "gcr-prompter", "gcr.prompter", "pinentry", "askpass"]
        return scene.layers.contains { layer in layers.contains { layer.namespace.lowercased().contains($0) } }
            || scene.windows.contains { window in
                window.mapped && programs.contains { window.class.lowercased().contains($0) || window.initialClass.lowercased().contains($0) }
            }
    }
}
