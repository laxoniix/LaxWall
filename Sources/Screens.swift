import AppKit

/// A connected display, keyed by its stable UUID (survives unplug/replug and reordering).
struct ScreenInfo: Identifiable, Equatable {
    let id: String          // display UUID
    let displayID: CGDirectDisplayID
    var name: String        // short label for the UI
    let frame: NSRect
    let pixelSize: CGSize
    let builtIn: Bool
}

enum Screens {
    static func displayID(_ s: NSScreen) -> CGDirectDisplayID {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    static func uuid(_ id: CGDirectDisplayID) -> String {
        guard let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "display-\(id)" }
        return CFUUIDCreateString(nil, u) as String
    }

    static func info(_ s: NSScreen) -> ScreenInfo {
        let did = displayID(s)
        let builtIn = CGDisplayIsBuiltin(did) != 0
        let px = CGSize(width: s.frame.width * s.backingScaleFactor, height: s.frame.height * s.backingScaleFactor)
        return ScreenInfo(id: uuid(did), displayID: did, name: label(for: s, builtIn: builtIn), frame: s.frame,
                          pixelSize: px, builtIn: builtIn)
    }

    static func label(for s: NSScreen, builtIn: Bool) -> String {
        let n = s.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? (builtIn ? "Built-in Display" : "Display") : n
    }

    static func numbered(_ screens: [ScreenInfo]) -> [ScreenInfo] {
        let counts = Dictionary(grouping: screens, by: { $0.name })
        var seen = [String: Int]()
        return screens.map { screen in
            var copy = screen
            if (counts[screen.name]?.count ?? 0) > 1 {
                seen[screen.name, default: 0] += 1
                copy.name = "\(seen[screen.name] ?? 1) · \(screen.name)"
            }
            return copy
        }
    }

    static func current() -> [ScreenInfo] {
        numbered(NSScreen.screens.map(info).sorted { a, b in
            if a.builtIn != b.builtIn { return !a.builtIn }
            if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
            return a.frame.minY > b.frame.minY
        })
    }

    static func normalizedTarget(_ target: String, screens: [ScreenInfo]) -> String {
        if screens.count == 1 { return screens[0].id }
        return screens.contains(where: { $0.id == target }) ? target : "all"
    }

    static func screen(for id: String) -> NSScreen? {
        NSScreen.screens.first { uuid(displayID($0)) == id }
    }
}

/// UserDefaults wrapper. Everything persisted lives here.
enum Prefs {
    #if LAXWALL_TEST
    static let suite = "laxwall.tests." + UUID().uuidString
    static let d = UserDefaults(suiteName: suite)!
    #else
    static let d = UserDefaults.standard
    #endif

    static func wallpaper(for screen: String) -> String? { d.string(forKey: "wallpaper.\(screen)") }
    static func setWallpaper(_ name: String?, for screen: String) {
        if let name { d.set(name, forKey: "wallpaper.\(screen)") } else { d.removeObject(forKey: "wallpaper.\(screen)") }
    }

    /// "all" or a screen UUID
    static var target: String {
        get { d.string(forKey: "target") ?? "all" }
        set { d.set(newValue, forKey: "target") }
    }

    static var pauseOnBattery: Bool {
        get { d.object(forKey: "pauseOnBattery") as? Bool ?? true }
        set { d.set(newValue, forKey: "pauseOnBattery") }
    }

    static var userPaused: Bool {
        get { d.bool(forKey: "userPaused") }
        set { d.set(newValue, forKey: "userPaused") }
    }
}
