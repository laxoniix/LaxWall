import AppKit
import AVFoundation
import IOKit.ps

/// One looping, muted player per *file*. When both screens show the same video they share it,
/// so the video is decoded once. It plays while at least one screen wants it to.
@MainActor
final class SharedPlayer {
    let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    var users: Set<String> = []
    private var wants: Set<String> = []

    init(url: URL) {
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: LocalMedia.asset(url)))
    }

    func want(_ screen: String, _ on: Bool) {
        let was = !wants.isEmpty
        if on { wants.insert(screen) } else { wants.remove(screen) }
        let now = !wants.isEmpty
        if now != was { if now { player.play() } else { player.pause() } }
    }

    func stop() { wants.removeAll(); player.pause(); looper?.disableLooping(); looper = nil; player.removeAllItems() }
}

@MainActor
final class PlayerPool {
    private var byFile: [String: SharedPlayer] = [:]
    func acquire(_ file: String, url: URL, for screen: String) -> SharedPlayer {
        let sp = byFile[file] ?? SharedPlayer(url: url)
        byFile[file] = sp
        sp.users.insert(screen)
        return sp
    }
    func retainForFade(_ key: String, for screen: String) -> SharedPlayer? {
        guard let existing = byFile[key] else { return nil }
        existing.users.insert(screen)
        return existing
    }
    func release(_ file: String, for screen: String) {
        guard let sp = byFile[file] else { return }
        sp.want(screen, false)
        sp.users.remove(screen)
        if sp.users.isEmpty { sp.stop(); byFile[file] = nil }
    }
    var count: Int { byFile.count }
}

/// One desktop-level window per screen, filled with an AVPlayerLayer.
@MainActor
final class ScreenPlayer {
    let screenID: String
    let window: NSWindow
    private let host = NSView()
    private let pool: PlayerPool
    private(set) var file: String?
    private var shared: SharedPlayer?
    private var layer: AVPlayerLayer?
    private var readyObs: NSKeyValueObservation?
    private var transition: TransitionRun?
    private var occObs: NSObjectProtocol?
    private(set) var occluded = false
    private(set) var playing = false
    var onOcclusion: (() -> Void)?

