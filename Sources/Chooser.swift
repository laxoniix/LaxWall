import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine
import SwiftUI

// A full-screen video chooser with one live preview.
// Cost rules: the display link runs only while cards move; only the center card plays video; everything is freed on close.

// MARK: - global hotkey (Carbon, needs no Accessibility permission)

@MainActor
final class HotKey {
    private var ref: EventHotKeyRef?
    private var installed: EventHandlerRef?
    private let action: () -> Void
    private let id: UInt32

    init?(keyCode: UInt32, modifiers: UInt32, id: UInt32, handler: @escaping () -> Void) {
        action = handler
        self.id = id
        let hid = EventHotKeyID(signature: 0x6C78776C, id: id)
        let target = GetApplicationEventTarget()
        guard RegisterEventHotKey(keyCode, modifiers, hid, target, 0, &ref) == noErr else { return nil }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, ptr in
            guard let ptr else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<HotKey>.fromOpaque(ptr).takeUnretainedValue()
            var hk = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard result == noErr, hk.signature == 0x6C78776C, hk.id == owner.id else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { [weak owner] in owner?.action() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &installed)
        guard status == noErr else { return nil }
    }

    deinit {
        if let installed { RemoveEventHandler(installed) }
        if let ref { UnregisterEventHotKey(ref) }
    }
}

// MARK: - model shared by the SwiftUI chrome and the card view

@MainActor
final class ChooserModel: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { refilter() } } }
    @Published var target = Prefs.target
    @Published var index = 0
    var all: [Item] = [] { didSet { searchTerms = []; refilter() } }
    private var searchTerms: [(label: String, file: String)] = []
    private(set) var filtered: [Item] = []

    // Moving through the carousel only changes the index. Keep the current
    // matches until the library or query changes, including metadata updates.
    private func refilter() {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { filtered = all; return }
        if searchTerms.isEmpty {
            searchTerms = all.map { ($0.displayName.lowercased(), $0.name.lowercased()) }
        }
        filtered = all.indices.compactMap { index in
            let terms = searchTerms[index]
            return terms.label.contains(q) || terms.file.contains(q) ? all[index] : nil
        }
    }

    var current: Item? { filtered.indices.contains(index) ? filtered[index] : nil }
}

// MARK: - window

final class ChooserWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class ChooserController: NSObject, NSWindowDelegate {
    private let library: Library
    private let wall: WallpaperController
    private var window: ChooserWindow?
    private var model: ChooserModel?
    private var cards: CardsView?
    private var keyMonitor: Any?
    private var closing = false
    private var pendingClose: DispatchWorkItem?
    private var subscriptions = Set<AnyCancellable>()

    init(library: Library, wall: WallpaperController) {
        self.library = library; self.wall = wall
    }

    var isOpen: Bool { window != nil }

    func toggle() { isOpen ? close() : open() }

