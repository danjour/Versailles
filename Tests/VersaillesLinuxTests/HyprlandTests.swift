import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesLinux

@Suite("What Hyprland says of its windows")
struct HyprlandTests {
    private static func window(_ id: String, _ title: String = "x", pid: Int = 1, at: String = "10, 20", size: String = "300, 200", workspace: String = "1",
                               floating: Bool = false, pinned: Bool = false, fullscreen: Int = 0, focus: Int = 3, wmClass: String = "org.example.App", hidden: Bool = false) -> String {
        """
        {"address": "0x\(id)", "mapped": true, "hidden": \(hidden), "visible": true, "at": [\(at)], "size": [\(size)],
         "workspace": {"address": "\(workspace)", "type": "normal", "name": "\(workspace)"}, "floating": \(floating), "monitor": 0, "class": "\(wmClass)",
         "title": "\(title)", "initialClass": "\(wmClass)", "pid": \(pid), "xwayland": false, "pinned": \(pinned), "fullscreen": \(fullscreen), "focusHistoryID": \(focus)}
        """
    }

    /// As it answers `Hyprland.everything`, with its blank lines between one thing and the next.
    private static func answer(_ windows: [String], active: String = "{}", locked: Bool = false, layers: String = "", holders: String = "",
                               special: String = "", screen: String = #""width": 1600, "height": 900, "scale": 1, "transform": 0"#) -> Data {
        Data("""
            [\(windows.joined(separator: ","))]\n\n\n[{"id": 0, "name": "DP-1", "description": "a \\"screen\\" [1]", "x": 0, "y": 0, \(screen), "focused": true, "disabled": false,
            "mirrorOf": "none", "reserved": [0, 26, 0, 0], "activeWorkspace": {"address": "1", "name": "1"}, "specialWorkspace": {"address": "", "name": "\(special)"}}]


            \(active)\n\n\n\n\n{"x": 5, "y": 6}\n\n\n{"locked": \(locked)}\n\n\n{"DP-1": {"levels": {"0": [], "3": [\(layers)]}}}\n\n\n\(holders)\n\n\n
            """.utf8)
    }

    private func state(_ answer: Data) throws -> ShellState { try ShellState(Hyprland.scene(answer)) { $0.class + ".desktop" } }

