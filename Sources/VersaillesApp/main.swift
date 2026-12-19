import AppKit

// SwiftPM launches a bare executable. Embed the launch metadata directly in Mach-O.
// The loader reads these bytes on every supported macOS; Swift never accesses the array.
#if compiler(>=6.4)
@available(macOS 26, *)
@used @section("__TEXT,__info_plist")
private let launchMetadata: InlineArray<71, UInt8> = [
    // <plist version="1.0"><dict>
    60, 112, 108, 105, 115, 116, 32, 118, 101, 114, 115, 105, 111, 110, 61, 34, 49, 46, 48, 34, 62, 60, 100, 105, 99, 116, 62,
    // <key>LSUIElement</key><true/>
    60, 107, 101, 121, 62, 76, 83, 85, 73, 69, 108, 101, 109, 101, 110, 116, 60, 47, 107, 101, 121, 62, 60, 116, 114, 117, 101, 47, 62,
    // </dict></plist>
    60, 47, 100, 105, 99, 116, 62, 60, 47, 112, 108, 105, 115, 116, 62,
]
#endif

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let delegate = MenuController()
application.delegate = delegate
application.run()