    func open() {
        guard !closing else { return }
        guard window == nil else { window?.makeKeyAndOrderFront(nil); return }
        library.refreshForPresentation()
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main else { return }
        let m = ChooserModel()
        m.all = library.items.filter { $0.kind != .checking && !library.unreadable.contains($0.key) }
        guard !m.all.isEmpty else { return }
        m.target = Screens.normalizedTarget(m.target, screens: wall.screens)
        m.index = startIndex(m)
        model = m

        let w = ChooserWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.level = .popUpMenu
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.appearance = NSAppearance(named: .darkAqua)
        w.setFrame(screen.frame, display: false)

        let root = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        root.autoresizingMask = [.width, .height]
        let cv = CardsView(frame: root.bounds, model: m, wall: wall)
        cv.autoresizingMask = [.width, .height]
        cv.onApply = { [weak self] in self?.applyCurrent() }
        root.addSubview(cv)
        cards = cv
        // Refresh imported and replaced clips without losing the current selection.
        library.$items.combineLatest(library.$unreadable)
            .debounce(for: .milliseconds(125), scheduler: RunLoop.main)
            .sink { [weak self] items, unreadable in
                guard let self, let model = self.model else { return }
                let updated = items.filter { $0.kind != .checking && !unreadable.contains($0.key) }
                guard updated != model.all else { return }
                let name = model.current?.name
                model.all = updated
                guard !updated.isEmpty else { self.close(); return }
                model.index = model.filtered.firstIndex { $0.name == name } ?? min(model.index, max(0, model.filtered.count - 1))
                self.cards?.rebuild()
            }.store(in: &subscriptions)
        wall.$states.receive(on: RunLoop.main).sink { [weak self] _ in self?.cards?.refreshBadges() }.store(in: &subscriptions)
        for event in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for: event).receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.close() }.store(in: &subscriptions)
        }
        DistributedNotificationCenter.default().publisher(for: Notification.Name("com.apple.screenIsLocked")).receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.close() }.store(in: &subscriptions)


        let bottom = NSHostingView(rootView: ChooserBottom(model: m, wall: wall, setTarget: { [weak self] t in self?.setTarget(t) }))
        bottom.frame = NSRect(x: 0, y: 0, width: root.bounds.width, height: min(210, root.bounds.height * 0.24))
        bottom.autoresizingMask = [.width, .maxYMargin]
        root.addSubview(bottom)

        w.contentView = root
        window = w

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.window?.isKeyWindow == true else { return e }
            return self.handleKey(e) ? nil : e
        }

        w.alphaValue = 0
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        cv.start()
        NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.18; w.animator().alphaValue = 1 }
        log.notice("chooser opened, \(m.all.count) items")
    }

    func close() {
        guard let w = window, !closing else { return }
        closing = true
        pendingClose?.cancel()
        pendingClose = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        subscriptions.removeAll()
        cards?.stop()
        NSAnimationContext.runAnimationGroup({ ctx in ctx.duration = 0.14; w.animator().alphaValue = 0 }, completionHandler: {
            MainActor.assumeIsolated {
                w.orderOut(nil)
                w.contentView = nil
                self.window = nil; self.cards = nil; self.model = nil; self.closing = false
            }
        })
    }

    /// test/automation: next, prev, apply, close, up, down, shuffle, query:<text>, dump
    func command(_ c: String) {
        guard !closing else { return }
        if !isOpen && c != "close" { open() }
        guard let m = model else { return }
        switch c {
        case "next": go(to: m.index + 1)
        case "prev": go(to: m.index - 1)
        case "dump": break
        case "favorite": if let it = m.current, it.kind == .playable { wall.toggleFavorite(it.name) }
        case "apply": applyCurrent()
        case "close": close()
        case "up": cycleTarget(-1)
        case "down": cycleTarget(1)
        case "shuffle": shuffle()
        case _ where c.hasPrefix("query:"): m.query = String(c.dropFirst(6)); queryChanged()
        default: break
        }
        log.notice("chooser \(c, privacy: .private): index \(m.index) of \(m.filtered.count), current \(m.current?.name ?? "-", privacy: .private), target \(m.target, privacy: .private)")
    }

    func windowDidResignKey(_ n: Notification) { close() }

    // MARK: actions

    private func startIndex(_ m: ChooserModel) -> Int {
        let ids = wall.targetIDs(m.target)
        let files = ids.compactMap { wall.states[$0]?.file }
        if let f = files.first, let i = m.filtered.firstIndex(where: { $0.name == f }) { return i }
        return 0
    }

    private func handleKey(_ e: NSEvent) -> Bool {
        guard let m = model else { return false }
        let cmd = e.modifierFlags.contains(.command)
        switch Int(e.keyCode) {
        case kVK_LeftArrow: go(to: m.index - 1); return true
        case kVK_RightArrow: go(to: m.index + 1); return true
        case kVK_UpArrow: cycleTarget(-1); return true
        case kVK_DownArrow: cycleTarget(1); return true
        case kVK_Return, kVK_ANSI_KeypadEnter: applyCurrent(); return true
        case kVK_Escape:
            if !m.query.isEmpty { m.query = ""; queryChanged() } else { close() }
            return true
        case kVK_ANSI_F where !cmd:
            if !e.isARepeat, let item = m.current, item.kind == .playable { wall.toggleFavorite(item.name) }
            return true
        case kVK_ANSI_R where cmd: shuffle(); return true
        case kVK_ANSI_W where cmd: close(); return true
        default: return false
        }
    }

    func go(to i: Int) {
        guard let m = model else { return }
        let n = m.filtered.count
        guard n > 0 else { return }
        m.index = min(max(0, i), n - 1)
        cards?.retarget()
    }

    private func shuffle() {
        guard let m = model, m.filtered.count > 1 else { return }
        var r = m.index
        while r == m.index { r = Int.random(in: 0..<m.filtered.count) }
        go(to: r)
    }

    private func queryChanged() {
        guard let m = model else { return }
        m.index = 0
        cards?.rebuild()
    }

    private var targets: [String] { wall.screens.map(\.id) + (wall.screens.count > 1 ? ["all"] : []) }

    private func cycleTarget(_ d: Int) {
        guard let m = model, !targets.isEmpty else { return }
        let i = targets.firstIndex(of: m.target) ?? 0
        setTarget(targets[(i + d + targets.count) % targets.count])
    }

    private func setTarget(_ t: String) {
        guard let m = model else { return }
        m.target = t
        Prefs.target = t
        cards?.refreshBadges()
    }

    private func applyCurrent() {
        guard !closing, pendingClose == nil, let m = model, let it = m.current else { return }
        if it.kind == .needsConvert { library.convert(it.name); close(); return }
        guard library.item(named: it.name)?.kind == .playable else { close(); return }
        wall.apply(it.name, to: m.target)
        cards?.refreshBadges()
        cards?.pulseCenter()
        let action = DispatchWorkItem { [weak self, weak m] in
            guard let self, let m, self.model === m else { return }
            self.close()
        }
        pendingClose = action
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: action)
    }
}