    @Test("A title may have anything in it, and each thing said is still told from the next")
    func titles() throws {
        let state = try state(Self.answer([Self.window("a1", #"}] \"x\" [{ \\ "#)], active: #"{"address": "0xa1"}"#))
        #expect(state.windows.map(\.title) == [#"}] "x" [{ \ "#])
        #expect(state.front?.id == 0xA1)
        #expect(state.front?.app == "org.example.App.desktop")
        #expect(state.pointer == [5, 6])
        #expect(state.asking == false)
    }

    @Test("The windows come from the one in front to the one behind, and what does not show is not in front")
    func order() throws {
        let state = try state(Self.answer([
            Self.window("1", focus: 2), Self.window("2", floating: true, focus: 1), Self.window("3", floating: true, focus: 4),
            Self.window("4", pinned: true, focus: 5), Self.window("5", workspace: "2", focus: 0), Self.window("6", workspace: "special:scratchpad", focus: 6),
            Self.window("7", focus: 7, hidden: true),
        ], active: #"{"address": "0x2"}"#, special: "special:scratchpad"))
        #expect(state.windows.filter(\.shown).map(\.id) == [6, 4, 3, 2, 1])
        #expect(state.front?.id == 2)
        #expect(state.windows.first { $0.id == 5 }?.shown == false, "on another workspace")
        #expect(state.windows.first { $0.id == 7 }?.shown == false, "behind the others of its group")
    }

    @Test("While a bar has the keyboard, the window in front is the last that had it")
    func barOpen() throws {
        let state = try state(Self.answer([Self.window("1", focus: 1), Self.window("2", focus: 0), Self.window("3", workspace: "9", focus: -1)]))
        #expect(state.front?.id == 2)
        #expect(try self.state(Self.answer([])).front == nil)
    }

    @Test("A window in full screen is over the others, and one only as large as it may be is under the floating ones")
    func fullScreen() throws {
        let full = try Hyprland.scene(Self.answer([Self.window("1", fullscreen: 2), Self.window("2", floating: true)]))
        #expect(full.windows.map(\.fillsScreen) == [true, false])
        #expect(ShellState(full) { _ in nil }.windows.map(\.id) == [1, 2])
        #expect(try state(Self.answer([Self.window("1", fullscreen: 1), Self.window("2", floating: true)])).windows.map(\.id) == [2, 1])
    }

    @Test("A small window over a larger one of its own program asks for an answer; one of another program, or beside it, does not")
    func dialogs() throws {
        func kind(pid: Int, at: String) throws -> Int? {
            try state(Self.answer([Self.window("1", pid: 7, size: "900, 700"), Self.window("2", pid: pid, at: at, floating: true)])).windows.first { $0.id == 2 }?.kind
        }
        #expect(try kind(pid: 7, at: "100, 100") == 3)
        #expect(try kind(pid: 8, at: "100, 100") == 0)
        #expect(try kind(pid: 7, at: "1000, 100") == 0)
    }

    @Test("The screen is locked, or somebody asks for a password: nothing is done", arguments: [
        answer([], locked: true), answer([], layers: #"{"namespace": "omarchy-polkit", "pid": 3, "x": 0, "y": 0}"#),
        answer([window("1", wmClass: "gcr-prompter")]), answer([window("1", wmClass: "org.gnupg.pinentry-qt")]),
        answer([window("1", workspace: "4", wmClass: "polkit-gnome-authentication-agent-1")]),
    ])
    func asking(_ answer: Data) throws { #expect(throws: VersaillesError.self) { try state(answer).whenFree() } }

    @Test("The bar and the notices of Omarchy are no question", arguments: ["omarchy-bar", "omarchy-notifications", "versailles", "omarchy-background"])
    func notAsking(_ layer: String) throws {
        #expect(throws: Never.self) { try state(Self.answer([Self.window("1")], layers: #"{"namespace": "\#(layer)", "pid": 3, "x": 0, "y": 0}"#)).whenFree() }
    }

    @Test("Who holds the keyboard is told, and not knowing it is a failure, never a free keyboard")
    func holders() throws {
        #expect(try Hyprland.scene(Self.answer([], holders: "omarchy-menu\nversailles")).holders == ["omarchy-menu", "versailles"])
        #expect(try Hyprland.scene(Self.answer([])).holders == [])
        #expect(throws: VersaillesError.self) { try Hyprland.scene(Self.answer([], holders: "error: attempt to call a nil value")) }
        #expect(throws: VersaillesError.self) { try Hyprland.scene(Data("unknown request".utf8)) }
    }

    @Test("A screen is told in points, also on its side", arguments: [
        (#""width": 2880, "height": 1800, "scale": 1.5, "transform": 0"#, Rect(x: 0, y: 0, width: 1920, height: 1200)),
        (#""width": 1920, "height": 1080, "scale": 1, "transform": 1"#, Rect(x: 0, y: 0, width: 1080, height: 1920)),
        (#""width": 1920, "height": 1080, "scale": 1.25, "transform": 2"#, Rect(x: 0, y: 0, width: 1536, height: 864)),
    ])
    func screens(_ screen: String, _ expected: Rect) throws {
        let scene = try Hyprland.scene(Self.answer([], screen: screen))
        #expect(scene.screens[0].frame == expected)
        #expect(scene.screens[0].free.minY == 26, "under the bar")
        #expect(ShellState(scene) { _ in nil }.screens[0].name == "DP-1")
    }

    @Test("It is known when a program has not read what was sent to it")
    func unread() throws {
        var ends: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &ends) == 0)
        defer { ends.forEach { close($0) } }
        // More than any other connection of the tests has waiting.
        let sent = write(ends[0], [UInt8](repeating: 1, count: 100_000), 100_000)
        #expect(sent == 100_000 && versailles_hyprland_unread(getpid()) >= 100_000)
        #expect(versailles_hyprland_unread(-1) == 0)
    }

    @Test("What goes into a piece of Lua or into a command stays one text, whatever is in it")
    func quoting() {
        #expect(Hyprland.quoted("a\"b\\c") == #""a\"b\\c""#)
        #expect(Hyprland.quoted("é\n1") == #""\195\169\0101""#, "a number after a letter is not taken for part of it")
        #expect(Hyprland.argument("https://example.com/?a='$(x)'&b") == #"'https://example.com/?a='\''$(x)'\''&b'"#)
        #expect(Hyprland.window(0x5A1F) == #""address:0x5a1f""#)
    }

    @Test("The shortcut is written as Hyprland reads it", arguments: [
        ("<Control><Alt>space", 12, "CTRL + ALT + space"), ("<Control><Shift>U76", 5, "CTRL + SHIFT + v"), ("F9", 0, "F9"), ("<Control>Page_Up", 4, "CTRL + Page_Up"),
    ])
    func keys(_ accelerator: String, _ modifiers: Int, _ bind: String) throws {
        let keys = try #require(Hyprland.keys(accelerator) { $0 == 0x76 ? "v" : nil })
        #expect((keys.modifiers, keys.bind) == (modifiers, bind))
        #expect(Hyprland.keys("<Control>UE7") { _ in nil } == nil, "a key without a name is not bound to something else")
    }

    @Test("Keys the desktop uses are not taken from it")
    func taken() {
        func bind(_ modifiers: Int, _ key: String, submap: String = "", description: String = "Dictation", passes: Bool = false) -> Hyprland.Bind {
            .init(modmask: modifiers, submap: submap, key: key, description: description, non_consuming: passes)
        }
        #expect(Hyprland.isTaken("space", 8, by: [bind(8, "SPACE")]))
        #expect(!Hyprland.isTaken("space", 12, by: [bind(8, "SPACE"), bind(12, "TAB")]))
        #expect(!Hyprland.isTaken("space", 8, by: [bind(8, "SPACE", submap: "resize")]), "only while another mode is on")
        #expect(!Hyprland.isTaken("space", 8, by: [bind(8, "SPACE", description: Hyprland.ownBind)]), "its own from before")
        #expect(!Hyprland.isTaken("space", 8, by: [bind(8, "SPACE", passes: true)]), "somebody who only listens")
    }

    @Test("What is a key of GNOME and no key here is asked for by name, and the keys of the programs stay keys", arguments: [
        ("q", [.command], "close"), ("m", [.command], "minimize"), ("f", [.control, .function], "maximize"), ("left", [.control, .function], "half-left"),
        ("show-desktop", [], "show-desktop"), ("print-screen", [], "print-screen"), ("f4", [], nil), ("c", [.command], nil), ("f", [.command, .control], nil),
        ("left", [.command], nil), ("return", [], nil),
    ] as [(String, Set<Modifier>, String?)])
    func actions(_ key: String, _ modifiers: Set<Modifier>, _ action: String?) throws {
        #expect(try LinuxInputDriver.windowAction(for: KeyCombo(key: key, modifiers: modifiers)) == action)
    }

    @Test("Nothing to install, and what is missing is said for this desktop")
    func permissions() async throws {
        let bench = try Bench()
        defer { bench.end() }
        let off = await bench.settings.linuxPermissionsPage(.granted, reads: false, isHyprland: true)
        #expect(off.contains { if case let .note(text) = $0 { text.contains("Hyprland 0.57") } else { false } })
        #expect(!off.contains { if case let .row(_, text) = $0 { text.contains("GNOME") } else { false } })
    }
}

@Suite("The programs of Omarchy")
struct OmarchyApplicationsTests {
    /// Files such as Omarchy brings, in a folder that goes away.
    private func entries(_ files: [String: String]) throws -> (DesktopEntries, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("versailles-omarchy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, text) in files {
            try "[Desktop Entry]\nType=Application\n\(text)\n".write(to: folder.appendingPathComponent(name + ".desktop"), atomically: true, encoding: .utf8)
        }
        return (DesktopEntries(folders: [folder.path]), folder)
    }

    @Test("A window is of the program that says its class, or whose file has that name")
    func classes() throws {
        let (entries, folder) = try entries([
            "Chat": "Name=Chat\nExec=omarchy-launch-webapp https://chat.example.com/\nStartupWMClass=chrome-chat.example.com__-Default",
            "org.example.Notes": "Name=Notes", "monitor-helper": "Name=Helper\nNoDisplay=true\nStartupWMClass=org.omarchy.top", "Monitor": "Name=Monitor\nStartupWMClass=org.omarchy.top",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(entries.entry(ofWindow: "chrome-chat.example.com__-Default")?.identifier == "Chat")
        #expect(entries.entry(ofWindow: "org.example.notes")?.identifier == "org.example.Notes")
        #expect(entries.entry(ofWindow: "changed", orAtFirst: "org.example.Notes")?.identifier == "org.example.Notes")
        #expect(entries.entry(ofWindow: "org.omarchy.top")?.identifier == "Monitor", "the one the person sees")
        #expect(entries.entry(ofWindow: "chrome-other.example.com__-Default") == nil)
        #expect(entries.entry(ofWindow: "") == nil)
    }

    @Test("What runs inside of a terminal under a name of its own is still a terminal for the gate")
    func terminals() throws {
        let (entries, folder) = try entries(["Monitor": "Name=Monitor\nStartupWMClass=org.omarchy.top", "org.example.Notes": "Name=Notes"])
        defer { try? FileManager.default.removeItem(at: folder) }
        func isShell(_ file: String?, _ executable: String) -> Bool {
            SurfaceClassifier.isShellSurface(app: applicationReference(pid: 1, desktopFile: file, entries: entries, executable: executable))
        }
        #expect(isShell("Monitor.desktop", "/usr/bin/foot"))
        #expect(isShell(nil, "/usr/bin/ghostty"))
        #expect(!isShell("org.example.Notes.desktop", "/usr/bin/notes"))
        for launcher in ["omarchy-terminal", "omarchy-agent", "herdr", "foot"] { #expect(KnownApplications.isTerminal(launcher), "\(launcher)") }
    }

    @Test("A page in a window of its own that no file tells of is known by its browser", arguments: [
        ("/opt/google/chrome/chrome", "google-chrome"), ("/usr/lib/chromium/chromium", "chromium"), ("/opt/brave-bin/brave", "brave-browser"),
    ])
    func webApplications(_ executable: String, _ browser: String) {
        let app = applicationReference(pid: 1, desktopFile: nil, wmClass: "chrome-x.example.com__-Default", entries: DesktopEntries(folders: []), executable: executable)
        #expect(app.bundleID == browser)
        #expect(KnownApplications.isBrowser(app.bundleID))
    }
}