    init(screenID: String, screen: NSScreen, pool: PlayerPool) {
        self.screenID = screenID
        self.pool = pool
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        window.ignoresMouseEvents = true
        window.isOpaque = true
        window.hasShadow = false
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.animationBehavior = .none
        window.title = "LaxWall"
        host.wantsLayer = true
        host.layer?.masksToBounds = true
        host.layer?.backgroundColor = NSColor.black.cgColor
        window.contentView = host
        window.setFrame(screen.frame, display: false)
        window.alphaValue = 0
        occObs = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateOcclusion() }
        }
    }

    func updateOcclusion() {
        let occ = window.isVisible && window.alphaValue > 0 && !window.occlusionState.contains(.visible)
        if occ != occluded {
            occluded = occ
            log.notice("occlusion \(self.screenID.prefix(8), privacy: .private): \(occ ? "covered" : "visible", privacy: .private)")
            onOcclusion?()
        }
    }

    func move(to screen: NSScreen) {
        if window.frame != screen.frame {
            transition?.finish()
            window.setFrame(screen.frame, display: false)
            layoutVideo()
        }
    }

    private var framing = Framing()
    private var aspect: CGFloat = 16 / 9
    private var watchdog: Timer?
    var onFailure: ((String) -> Void)?

    private func layoutVideo() {
        var rect = framing.rect(in: host.bounds.size, aspect: aspect)
        if !host.isFlipped { rect.origin.y = host.bounds.height - rect.maxY }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.frame = rect
        CATransaction.commit()
    }

    // Keep the last visible frame until the incoming layer has one. The outgoing
    // player belongs to this screen, even if another request cancels the observer.
    private struct Outgoing {
        let key: String
        let layer: AVPlayerLayer
        let player: SharedPlayer
        let mapping: SIMD4<Float>
    }
    private var outgoing: Outgoing?
    private var currentKey: String?
    private var fadeID: String { screenID + "#fade" }

    private func releaseOutgoing() {
        guard let old = outgoing else { return }
        old.layer.removeFromSuperlayer()
        pool.release(old.key, for: fadeID)
        outgoing = nil
    }

    func load(_ url: URL, name: String, key: String, aspect: CGFloat = 16 / 9,
              framing: Framing = Framing()) {
        if key == currentKey {
            if self.framing != framing || self.aspect != aspect {
                transition?.finish()
                self.framing = framing
                self.aspect = aspect
                layoutVideo()
            }
            return
        }
        watchdog?.invalidate()
        readyObs = nil
        transition?.finish()
        if let oldKey = currentKey, let oldLayer = layer {
            if oldLayer.opacity > 0 { releaseOutgoing() }
            if oldLayer.opacity > 0, let old = pool.retainForFade(oldKey, for: fadeID) {
                old.want(fadeID, playing)
                outgoing = Outgoing(key: oldKey, layer: oldLayer, player: old,
                                    mapping: self.framing.mapping(in: host.bounds.size, aspect: self.aspect))
            } else {
                // A newer request overtook this one before its first frame.
                oldLayer.removeFromSuperlayer()
            }
            pool.release(oldKey, for: screenID)
        }
        let next = pool.acquire(key, url: url, for: screenID)
        file = name
        currentKey = key
        shared = next
        playing = false
        let incoming = AVPlayerLayer(player: next.player)
        self.framing = framing
        self.aspect = aspect
        incoming.videoGravity = .resize
        incoming.opacity = 0
        host.layer?.addSublayer(incoming)
        layer = incoming
        layoutVideo()
        let center = pointerCenter()
        let identity = ObjectIdentifier(incoming)
        readyObs = incoming.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] observed, _ in
            guard observed.isReadyForDisplay else { return }
            DispatchQueue.main.async { self?.present(identity, center: center) }
        }
        #if !LAXWALL_TEST
        if !window.isVisible { window.orderFront(nil) }
        #endif
        updateOcclusion()
    }

    private func present(_ identity: ObjectIdentifier, center: CGPoint) {
        guard let layer, ObjectIdentifier(layer) == identity, readyObs != nil, let shared else { return }
        readyObs = nil
        watchdog?.invalidate()
        let style = TransitionStyle.saved
        if let old = outgoing, old.player !== shared, style != .none, playing,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
           window.isVisible, !occluded, window.alphaValue > 0,
           let run = TransitionRun(host: host, from: old.player.player, to: shared.player,
                                   style: style, center: center, mapA: old.mapping,
                                   mapB: framing.mapping(in: host.bounds.size, aspect: aspect), onDone: { [weak self] in self?.finishSwap() }) {
            transition = run
        } else {
            finishSwap()
        }
        if window.alphaValue == 0 { window.alphaValue = 1 }
        updateOcclusion()
    }

    private func finishSwap() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.opacity = 1
        releaseOutgoing()
        CATransaction.commit()
        transition = nil
    }

    /// Pointer position in this screen as 0-1 (top-left origin); the screen centre if the pointer is elsewhere.
    private func pointerCenter() -> CGPoint {
        let f = window.frame, m = NSEvent.mouseLocation
        guard f.contains(m), f.width > 0, f.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: (m.x - f.minX) / f.width, y: 1 - (m.y - f.minY) / f.height)
    }

    func unload() {
        watchdog?.invalidate()
        transition?.finish(); transition = nil
        releaseOutgoing()
        if let currentKey { pool.release(currentKey, for: screenID) }
        currentKey = nil
        file = nil
        layer?.removeFromSuperlayer()
        shared = nil; layer = nil; readyObs = nil
        playing = false
        window.orderOut(nil)
        window.alphaValue = 0
        occluded = false
    }

    #if LAXWALL_TEST
    var readyForTest: Bool { layer?.isReadyForDisplay == true }
    #endif
    var rate: Float { shared?.player.rate ?? 0 }

    func setPlaying(_ on: Bool) {
        if !on { transition?.finish(); watchdog?.invalidate() }
        else if readyObs != nil, watchdog?.isValid != true, let key = currentKey {
            watchdog = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.currentKey == key, self.readyObs != nil, self.playing else { return }
                    self.onFailure?(key)
                }
            }
        }
        outgoing?.player.want(fadeID, on)
        guard let shared, on != playing else { return }
        playing = on
        shared.want(screenID, on)
    }

    func close() {
        unload()
        if let occObs { NotificationCenter.default.removeObserver(occObs) }
        window.close()
    }
}

struct ScreenState: Equatable {
    var file: String?
    var playing: Bool
    var reason: String?   // why it is paused
}

/// Owns the per-screen players and every pause condition. Purely event-driven.
@MainActor
final class WallpaperController: ObservableObject {
    @Published private(set) var screens: [ScreenInfo] = []
    @Published private(set) var states: [String: ScreenState] = [:]
    @Published var userPaused = Prefs.userPaused { didSet { Prefs.userPaused = userPaused; restoreSelections() } }
    @Published var pauseOnBattery = Prefs.pauseOnBattery {
        didSet {
            Prefs.pauseOnBattery = pauseOnBattery
            batteryOverride = false
            restoreSelections()
        }
    }
    @Published private(set) var batteryOverride = false
    var batteryPaused: Bool { pauseOnBattery && onBattery && !batteryOverride }

    func togglePlayback() {
        if batteryPaused {
            batteryOverride = true
            userPaused = false
        } else {
            userPaused.toggle()
        }
    }
    @Published private(set) var onBattery = false
    @Published var transition = TransitionStyle.saved { didSet { Prefs.d.set(transition.rawValue, forKey: "transition") } }