// MARK: - the coverflow (Core Animation, laid out by a critically damped spring)

@MainActor
final class CardsView: NSView {
    private let model: ChooserModel
    private let wall: WallpaperController
    var onApply: (() -> Void)?

    private let sheen = CAGradientLayer()  // faint glass sheen behind the cards
    private let stage = CALayer()       // perspective container
    private var cardLayers: [String: CardLayer] = [:]
    private var order: [Item] = []

    private var pos: CGFloat = 0, vel: CGFloat = 0
    private var link: CADisplayLink?
    private var lastT: CFTimeInterval = 0
    private var scrollAcc: CGFloat = 0
    private let images = NSCache<NSURL, CGImage>()
    private var visible = 0..<0
    private let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private let videoLayer = AVPlayerLayer()
    private var videoFor: String?

    init(frame: NSRect, model: ChooserModel, wall: WallpaperController) {
        self.model = model; self.wall = wall
        super.init(frame: frame)
        images.countLimit = 32
        wantsLayer = true
        layer = CALayer()
        layer!.backgroundColor = NSColor.clear.cgColor
        sheen.colors = [NSColor(white: 1, alpha: 0.10).cgColor, NSColor(white: 1, alpha: 0.03).cgColor, NSColor(white: 1, alpha: 0.06).cgColor]
        sheen.locations = [0, 0.55, 1]
        sheen.startPoint = CGPoint(x: 0, y: 1); sheen.endPoint = CGPoint(x: 1, y: 0)
        layer!.addSublayer(sheen)
        var p = CATransform3DIdentity
        p.m34 = -1 / 1400
        stage.sublayerTransform = p
        layer!.addSublayer(stage)
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        videoLayer.player = player
        videoLayer.videoGravity = .resizeAspectFill
        videoLayer.opacity = 0
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func start() {
        pos = CGFloat(model.index); vel = 0
        rebuild()
    }

    func stop() {
        link?.invalidate(); link = nil
        player.pause(); looper?.disableLooping(); looper = nil; player.removeAllItems()
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        stage.frame = bounds
        sheen.frame = bounds
        CATransaction.commit()
        place()
    }

    // MARK: geometry

    private var cardSize: CGSize {
        let w = min(bounds.width * 0.42, bounds.height * 0.46 * 16 / 9)
        return CGSize(width: w, height: w * 9 / 16)
    }
    private var centerY: CGFloat { bounds.height * 0.53 }

    func rebuild() {
        let items = model.filtered
        for card in cardLayers.values { card.removeFromSuperlayer() }
        cardLayers.removeAll()
        visible = 0..<0
        order = items
        pos = min(pos, CGFloat(max(0, items.count - 1)))
        refreshBadges()
        retarget()
        place()
    }

    // Keep only nearby thumbnails and layers alive even for very large collections.
    private func updateVisibleRange() {
        let center = min(max(Int(pos.rounded()), 0), max(0, order.count - 1))
        let range = max(0, center - 8)..<min(order.count, center + 9)
        guard visible != range else { return }
        visible = range
        let keep = Set(order[range].map(\.name))
        for (key, card) in cardLayers where !keep.contains(key) {
            card.removeFromSuperlayer()
            cardLayers[key] = nil
        }
        for item in order[range] where cardLayers[item.name] == nil {
            let card = CardLayer()
            card.setBackingScale(window?.backingScaleFactor ?? 2)
            card.setImage(image(item.thumb))
            card.setNeedsConvert(item.kind == .needsConvert)
            stage.addSublayer(card)
            cardLayers[item.name] = card
        }
        refreshBadges()
    }

    #if LAXWALL_TEST
    var visibleCount: Int { cardLayers.count }
    #endif

    func refreshBadges() {
        let files = Set(wall.targetIDs(model.target).compactMap { wall.states[$0]?.file })
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (k, l) in cardLayers { l.setCurrent(files.contains(k)) }
        CATransaction.commit()
    }

    func retarget() {
        hideVideo()
        if reduceMotion || abs(pos - CGFloat(model.index)) > 18 {
            link?.invalidate()
            link = nil
            pos = CGFloat(model.index)
            vel = 0
            place()
            settle()
            return
        }
        if link == nil {
            link = displayLink(target: self, selector: #selector(tick(_:)))
            lastT = 0
            link?.add(to: .main, forMode: .common)
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        var dt = lastT == 0 ? 1.0 / 120 : now - lastT
        lastT = now
        dt = min(dt, 1.0 / 30)
        // critically damped spring, response 0.36 s
        let target = CGFloat(model.index)
        let omega: CGFloat = 2 * CGFloat.pi / 0.36
        let k: CGFloat = omega * omega, c: CGFloat = 2 * omega
        let steps = 4
        let h = CGFloat(dt) / CGFloat(steps)
        for _ in 0..<steps {
            let spring: CGFloat = -k * (pos - target)
            let a: CGFloat = spring - c * vel
            vel += a * h
            pos += vel * h
        }
        if abs(pos - target) < 0.0015 && abs(vel) < 0.01 {
            pos = target; vel = 0
            link?.invalidate(); link = nil
            place(); settle()
            return
        }
        place()
    }

    private func place() {
        guard !order.isEmpty else { return }
        let cs = cardSize
        let first = cs.width * 0.6, step = cs.width * 0.2
        CATransaction.begin(); CATransaction.setDisableActions(true)
        updateVisibleRange()
        for i in visible {
            let it = order[i]
            guard let c = cardLayers[it.name] else { continue }
            let p = CGFloat(i) - pos
            let a = abs(p), s: CGFloat = p < 0 ? -1 : 1
            if a > 7.5 { c.isHidden = true; continue }
            c.isHidden = false
            let near = min(a, 1)
            let x = s * (a < 1 ? a * first : first + (a - 1) * step)
            c.bounds = CGRect(origin: .zero, size: cs)
            c.position = CGPoint(x: bounds.midX + x, y: centerY)
            c.zPosition = -a * 120 - near * 140
            var t = CATransform3DIdentity
            t = CATransform3DRotate(t, -s * near * 0.98, 0, 1, 0)   // about 56°
            let sc = 1 - near * 0.24 - max(0, min(a - 1, 4)) * 0.03
            t = CATransform3DScale(t, sc, sc, 1)
            c.transform = t
            c.opacity = Float(a <= 6 ? 1 : max(0, 1 - (a - 6) / 1.5))   // solid; only the outermost cards fade away
            c.setFocus(1 - near)
        }
        CATransaction.commit()
    }

    /// Cards stopped: start the center video.
    private func settle() {
        guard let it = model.current else { return }
        guard it.kind == .playable, let c = cardLayers[it.name] else { return }
        if videoFor != it.key {
            player.pause(); looper?.disableLooping(); player.removeAllItems()
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: LocalMedia.asset(it.url)))
            videoFor = it.key
        }
        c.attachVideo(videoLayer)
        player.play()
        if reduceMotion { videoLayer.opacity = 1; return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = videoLayer.presentation()?.opacity ?? 0
        fade.toValue = 1; fade.duration = 0.3
        videoLayer.opacity = 1
        videoLayer.add(fade, forKey: "fade")
    }

    private func hideVideo() {
        guard videoLayer.superlayer != nil else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        videoLayer.opacity = 0
        videoLayer.removeFromSuperlayer()
        CATransaction.commit()
        player.pause()
    }

    func pulseCenter() {
        guard !reduceMotion, let it = model.current, let c = cardLayers[it.name] else { return }
        let a = CAKeyframeAnimation(keyPath: "transform.scale")
        a.values = [1, 0.96, 1.015, 1]; a.keyTimes = [0, 0.3, 0.7, 1]; a.duration = 0.22
        c.add(a, forKey: "pulse")
    }

    private func image(_ url: URL?) -> CGImage? {
        guard let url else { return nil }
        if let i = images.object(forKey: url as NSURL) { return i }
        guard let ns = NSImage(contentsOf: url), let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        images.setObject(cg, forKey: url as NSURL)
        return cg
    }

    // MARK: input

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        // front-most card under the pointer
        let hits = visible.compactMap { i -> (Int, CGFloat)? in
            let it = order[i]
            guard let c = cardLayers[it.name], !c.isHidden, c.opacity > 0.05 else { return nil }
            let lp = c.convert(p, from: layer)
            return c.contains(lp) ? (i, abs(CGFloat(i) - pos)) : nil
        }
        guard let (i, _) = hits.min(by: { $0.1 < $1.1 }) else { return }
        if i == model.index { onApply?() }
        else { model.index = i; retarget() }
    }

    override func scrollWheel(with e: NSEvent) {
        let d = abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) ? -e.scrollingDeltaX : -e.scrollingDeltaY
        let unit: CGFloat = e.hasPreciseScrollingDeltas ? 46 : 1
        if e.phase == .began { scrollAcc = 0 }
        scrollAcc += d
        while abs(scrollAcc) >= unit {
            let s = scrollAcc > 0 ? 1 : -1
            scrollAcc -= CGFloat(s) * unit
            let n = order.count
            let next = min(max(0, model.index + s), max(0, n - 1))
            if next != model.index { model.index = next; retarget() }
        }
    }
}

