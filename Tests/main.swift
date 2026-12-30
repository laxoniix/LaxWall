#if LAXWALL_TEST
import SwiftUI
import AVFoundation

let base = URL(fileURLWithPath: CommandLine.arguments[1])
var count = 0
func check(_ ok: Bool, _ message: String) {
    if !ok { print("FAIL", message); exit(1) }
    count += 1
    print("✓", message)
}

@MainActor
func wait(_ seconds: Double, for condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.04)) }
    return condition()
}

func checkTiming() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    func date(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))!
    }
    var plan = PlaybackPlan(mode: .daily)
    plan.slots = [TimeSlot(minute: 420, source: .video("morning")), TimeSlot(minute: 1020, source: .video("evening")),
                  TimeSlot(minute: 1320, source: .video("night"))]
    func select(_ now: Date) -> PlaybackPlan.Selection {
        plan.select(at: now, calendar: calendar) { if case let .video(name) = $0 { return [name] }; return ["a", "b", "c"] }
    }
    check(select(date(1, 1, 0)).file == "night", "Night carries over between years")
    check(select(date(7, 1, 6, 59)).next == date(7, 1, 7), "Wake just before a boundary")
    check(select(date(7, 1, 7)).file == "morning", "Morning inclusive")
    check(select(date(7, 1, 17)).file == "evening", "Evening inclusive")
    check(select(date(7, 1, 22)).file == "night", "Night inclusive")
    check(select(date(3, 8, 1)).next == date(3, 8, 7), "Spring clock jump")
    check(select(date(11, 1, 0)).next == date(11, 1, 7), "Fall clock change")
    plan.slots[0].source = .favorites
    check(select(date(1, 2, 7, 35)).file == "b", "Daily slots rotate from start time")
    check(select(date(1, 2, 16, 52)).next == date(1, 2, 17), "Next slot wins over interval")
    plan.mode = .rotation
    plan.start = date(2, 3, 0)
    check(select(date(2, 3, 2)).file == "b", "Rotation catches up after sleep")
    let earlier = date(2, 1, 3, 20)
    check(select(earlier).next == date(2, 1, 3, 30), "Setting the clock back keeps rotation ticking")
    check(plan.select(at: Date()) { _ in [] }.next == nil, "No polling for empty rotation")
}

func checkFraming() {
    let size = CGSize(width: 900, height: 1600)
    let a: CGFloat = 16 / 9
    var f = Framing()
    let centered = f.rect(in: size, aspect: a)
    check(centered.height == 1600 && abs(centered.midX - 450) < 0.001, "Center crop")
    f = f.moved(by: CGSize(width: 3000, height: 0), in: size, aspect: a)
    check(f.x == 0 && f.rect(in: size, aspect: a).minX == 0, "Drag clamps to the edge")
    f.fit = true
    let fit = f.rect(in: size, aspect: a)
    check(fit.width == 900 && fit.minY > 0, "Fit preserves full image")
    f = Framing(zoom: 1.5, x: 0.7, y: 0.3)
    let m = f.mapping(in: size, aspect: a)
    let rect = f.rect(in: size, aspect: a)
    check(abs(CGFloat(m.x * 0.5 + m.z) - (450 - rect.minX) / rect.width) < 0.00001 &&
          abs(CGFloat(m.y * 0.5 + m.w) - (800 - rect.minY) / rect.height) < 0.00001, "Glass and preview UV coordinates agree")
}

@MainActor
func render(_ lib: Library, _ wall: WallpaperController, _ name: String, page: PopoverView.Page = .library,
            dark: Bool = false, frame: Item? = nil, limit: CGFloat = 650) {
    guard CommandLine.arguments.count > 2 else { return }
    let out = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name + ".png")
    let view = PopoverView(library: lib, wall: wall, openFolder: {}, openChooser: {}, quit: {},
                           page: page, frameItem: frame, heightLimit: limit)
        .background(Color(white: dark ? 0.13 : 0.97)).environment(\.colorScheme, dark ? .dark : .light)
    let host = NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let win = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false
    win.contentView = host
    for _ in 0..<3 {
        win.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: out)
    check(host.bounds.width == 572 && host.bounds.height <= limit, "\(name) fits \(Int(host.bounds.height)) pt")
    win.close()
}