    var onAnyPlayingChanged: ((Bool) -> Void)?
    private var players: [String: ScreenPlayer] = [:]
    private let pool = PlayerPool()
    private let library: Library
    @Published var collection = CollectionSettings.read() {
        didSet {
            collection.save()
            restoreSelections()
        }
    }
    @Published private(set) var unavailable = Set<String>()
    #if LAXWALL_TEST
    var decoderCount: Int { pool.count }
    var allReady: Bool { players.values.allSatisfy { $0.readyForTest } }
    var timerActive: Bool { plannerTimer?.isValid ?? false }
    func simulateSleep(_ value: Bool, locked: Bool = false) {
        screensAsleep = value
        self.locked = locked
        restoreSelections()
    }
    #endif
    private var plannerTimer: Timer?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var powerSource: CFRunLoopSource?

    func shutDown() {
        plannerTimer?.invalidate()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        powerSource = nil
        for player in players.values { player.close() }
        players.removeAll()
    }
    private var screensAsleep = false, systemAsleep = false, locked = false, sessionInactive = false
    private var lastAny: Bool?

    #if LAXWALL_TEST
    init(previewWith library: Library) {
        self.library = library
        screens = Screens.current()
        for s in screens { states[s.id] = ScreenState(file: Prefs.wallpaper(for: s.id), playing: Prefs.wallpaper(for: s.id) != nil, reason: nil) }
        if let last = screens.last, states[last.id]?.file != nil { states[last.id]?.playing = false; states[last.id]?.reason = "covered" }
    }

    #endif