// MARK: - one card

final class CardLayer: CALayer {
    private let img = CALayer()
    private let glow = CALayer()
    private let badge = CATextLayer()
    private let convertNote = CATextLayer()
    private let edge = CALayer()

    override init() {
        super.init()
        anchorPoint = CGPoint(x: 0.5, y: 0.5)
        shadowColor = NSColor.black.cgColor
        shadowOpacity = 0.6
        shadowRadius = 28
        shadowOffset = CGSize(width: 0, height: -14)
        glow.backgroundColor = NSColor(red: 0x8A / 255, green: 0x6C / 255, blue: 0xEF / 255, alpha: 1).cgColor
        glow.cornerRadius = 12
        glow.opacity = 0
        addSublayer(glow)
        img.contentsGravity = .resizeAspectFill
        img.masksToBounds = true
        img.cornerRadius = 9
        img.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        addSublayer(img)
        edge.borderWidth = 1
        edge.cornerRadius = 9
        edge.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
        addSublayer(edge)
        badge.string = "current"
        badge.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)
        badge.fontSize = 11
        badge.alignmentMode = .center
        badge.foregroundColor = NSColor.white.cgColor
        badge.backgroundColor = NSColor(red: 0x8A / 255, green: 0x6C / 255, blue: 0xEF / 255, alpha: 0.92).cgColor
        badge.cornerRadius = 5
        badge.isHidden = true
        addSublayer(badge)
        convertNote.string = "needs converting"
        convertNote.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        convertNote.fontSize = 12
        convertNote.alignmentMode = .center
        convertNote.foregroundColor = NSColor(white: 1, alpha: 0.85).cgColor
        convertNote.backgroundColor = NSColor(white: 0, alpha: 0.6).cgColor
        convertNote.cornerRadius = 6
        convertNote.isHidden = true
        addSublayer(convertNote)
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSublayers() {
        super.layoutSublayers()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        img.frame = bounds
        edge.frame = bounds
        glow.frame = bounds.insetBy(dx: -4, dy: -4)
        shadowPath = CGPath(roundedRect: bounds, cornerWidth: 9, cornerHeight: 9, transform: nil)
        badge.frame = CGRect(x: bounds.width - 74, y: bounds.height - 30, width: 62, height: 19)
        convertNote.frame = CGRect(x: bounds.midX - 130, y: bounds.midY - 14, width: 260, height: 26)
        for s in img.sublayers ?? [] { s.frame = img.bounds }
        CATransaction.commit()
    }