@MainActor
func integration() {
    let screen = NSScreen.main!
    let folder = base.appendingPathComponent("library")
    let cache = base.appendingPathComponent("cache")
    let library = Library(directory: folder, cacheDirectory: cache, watching: false)
    let wall = WallpaperController(previewWith: library)
    let primary = ScreenInfo(id: "testWide", displayID: 1, name: "Studio Display", frame: NSRect(x: 0, y: 0, width: 2560, height: 1080), pixelSize: .zero, builtIn: false)
    let secondary = ScreenInfo(id: "testTall", displayID: 2, name: "Studio Display", frame: NSRect(x: 0, y: 0, width: 1080, height: 1920), pixelSize: .zero, builtIn: false)
    let screens = Screens.numbered([primary, secondary])
    check(screens[0].name != screens[1].name, "Identical monitors numbered")
    wall.reconcile([primary]) { _ in screen }
    check(Screens.normalizedTarget("missing", screens: wall.screens) == primary.id, "Single screen selection")
    render(library, wall, "Welcome")
    let good = base.appendingPathComponent("in/Glacier.mp4")
    let files = ["in/Glacier.mp4", "in/Glacier.mp4", "collision/Glacier.mp4", "in/Glacier.mkv", "in/Bad.mov", "in/Zero.mp4", "example.txt"]
    library.add(files.map { base.appendingPathComponent($0) })
    check(wait(10) { !library.importing && library.items.count == 4 }, "Background import skips empty, duplicate and unsupported files")
    check(wait(12) { !library.items.contains { $0.kind == .checking } && !library.unreadable.isEmpty }, "Metadata finishes, corrupt MOV has an error state")
    check(library.items.filter { $0.kind == .playable }.count == 2, "Two playable clips")
    check(library.item(named: "Glacier (2).mp4")?.aspect ?? 1 < 1, "Collision renamed and portrait aspect retained")
    check(FileManager.default.contentsEqual(atPath: good.path, andPath: folder.appendingPathComponent("Glacier.mp4").path), "Original and first destination unchanged")
    check(library.item(named: "Glacier.mkv") != nil, "Same-stem MKV remains visible")
    check(library.items.contains { $0.thumb != nil }, "Thumbnail generated")
    library.importMessage = nil
    wall.reconcile(screens) { _ in screen }
    let file = "Glacier.mp4", other = "Glacier (2).mp4"
    wall.apply(file, to: "all")
    check(wall.decoderCount == 1 && wall.states.values.allSatisfy(\.playing), "Two logical displays share one decoder")
    check(wait(3) { wall.allReady }, "AVFoundation delivers frames to both player layers")
    wall.setBattery(true)
    check(wall.states.values.allSatisfy { $0.reason == "on battery" }, "Battery pause")
    wall.togglePlayback()
    check(wall.batteryOverride && wall.states.values.allSatisfy(\.playing), "Temporary battery override")
    wall.setBattery(false)
    check(!wall.batteryOverride, "Plug-in clears override")
    wall.simulateSleep(true)
    check(wall.states.values.allSatisfy { $0.reason == "display asleep" }, "Sleep pause")
    wall.simulateSleep(false, locked: true)
    check(wall.states.values.allSatisfy { $0.reason == "locked" }, "Wake while locked")
    wall.simulateSleep(false)
    check(wall.states.values.allSatisfy(\.playing), "Unlock resumes")
    wall.apply("Bad.mov", to: "all")
    check(wall.states.values.allSatisfy { $0.file == file }, "Unreadable files cannot replace a wallpaper")
    wall.saveFrame(Framing(zoom: 1.4, x: 0.3), name: file, id: primary.id)
    check(wall.decoderCount == 1 && wall.collection.frames[secondary.id] == nil, "Independent crops preserve sharing")
    wall.toggleFavorite(file)
    wall.collection.lists.append(Playlist(id: "road", title: "Road trip", videos: [other, "missing", file]))
    wall.setPlan(PlaybackPlan(mode: .rotation, source: .list("road")), target: primary.id)
    check(wall.timerActive && wall.states[primary.id]?.file == other && wall.states[secondary.id]?.file == file, "Per-display rotation and order")
    check(wall.collection.videos(.list("road"), playable: [file, other]) == [other, file], "Skip missing playlist members")
    check(CollectionSettings.read() == wall.collection, "Favorites, plans, playlists and framing round-trip")
    wall.simulateSleep(true)
    check(!wall.timerActive, "Scheduled timer suspended during sleep")
    wall.simulateSleep(false)
    check(wall.timerActive, "Wake re-arms timer")
    wall.reconcile([secondary]) { _ in screen }
    check(wall.decoderCount == 1 && !wall.timerActive, "Disconnect releases unused player and timer")
    wall.reconcile(screens) { _ in screen }
    check(wall.decoderCount == 2 && wall.timerActive, "Reconnect restores schedule by ID")
    var interval = PlaybackPlan(mode: .rotation, source: .list("road"), minutes: 1)
    interval.start = Date().addingTimeInterval(-59.2)
    wall.setPlan(interval, target: primary.id)
    check(wait(2.5) { wall.states[primary.id]?.file == file }, "Real timer advances to second playable item")
    wall.userPaused = true
    check(!wall.timerActive, "Pause suspends rotation wakeups")
    wall.userPaused = false
    wall.setBattery(true)
    check(!wall.timerActive, "Battery pause suspends rotation wakeups")
    wall.setBattery(false)
    check(wall.timerActive, "AC power resumes rotation")
    wall.setPlan(PlaybackPlan(mode: .rotation, source: .list("road")), target: primary.id)
    render(library, wall, "Library", dark: true)
    render(library, wall, "LibraryLight", limit: 548)
    render(library, wall, "Frame", dark: true, frame: library.item(named: other))
    render(library, wall, "Settings", page: .settings)
    render(library, wall, "Playlists", page: .playlists, dark: true)
    var daily = PlaybackPlan(mode: .daily)
    daily.slots[0].source = .list("road")
    daily.slots[1].source = .video(file)
    daily.slots[2].source = .favorites
    wall.setPlan(daily, target: "all")
    render(library, wall, "Schedule", page: .schedule, dark: true)
    wall.apply(nil, to: "all")
    check(wall.decoderCount == 0 && !wall.timerActive, "None stops schedules and frees all players")
    let pool = PlayerPool()
    let player = ScreenPlayer(screenID: "repro", screen: screen, pool: pool)
    for i in 1...6 {
        player.load(good, name: String(i), key: String(i))
        player.setPlaying(true)
    }
    player.unload()
    player.close()
    check(pool.count == 0, "Six rapid changes leave zero players")
    check(TransitionGPU.shared != nil, "Metal glass shader compiles")
    let model = ChooserModel()
    model.all = (0..<500).map { n in Item(name: "clip-\(n)", url: good, kind: .playable, key: String(n), thumb: library.item(named: file)?.thumb) }
    model.index = 250
    let cards = CardsView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), model: model, wall: wall)
    cards.start()
    check(cards.visibleCount == 17, "Cover Flow bounds its layer count on a 500-video library")
    model.index = 499
    cards.retarget()
    check(cards.visibleCount == 9, "A long jump discards the old card range")
    cards.stop()
    let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option, .shift, .command],
                                 timestamp: 0, windowNumber: 0, context: nil, characters: "9",
                                 charactersIgnoringModifiers: "9", isARepeat: false, keyCode: 25)!
    let shortcut = ChooserShortcut.from(event)!
    check(shortcut.modifiers == ChooserShortcut.standard.modifiers && shortcut.code == 25, "Key recorder maps macOS modifiers")
    let reserved = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command],
                                  timestamp: 0, windowNumber: 0, context: nil, characters: "q",
                                  charactersIgnoringModifiers: "q", isARepeat: false, keyCode: 12)!
    check(ChooserShortcut.from(reserved) == nil, "Standard Command shortcuts are left alone")
    let store = ShortcutStore.shared
    store.set(shortcut)
    check(store.current == shortcut, "Register a custom global shortcut")
    store.set(.off)
    check(store.current == .off, "Disable shortcut")
    store.set(shortcut)
    check(store.current == shortcut, "Release and re-register the shortcut")
    store.set(.off)
    let commands = LocalCommands.shared
    check(!commands.enabled && !LocalCommands.send("status"), "Automation is disabled by default")
    var received = ""
    commands.handler = { received = $0 }
    commands.setEnabled(true)
    check(LocalCommands.send("status") && wait(2) { received == "status" }, "Explicit opt-in enables direct delivery")
    check(!LocalCommands.send(String(repeating: "a", count: 3000)), "Bound command size")
    commands.setEnabled(false)
    check(!LocalCommands.send("status"), "Opting out removes the command port")
    let expectedNames = library.items.filter { $0.name == other || $0.name == file }.map(\.name)
    check(library.favoritesOnly([file, other, other, "gone.mp4"]).map(\.name) == expectedNames,
          "Favorite membership preserves library order and drops missing and duplicate names")
    let search = ChooserModel()
    search.all = library.items
    for query in ["glacier", "  GLACIER  ", ".MP4", "(2)", "no matches", ""] {
        search.query = query
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let matches = library.items.filter { q.isEmpty || $0.displayName.lowercased().contains(q) || $0.name.lowercased().contains(q) }
        check(search.filtered == matches, "Search matches the reference for \(query.debugDescription)")
        for index in matches.indices {
            search.index = index
            check(search.current == matches[index], "Navigation returns the complete expected item")
        }
    }
    search.query = "glacier"
    search.all = []
    check(search.current == nil && search.filtered.isEmpty, "Removing items invalidates the active filter")
    search.index = 0
    var replacement = library.item(named: file)!
    replacement.thumb = nil
    search.all = [replacement]
    check(search.current == replacement, "Replacing an item refreshes filtered metadata")
    let fresh = Library(directory: folder, cacheDirectory: cache, watching: false)
    check(fresh.item(named: file)?.kind == .playable, "Restart loads cached video metadata")
    let watched = Library(directory: base.appendingPathComponent("watched"), cacheDirectory: cache)
    try! FileManager.default.copyItem(at: good, to: watched.folder.appendingPathComponent("Added.mov"))
    check(wait(5) { watched.items.first?.kind == .playable }, "Finder-style additions appear through FSEvents")
    let renamed = watched.folder.appendingPathComponent("Z-New.mov")
    try! FileManager.default.moveItem(at: watched.folder.appendingPathComponent("Added.mov"), to: renamed)
    watched.refreshForPresentation()
    check(watched.item(named: "Added.mov") == nil && watched.item(named: "Z-New.mov") != nil,
          "Opening before the watcher callback sees a rename")
    try! FileManager.default.copyItem(at: good, to: watched.folder.appendingPathComponent("A-First.mp4"))
    watched.refreshForPresentation()
    check(watched.items.first?.name == "A-First.mp4" && watched.item(named: "Z-New.mov")?.url.lastPathComponent == "Z-New.mov",
          "New sort order rebuilds the lookup index")
    try! FileManager.default.removeItem(at: renamed)
    watched.refreshForPresentation()
    check(watched.item(named: "Z-New.mov") == nil, "A removed item cannot be selected")
    let inplace = watched.folder.appendingPathComponent("A-First.mp4")
    check(wait(4) { watched.item(named: "A-First.mp4")?.kind == .playable }, "Imported file becomes playable")
    let oldKey = watched.item(named: "A-First.mp4")?.key
    try! Data("broken".utf8).write(to: inplace)
    check(wait(6) { watched.item(named: "A-First.mp4")?.key != oldKey && watched.item(named: "A-First.mp4")?.kind == .needsConvert },
          "In-place changes are picked up by FSEvents")
    let alias = base.appendingPathComponent("alias.mp4")
    try! FileManager.default.createSymbolicLink(at: alias, withDestinationURL: good)
    check(VideoImport.copy([alias], into: folder).skipped == 1 && LocalMedia.input(alias) == nil, "Import and external processing reject symbolic links")
    check(LocalMedia.asset(good).referenceRestrictions == .forbidAll, "AVFoundation media reference policy")
    let spare = folder.appendingPathComponent("Glacier.webm")
    try! FileManager.default.copyItem(at: folder.appendingPathComponent("Glacier.mkv"), to: spare)
    library.rescan()
    check(wait(8) { library.item(named: "Glacier.webm")?.thumb != nil }, "Descriptor-based previews complete")
    library.convert("Glacier.mkv")
    library.convert("Glacier.webm")
    check(wait(16) { library.converting.isEmpty && library.item(named: "Glacier.mkv") == nil && library.item(named: "Glacier.webm") == nil }, "Concurrent conversions with one base name complete")
    check(library.item(named: "Glacier-hevc-1.mp4") != nil && library.item(named: "Glacier-hevc-2.mp4") != nil, "Both converted copies survive")
    check(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Glacier.mkv").path), "Conversion keeps original")
    try! FileManager.default.copyItem(at: spare, to: folder.appendingPathComponent("Cancel.mkv"))
    library.rescan()
    library.convert("Cancel.mkv")
    library.cancelConversions()
    RunLoop.main.run(until: Date().addingTimeInterval(0.35))
    let names = try! FileManager.default.contentsOfDirectory(atPath: folder.path)
    check(library.converting.isEmpty && !names.contains(where: { $0.hasPrefix(".laxwall-converting") }) && !names.contains("Cancel.mp4"), "Quit cancels conversions cleanly")
    var corrupted = CollectionSettings()
    corrupted.lists = [Playlist(title: "A", videos: ["one", "one"])]
    corrupted.plans["test"] = PlaybackPlan(mode: .daily, slots: Array(repeating: TimeSlot(minute: -20), count: 7))
    corrupted.frames["test"] = ["one": Framing(zoom: -1, x: 2, y: -2)]
    corrupted.save()
    let clean = CollectionSettings.read()
    check(clean.plans["test"]?.slots.count == 3 && clean.plans["test"]?.mode == .manual, "Malformed schedule resets safely")
    check(clean.frames["test"]?["one"] == Framing(zoom: 1, x: 1, y: 0), "Saved framing values are clamped")
    check(clean.lists.first?.videos == ["one"], "Duplicate saved playlist entries removed")
    wall.shutDown()
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    setbuf(stdout, nil)
    defer { Prefs.d.removePersistentDomain(forName: Prefs.suite) }
    checkTiming()
    checkFraming()
    integration()
    print("Passed \(count) checks")
}
#endif