    init(library: Library) {
        self.library = library
        let nc = NotificationCenter.default, ws = NSWorkspace.shared.notificationCenter, dnc = DistributedNotificationCenter.default()
        let screenObserver = nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcile() }
        }
        observers.append((nc, screenObserver))
        let flags: [(NotificationCenter, Notification.Name, (WallpaperController) -> Void)] = [
            (nc, .NSSystemTimeZoneDidChange, { _ in }),
            (nc, .NSSystemClockDidChange, { _ in }),
            (ws, NSWorkspace.screensDidSleepNotification, { $0.screensAsleep = true }),
            (ws, NSWorkspace.screensDidWakeNotification, { $0.screensAsleep = false }),
            (ws, NSWorkspace.willSleepNotification, { $0.systemAsleep = true }),
            (ws, NSWorkspace.didWakeNotification, { $0.systemAsleep = false; $0.screensAsleep = false }),
            (ws, NSWorkspace.sessionDidResignActiveNotification, { $0.sessionInactive = true }),
            (ws, NSWorkspace.sessionDidBecomeActiveNotification, { $0.sessionInactive = false }),
            (dnc, Notification.Name("com.apple.screenIsLocked"), { $0.locked = true }),
            (dnc, Notification.Name("com.apple.screenIsUnlocked"), { $0.locked = false }),
        ]
        for (center, name, apply) in flags {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    apply(self)
                    log.notice("event \(n.name.rawValue, privacy: .private)")
                    self.restoreSelections()
                }
            }
            observers.append((center, observer))
        }
        onBattery = Self.readBattery()
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let controller = Unmanaged<WallpaperController>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                let value = WallpaperController.readBattery()
                if value != controller.onBattery { controller.setBattery(value) }
            }
        }, context)?.takeRetainedValue() {
            powerSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        }
        library.onChange = { [weak self] in self?.restoreSelections() }
        if let session = CGSessionCopyCurrentDictionary() as? [String: Any] {
            locked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
        }
        reconcile()
    }

    deinit {
        if let powerSource { CFRunLoopSourceInvalidate(powerSource) }
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    func setBattery(_ value: Bool) {
        onBattery = value
        batteryOverride = false
        restoreSelections()
    }

    static func readBattery() -> Bool {
        guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(snap)?.takeUnretainedValue() as String? else { return false }
        return type == "Battery Power"
    }

    /// Screens plugged/unplugged/rearranged: create, move or drop windows.
    func reconcile() {
        reconcile(Screens.current(), resolve: Screens.screen)
    }

    func reconcile(_ now: [ScreenInfo], resolve: (String) -> NSScreen?) {
        screens = now
        let ids = Set(now.map(\.id))
        for (id, p) in players where !ids.contains(id) {
            log.notice("screen gone \(id, privacy: .private)")
            p.close(); players[id] = nil
        }
        for s in now {
            guard let ns = resolve(s.id) else { continue }
            if let p = players[s.id] { p.move(to: ns) }
            else {
                let p = ScreenPlayer(screenID: s.id, screen: ns, pool: pool)
                p.onFailure = { [weak self] key in self?.library.markFailed(key) }
                p.onOcclusion = { [weak self] in self?.reevaluate() }
                players[s.id] = p
            }
        }
        restoreSelections()
    }

    func toggleFavorite(_ name: String) {
        if collection.favorites.contains(name) { collection.favorites.removeAll { $0 == name } }
        else { collection.favorites.append(name) }
    }

    func setPlan(_ plan: PlaybackPlan, target: String) {
        var next = collection
        for id in targetIDs(target) {
            if plan.mode == .manual { Prefs.setWallpaper(states[id]?.file, for: id) }
            next.plans[id] = plan
        }
        collection = next
    }

    func saveFrame(_ framing: Framing, name: String, id: String) {
        guard targetIDs(id).count == 1, library.item(named: name)?.kind == .playable else { return }
        var next = collection
        next.frames[id, default: [:]][name] = framing
        if states[id]?.file != name {
            next.plans[id]?.mode = .manual
            Prefs.setWallpaper(name, for: id)
        }
        collection = next
    }

    /// Schedule only the next change. No polling, no missed alarms replayed after wake.
    func restoreSelections() {
        plannerTimer?.invalidate()
        plannerTimer = nil
        let now = Date()
        var next: Date?
        var missing = Set<String>()
        let files = library.items.filter { $0.kind == .playable }.map(\.name)
        for s in screens {
            guard let p = players[s.id] else { continue }
            let plan = collection.plans[s.id] ?? PlaybackPlan()
            let selection = plan.select(at: now) { collection.videos($0, playable: files) }
            let automatic = plan.mode != .manual
            if let date = selection.next { next = min(next ?? date, date) }
            if automatic && selection.file == nil { missing.insert(s.id) }
            let name = automatic ? (selection.file ?? p.file ?? Prefs.wallpaper(for: s.id)) : Prefs.wallpaper(for: s.id)
            if let name, let it = library.item(named: name), it.kind == .playable {
                let frame = collection.frames[s.id]?[name] ?? Framing()
                p.load(it.url, name: name, key: it.key, aspect: it.aspect, framing: frame)
            } else if p.file != nil {
                p.unload()
            }
        }
        if unavailable != missing { unavailable = missing }
        if let next, !userPaused, !batteryPaused, !screensAsleep, !systemAsleep, !locked, !sessionInactive {
            let timer = Timer(fire: max(next, Date().addingTimeInterval(0.05)), interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.restoreSelections() }
            }
            plannerTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
        reevaluate()
    }

    func targetIDs(_ target: String) -> [String] {
        target == "all" ? screens.map(\.id) : screens.map(\.id).filter { $0 == target }
    }

    func apply(_ name: String?, to target: String) {
        if let name, library.item(named: name)?.kind != .playable { return }
        let ids = targetIDs(target)
        guard !ids.isEmpty else { return }
        var next = collection
        for id in ids {
            Prefs.setWallpaper(name, for: id)
            next.plans[id]?.mode = .manual
        }
        collection = next
        log.notice("apply \(name ?? "none", privacy: .private) to \(target, privacy: .private)")
    }

    private func pauseReason(for p: ScreenPlayer) -> String? {
        if userPaused { return "paused" }
        if locked { return "locked" }
        if systemAsleep || screensAsleep { return "display asleep" }
        if sessionInactive { return "session inactive" }
        if batteryPaused { return "on battery" }
        if p.occluded { return "covered" }
        return nil
    }

    func reevaluate() {
        var next: [String: ScreenState] = [:]
        for s in screens {
            guard let p = players[s.id] else { continue }
            guard p.file != nil else { next[s.id] = ScreenState(file: nil, playing: false, reason: nil); continue }
            let reason = pauseReason(for: p)
            p.setPlaying(reason == nil)
            next[s.id] = ScreenState(file: p.file, playing: reason == nil, reason: reason)
        }
        if next != states {
            states = next
            for s in screens { if let st = next[s.id] { log.notice("state \(s.name, privacy: .private): \(st.file ?? "off", privacy: .private) \(st.playing ? "playing" : "paused", privacy: .private) \(st.reason ?? "", privacy: .private)") } }
        }
        let any = next.values.contains { $0.playing }
        if any != lastAny { lastAny = any; onAnyPlayingChanged?(any) }
    }

    func dump() {
        for s in screens {
            guard let p = players[s.id] else { continue }
            log.notice("dump \(s.name, privacy: .private): win=\(p.window.windowNumber) file=\(p.file ?? "-", privacy: .private) occlusionRaw=\(p.window.occlusionState.rawValue) visible=\(p.window.isVisible) onActiveSpace=\(p.window.isOnActiveSpace) playing=\(p.playing) rate=\(p.rate) battery=\(self.onBattery) decoders=\(self.pool.count)")
        }
    }

    var hasAnyWallpaper: Bool { states.values.contains { $0.file != nil } }
}