    func setBackingScale(_ scale: CGFloat) {
        badge.contentsScale = scale
        convertNote.contentsScale = scale
    }
    func setImage(_ cg: CGImage?) { img.contents = cg }
    func setCurrent(_ on: Bool) { badge.isHidden = !on }
    func setNeedsConvert(_ on: Bool) { convertNote.isHidden = !on }
    /// 1 = center card, 0 = side card
    func setFocus(_ f: CGFloat) {
        glow.opacity = Float(f * 0.85)
        edge.borderColor = NSColor(white: 1, alpha: 0.12 + 0.2 * f).cgColor
        badge.opacity = Float(0.4 + 0.6 * f)
    }
    func attachVideo(_ v: AVPlayerLayer) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        v.removeFromSuperlayer()
        v.frame = img.bounds
        img.addSublayer(v)
        CATransaction.commit()
    }
}

// MARK: - SwiftUI chrome

struct ChooserBottom: View {
    @ObservedObject var model: ChooserModel
    @ObservedObject var wall: WallpaperController
    var setTarget: (String) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(wall.screens) { s in pill(s.name, id: s.id) }
            if wall.screens.count > 1 { pill(wall.screens.count == 2 ? "Both" : "All displays", id: "all") }
            if let item = model.current, item.kind == .playable {
                let favorite = wall.collection.favorites.contains(item.name)
                Button { wall.toggleFavorite(item.name) } label: {
                    Image(systemName: favorite ? "heart.fill" : "heart")
                        .foregroundStyle(favorite ? Color.pink : .white)
                        .frame(width: 28, height: 24)
                        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).help("Toggle favorite (F)")
            }
        }
        .onChange(of: wall.screens) { _, screens in setTarget(Screens.normalizedTarget(model.target, screens: screens)) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 8)
        .foregroundStyle(.white)
    }

    private func pill(_ name: String, id: String) -> some View {
        let on = model.target == id
        return Button { setTarget(id) } label: {
            Text(name).lineLimit(1).truncationMode(.tail).font(.system(size: 11, weight: on ? .semibold : .regular))
                .padding(.horizontal, 10).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.lxPurple.opacity(0.9) : Color.black.opacity(0.6)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? Color.clear : Color.lxHair, lineWidth: 1))
                .foregroundStyle(on ? Color.white : Color.white.opacity(0.8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
