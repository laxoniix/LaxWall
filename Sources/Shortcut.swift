import AppKit
import Carbon.HIToolbox

struct ChooserShortcut: Codable, Equatable {
    var code: UInt32
    var modifiers: UInt32
    var label: String

    static let standard = Self(code: UInt32(kVK_ANSI_W), modifiers: UInt32(cmdKey | optionKey | controlKey | shiftKey), label: "⌃⌥⇧⌘W")
    static let off = Self(code: 0, modifiers: 0, label: "Off")

    static func from(_ event: NSEvent) -> Self? {
        let flags = event.modifierFlags
        guard flags.contains(.control) || flags.contains(.option),
              let key = event.characters(byApplyingModifiers: [])?.uppercased(), key.count == 1,
              key.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
        var mods: UInt32 = 0
        var text = ""
        for (flag, mask, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"),
                                     (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")] where flags.contains(flag) {
            mods |= UInt32(mask)
            text += symbol
        }
        return Self(code: UInt32(event.keyCode), modifiers: mods, label: text + key)
    }
}

@MainActor
final class ShortcutStore: ObservableObject {
    static let shared = ShortcutStore()
    @Published private(set) var current = ChooserShortcut.standard
    @Published private(set) var recording = false
    @Published private(set) var message: String?
    private var monitor: Any?
    private var hotKey: HotKey?
    private var action = {}
    private let key = "chooserShortcut"

    func start(action: @escaping () -> Void) {
        self.action = action
        let stored = Prefs.d.data(forKey: key).flatMap { try? JSONDecoder().decode(ChooserShortcut.self, from: $0) }
        set(stored ?? .standard, save: false)
    }

    func set(_ value: ChooserShortcut, save: Bool = true) {
        stopMonitor()
        let previous = current
        hotKey = nil
        message = nil
        if value != .off {
            guard value.modifiers & UInt32(controlKey | optionKey) != 0 else {
                current = .off
                message = "Include ⌥ or ⌃ to avoid overriding standard Mac shortcuts."
                return
            }
            hotKey = HotKey(keyCode: value.code, modifiers: value.modifiers, id: 1, handler: action)
            if hotKey == nil {
                if save && previous != .off { hotKey = HotKey(keyCode: previous.code, modifiers: previous.modifiers, id: 1, handler: action) }
                current = hotKey == nil ? .off : previous
                message = "Shortcut unavailable. Try another combination."
                return
            }
        }
        current = value
        if save { Prefs.d.set(try? JSONEncoder().encode(value), forKey: key) }
    }

    func record() {
        guard !recording else { stopRecording(); return }
        message = nil
        hotKey = nil
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            MainActor.assumeIsolated {
                if Int(event.keyCode) == kVK_Escape { self.stopRecording() }
                else if let value = ChooserShortcut.from(event) { self.set(value) }
                else { self.message = "Include ⌥ or ⌃ with a letter or number." }
            }
            return nil
        }
    }

    func stopRecording() {
        guard recording else { return }
        set(current, save: false)
    }

    private func stopMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }
}
