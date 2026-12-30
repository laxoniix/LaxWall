import Foundation

/// Local-only automation. No receiver is registered until the user opts in.
/// A named message port avoids broadcasting wallpaper filenames to observers.
/// Like other local automation, this trusts processes in the same login session.
@MainActor
final class LocalCommands: ObservableObject {
    static let shared = LocalCommands()
    #if LAXWALL_TEST
    private static let channel = Prefs.suite as CFString
    #else
    private static let channel = "com.laxoniix.laxwall.controls" as CFString
    #endif
    private var port: CFMessagePort?
    var handler: ((String) -> Void)?
    @Published private(set) var enabled = false
    @Published private(set) var error: String?

    func setEnabled(_ on: Bool) {
        error = nil
        if let port { CFMessagePortInvalidate(port) }
        port = nil
        enabled = false
        if on {
            port = CFMessagePortCreateLocal(nil, Self.channel, { _, _, data, _ in
                guard let data, let command = LocalCommands.decode(data as Data) else { return nil }
                MainActor.assumeIsolated {
                    let receiver = LocalCommands.shared
                    if receiver.enabled { receiver.handler?(command) }
                }
                return nil
            }, nil, nil)
            if let port {
                CFMessagePortSetDispatchQueue(port, .main)
                enabled = true
            } else {
                error = "Couldn’t register the local command channel."
            }
        }
        Prefs.d.set(enabled, forKey: "localCommands")
    }

    nonisolated static func decode(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= 2048, let text = String(data: data, encoding: .utf8),
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return text
    }

    static func send(_ text: String) -> Bool {
        let data = Data(text.utf8)
        guard decode(data) != nil, let remote = CFMessagePortCreateRemote(nil, channel) else { return false }
        return CFMessagePortSendRequest(remote, 1, data as CFData, 1, 0, nil, nil) == kCFMessagePortSuccess
    }
}
