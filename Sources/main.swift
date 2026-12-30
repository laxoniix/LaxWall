import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A drop target on the status item works even with the popover closed.
final class VideoDropView: NSView {
    var accept: (([URL]) -> Bool)?
    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
    override func rightMouseDown(with event: NSEvent) { superview?.rightMouseDown(with: event) }
    private func files(_ sender: NSDraggingInfo) -> [URL] {
        sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let supported = files(sender).contains { VideoImport.extensions.contains($0.pathExtension.lowercased()) }
        (superview as? NSButton)?.highlight(supported)
        return supported ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { (superview as? NSButton)?.highlight(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { (superview as? NSButton)?.highlight(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        (superview as? NSButton)?.highlight(false)
        return accept?(files(sender)) ?? false
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var library: Library!
    private var wall: WallpaperController!
    private var chooser: ChooserController!
    private var picker: NSOpenPanel?
    /// Global mouse-down monitor, alive only while the popover is shown. `.transient` alone misses clicks on other
    /// menu bar items (they don't deactivate an accessory app), so any click in another app closes the popover.
    private var outsideClick: Any?
    private var playingIcon = MenuIcon.image(playing: true)
    private var pausedIcon = MenuIcon.image(playing: false)

    func applicationDidFinishLaunching(_ n: Notification) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: "com.laxoniix.laxwall").count > 1 {
            log.notice("already running, quitting this copy"); NSApp.terminate(nil); return
        }
        library = Library()
        wall = WallpaperController(library: library)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = pausedIcon
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.target = self
        statusItem.button?.setAccessibilityLabel("LaxWall")
        if let button = statusItem.button {
            let target = VideoDropView(frame: button.bounds)
            target.autoresizingMask = [.width, .height]
            target.registerForDraggedTypes([.fileURL])
            target.accept = { [weak self] urls in
                guard let self, !self.library.importing, !urls.isEmpty else { return false }
                self.library.add(urls)
                DispatchQueue.main.async { self.showLibrary() }
                return true
            }
            button.addSubview(target)
        }
        statusItem.button?.image = wall.states.values.contains(where: { $0.playing }) ? playingIcon : pausedIcon
        wall.onAnyPlayingChanged = { [weak self] playing in
            guard let self else { return }
            self.statusItem.button?.image = playing ? self.playingIcon : self.pausedIcon
        }
        wall.reevaluate()
        chooser = ChooserController(library: library, wall: wall)
        ShortcutStore.shared.start { [weak self] in self?.openChooser() }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        if library.items.isEmpty && !Prefs.d.bool(forKey: "welcomed") {
            Prefs.d.set(true, forKey: "welcomed")
            DispatchQueue.main.async { self.showLibrary() }
        }

        LocalCommands.shared.handler = { [weak self] command in self?.handle(command) }
        if Prefs.d.bool(forKey: "localCommands") { LocalCommands.shared.setEnabled(true) }
        // compile the transition shader now so the first wallpaper change does not wait for it
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { _ = TransitionGPU.shared }
        log.notice("launched, \(self.library.items.count) files, \(self.wall.screens.count) screens")
    }

    func applicationWillTerminate(_ notification: Notification) {
        library?.cancelConversions()
        wall?.shutDown()
    }

    private func handle(_ cmd: String) {
        log.notice("command \(cmd, privacy: .private)")
        let parts = cmd.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        switch parts.first {
        case "toggle": wall.togglePlayback()
        case "pause": wall.userPaused = true
        case "play": if wall.userPaused || wall.batteryPaused { wall.togglePlayback() }
        case "apply" where parts.count == 3: wall.apply(parts[1], to: target(parts[2]))
        case "none" where parts.count >= 2: wall.apply(nil, to: target(parts[1]))
        case "convert" where parts.count >= 2: library.convert(parts[1])
        case "popover": togglePopover()
        case "chooser" where parts.count >= 2: chooser.command(parts.dropFirst().joined(separator: ":"))
        case "chooser": openChooser()
        case "status": wall.dump()
        case "transition" where parts.count >= 2:
            if let t = TransitionStyle(rawValue: parts[1]) { wall.transition = t }
        default: break
        }
    }

    /// "all", a UUID, or a screen label like "MacBook"/"Ultrawide"
    private func target(_ s: String) -> String {
        if s == "all" { return s }
        if let exact = wall.screens.first(where: { $0.id == s || $0.name.lowercased() == s.lowercased() }) { return exact.id }
        // Older shortcuts used these two aliases.
        if s.lowercased() == "macbook" { return wall.screens.first(where: { $0.builtIn })?.id ?? s }
        if s.lowercased() == "ultrawide" { return wall.screens.first(where: { $0.frame.width > 2 * $0.frame.height })?.id ?? s }
        return s
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLibrary()
        return true
    }

    private func showLibrary() {
        guard !popover.isShown, picker == nil else { return }
        togglePopover()
    }

    private func pickFiles() {
        guard picker == nil, !library.importing else { return }
        popover.performClose(nil)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = VideoImport.extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Add videos"
        panel.message = "Copy videos into Movies/Wallpapers. Originals stay in place."
        picker = panel
        NSApp.activate()
        panel.begin { [weak self] result in
            guard let self else { return }
            let urls = self.picker?.urls ?? []
            self.picker = nil
            if result == .OK { self.library.add(urls) }
            self.showLibrary()
        }
    }

    @objc func togglePopover() {
        if let picker { picker.makeKeyAndOrderFront(nil); return }
        if popover.isShown { popover.performClose(nil); return }
        guard let button = statusItem.button else { return }
        // The SwiftUI tree exists only while the popover is shown.
        let view = PopoverView(library: library, wall: wall, openFolder: { [weak self] in
            guard let self else { return }
            NSWorkspace.shared.open(self.library.folder)
            self.popover.performClose(nil)
        }, openChooser: { [weak self] in self?.openChooser() }, quit: { NSApp.terminate(nil) },
           addVideos: { [weak self] in self?.pickFiles() },
           heightLimit: (button.window?.screen?.visibleFrame.height ?? 700) - 38)
        let host = NSHostingController(rootView: view)
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        library.refreshForPresentation()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate()
        popover.contentViewController?.view.window?.makeKey()
        // Global monitors never see clicks in this app, so clicks inside the popover and on our own icon (toggle) are unaffected.
        if outsideClick == nil {
            outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { if self?.popover.isShown == true { self?.popover.performClose(nil) } }
            }
        }
    }

    func openChooser() {
        guard picker == nil else { return }
        if !chooser.isOpen && !library.items.contains(where: { $0.kind == .playable }) {
            showLibrary()
            return
        }
        if popover.isShown { popover.performClose(nil) }
        chooser.toggle()
    }

    func popoverDidClose(_ n: Notification) {
        if let m = outsideClick { NSEvent.removeMonitor(m); outsideClick = nil }
        ShortcutStore.shared.stopRecording()
        popover.contentViewController = nil
    }
}

// MARK: - entry

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--send"), i + 1 < args.count {
    guard MainActor.assumeIsolated({ LocalCommands.send(args[i + 1]) }) else {
        FileHandle.standardError.write(Data("Open LaxWall and enable Local commands in Settings.\n".utf8))
        exit(1)
    }
    exit(0)
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
