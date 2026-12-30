import SwiftUI
import ServiceManagement

extension Color {
    static let lxPurple = Color(red: 0x8A / 255, green: 0x6C / 255, blue: 0xEF / 255)
    static let lxAsh = Color(nsColor: .secondaryLabelColor)
    static let lxRose = Color(red: 0xFF / 255, green: 0x9A / 255, blue: 0xA8 / 255)
    static let lxAmber = Color(red: 0xF5 / 255, green: 0xD6 / 255, blue: 0x8A / 255)
    static let lxSurface = Color.primary.opacity(0.055)
    static let lxHair = Color.primary.opacity(0.09)
}

/// Thumbnails decoded only while the popover is open; the cache dies with the popover.
@MainActor
final class ThumbCache: ObservableObject {
    private let images = NSCache<NSURL, NSImage>()
    init() { images.countLimit = 72 }
    func image(_ url: URL?) -> NSImage? {
        guard let url else { return nil }
        if let i = images.object(forKey: url as NSURL) { return i }
        let i = NSImage(contentsOf: url)
        if let i { images.setObject(i, forKey: url as NSURL) }
        return i
    }
}

enum Login {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    static var needsApproval: Bool { SMAppService.mainApp.status == .requiresApproval }
    static func set(_ on: Bool) -> String? {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; return nil }
        catch { return error.localizedDescription }
    }
}

struct PopoverView: View {
    @ObservedObject var library: Library
    @ObservedObject var wall: WallpaperController
    @StateObject private var thumbs = ThumbCache()
    @State private var target = Prefs.target
    @State private var login = Login.enabled
    @State private var loginNote: String?
    var openFolder: () -> Void
    var openChooser: () -> Void
    var quit: () -> Void

    private let width: CGFloat = 572
    private let pad: CGFloat = 14
    private let cols = 3

    enum Page: String, CaseIterable {
        case library = "Library", favorites = "Favorites", playlists = "Playlists", schedule = "Schedule", settings = "Settings"

        var symbol: String {
            switch self {
            case .library: return "square.grid.2x2"
            case .favorites: return "heart"
            case .playlists: return "rectangle.stack"
            case .schedule: return "clock"
            case .settings: return "gearshape"
            }
        }
    }

    @State var page: Page = .library
    @State var frameItem: Item?
    @State private var dropping = false
    @State private var initialSource: Source?
    @ObservedObject private var commands = LocalCommands.shared
    @ObservedObject private var shortcuts = ShortcutStore.shared
    var addVideos: () -> Void = {}
    var heightLimit: CGFloat = 650

    private var visibleItems: [Item] {
        if page == .favorites { return library.favoritesOnly(wall.collection.favorites) }
        return library.items
    }

    private var panelHeight: CGFloat { min(650, max(438, heightLimit)) }
    private var contentHeight: CGFloat { panelHeight - 248 }
    private var displayID: String {
        wall.targetIDs(target).first ?? wall.screens.first?.id ?? ""
    }

    var body: some View {
        Group {
            if let item = frameItem, let latest = library.item(named: item.name), latest.kind == .playable {
                FrameEditor(wall: wall, item: latest, image: thumbs.image(latest.thumb), display: displayID) {
                    frameItem = nil
                }.frame(height: min(530, panelHeight))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    header.padding(.horizontal, pad).padding(.top, 12).padding(.bottom, 10)
                    displayBar.padding(.horizontal, pad).padding(.bottom, 10)
                    tabs.padding(.horizontal, pad).padding(.bottom, 10)
                    Divider()
                    content
                    Divider()
                    footer.padding(.horizontal, pad).padding(.vertical, 10)
                }
            }
        }
        .frame(width: width)
        .tint(.lxPurple)
        .onAppear { target = Screens.normalizedTarget(target, screens: wall.screens) }
        .onChange(of: wall.screens) { _, screens in target = Screens.normalizedTarget(target, screens: screens) }
        .onChange(of: target) { _, v in Prefs.target = v }
        .onChange(of: library.lastAdded) { _, name in if name != nil { page = .library } }
        .onChange(of: page) { _, newPage in
            if newPage != .schedule { initialSource = nil }
            shortcuts.stopRecording()
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !library.importing, urls.contains(where: \.isFileURL) else { return false }
            frameItem = nil
            page = .library
            library.add(urls)
            return true
        } isTargeted: { dropping = $0 }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12).fill(.regularMaterial)
                    .overlay(Label("Drop to copy into Wallpapers", systemImage: "plus.circle.fill").font(.title3))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.lxPurple, lineWidth: 2))
                    .padding(8).allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private var displayBar: some View {
        if wall.screens.count > 3 {
            ScrollView(.horizontal) { screenPicker }.scrollIndicators(.automatic)
        } else { screenPicker }
    }

    private var tabs: some View {
        HStack(spacing: 3) {
            ForEach(Page.allCases, id: \.self) { tab in
                Button { page = tab } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.symbol)
                        Text(tab.rawValue)
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(tab == page ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background(tab == page ? Color.lxPurple.opacity(0.17) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == tab ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var content: some View {
        let rows = visibleItems
        switch page {
        case .library where library.items.isEmpty:
            emptyState.padding(pad)
        case .favorites where rows.isEmpty:
            VStack(spacing: 10) {
                Image(systemName: "heart").font(.title2).foregroundStyle(Color.lxPurple)
                Text("No favorites yet").font(.headline)
                Text("Click the heart on a video or press F while browsing.").font(.subheadline).foregroundStyle(.secondary)
                Button("Open library") { page = .library }.buttonStyle(ChipStyle())
            }.frame(maxWidth: .infinity, minHeight: 212)
        case .library, .favorites:
            grid(rows).padding(.top, 10)
        case .playlists:
            PlaylistEditor(wall: wall, library: library, thumbs: thumbs) { source in
                initialSource = source
                page = .schedule
            }.frame(height: min(380, contentHeight))
        case .schedule:
            ScrollView {
                ScheduleEditor(wall: wall, library: library, target: target, initial: initialSource)
                    .id(target).frame(minHeight: 286)
            }.frame(height: min(306, contentHeight))
        case .settings:
            ScrollView { settings.padding(16) }.frame(height: min(290, contentHeight))
        }
    }

    // MARK: header

    private var playingCount: Int { wall.states.values.filter(\.playing).count }

    private var statusLine: String {
        let on = wall.states.values.filter { $0.file != nil }
        if library.importing { return "Copying videos…" }
        if let issue = library.folderIssue { return issue }
        if let message = library.importMessage { return message }
        if !wall.unavailable.isDisjoint(with: wall.targetIDs(target)) { return "Schedule needs an available video" }
        if on.isEmpty { return "No wallpaper selected" }
        if wall.userPaused { return "Paused" }
        if playingCount == 0 { return "Paused, " + (on.compactMap(\.reason).first ?? "idle") }
        return playingCount == 1 ? "Playing on 1 screen" : "Playing on \(playingCount) screens"
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("LaxWall").font(.system(size: 15, weight: .semibold)).tracking(-0.2)
                HStack(spacing: 6) {
                    Circle().fill(playingCount > 0 ? Color.lxPurple : Color.lxAsh.opacity(0.6))
                        .frame(width: 6, height: 6)
                        .shadow(color: playingCount > 0 ? .lxPurple.opacity(0.8) : .clear, radius: 3)
                    Text(statusLine).font(.system(size: 11)).foregroundStyle(Color.lxAsh).lineLimit(1).help(statusLine)
                    if library.importMessage != nil {
                        Button { library.importMessage = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Dismiss import result")
                    }
                }
            }
            Spacer()
            if wall.batteryPaused && wall.hasAnyWallpaper {
                Button("Play until plugged in") { wall.togglePlayback() }.buttonStyle(ChipStyle())
            }
            if wall.targetIDs(target).contains(where: { (wall.collection.plans[$0]?.mode ?? .manual) != .manual }) {
                Button { page = .schedule } label: { Label("Scheduled", systemImage: "clock") }.buttonStyle(ChipStyle())
            }
            Button { wall.togglePlayback() } label: {
                Image(systemName: wall.userPaused || wall.batteryPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ChipStyle(round: true))
            .help(wall.batteryPaused ? "Play until plugged in" : (wall.userPaused ? "Play" : "Pause"))
            .disabled(!wall.hasAnyWallpaper)
        }
    }

    // MARK: screen picker: one segment per display, drawn to its real shape and showing what plays on it

    private var screenPicker: some View {
        HStack(spacing: 6) {
            ForEach(wall.screens) { s in
                segment(id: s.id, name: s.name, sub: sub(for: s.id), selected: target == s.id) {
                    DisplayShape(aspect: s.frame.width / max(1, s.frame.height), image: thumbs.image(thumbURL(for: s.id)),
                                 lit: target == s.id, playing: wall.states[s.id]?.playing ?? false)
                }
            }
            if wall.screens.count > 1 {
                segment(id: "all", name: wall.screens.count == 2 ? "Both" : "All displays", sub: "apply to all", selected: target == "all") {
                    ZStack {
                        ForEach(Array(wall.screens.prefix(2).enumerated()), id: \.offset) { i, s in
                            DisplayShape(aspect: s.frame.width / max(1, s.frame.height), image: thumbs.image(thumbURL(for: s.id)),
                                         lit: target == "all", playing: wall.states[s.id]?.playing ?? false, maxW: 34, maxH: 20)
                                .offset(x: i == 0 ? -7 : 9, y: i == 0 ? -3 : 4)
                        }
                    }
                }
            }
        }
    }

    private func sub(for id: String) -> String {
        guard let st = wall.states[id], st.file != nil else { return "off" }
        return st.playing ? "playing" : (st.reason ?? "paused")
    }

    private func thumbURL(for id: String) -> URL? {
        guard let f = wall.states[id]?.file else { return nil }
        return library.item(named: f)?.thumb
    }

    private func segment<V: View>(id: String, name: String, sub: String, selected: Bool, @ViewBuilder art: () -> V) -> some View {
        Button { target = id } label: {
            VStack(spacing: 6) {
                art().frame(height: 34)
                VStack(spacing: 1) {
                    Text(name).font(.system(size: 11, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.primary : Color.lxAsh)
                    Text(sub).font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(sub == "playing" ? Color.lxPurple.opacity(0.95) : Color.lxAsh.opacity(0.85))
                }
                .lineLimit(1)
            }
            .frame(minWidth: wall.screens.count > 3 ? 115 : 0, maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Color.lxPurple.opacity(0.12) : Color.lxSurface.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(selected ? Color.lxPurple.opacity(0.50) : Color.clear, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(id == "all" ? "Apply to every screen" : "Apply to \(name)")
    }

    // MARK: grid

    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 10), count: cols) }

    private func gridHeight(_ count: Int) -> CGFloat {
        let rows = CGFloat((count + 1 + cols - 1) / cols)
        let tileW = (width - 2 * pad - 10 * CGFloat(cols - 1)) / CGFloat(cols)
        let tileH = tileW * 9 / 16 + 40
        return min(rows * tileH + (rows - 1) * 12 + 2, contentHeight - 20)
    }

    private func grid(_ rows: [Item]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVGrid(columns: columns, spacing: 12) {
                    noneTile
                    ForEach(rows) { it in tile(it).id(it.name) }
                }.padding(.horizontal, pad).padding(.bottom, 12)
            }
            .frame(height: gridHeight(rows.count) + 12)
            .onChange(of: library.lastAdded, initial: true) { _, name in
                if let name, library.importMessage != nil { proxy.scrollTo(name, anchor: .center) }
            }
        }
    }

    private func screensShowing(_ name: String?) -> [String] {
        wall.screens.filter { wall.states[$0.id]?.file == name }.map(\.name)
    }

    private func isCurrentOnTarget(_ name: String?) -> Bool {
        let ids = wall.targetIDs(target)
        return !ids.isEmpty && ids.allSatisfy { wall.states[$0]?.file == name }
    }

    private func badges(_ names: [String]) -> some View {
        let text = names.count > 1 && names.count == wall.screens.count ? (names.count == 2 ? "Both" : "All") : names.joined(separator: " + ")
        return Text(text).lineLimit(1).truncationMode(.tail).frame(maxWidth: 92)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.lxPurple))
            .padding(6)
    }

    private var noneTile: some View {
        let showing = screensShowing(nil)
        let current = isCurrentOnTarget(nil)
        return Button { wall.apply(nil, to: target) } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.55))
                        .overlay(Image(systemName: "rectangle.slash").font(.system(size: 18, weight: .light)).foregroundStyle(Color.lxAsh))
                    if !showing.isEmpty { badges(showing) }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(ring(current))
                Text("None").font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text("desktop picture").font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.lxAsh)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TileStyle())
        .help("Turn the video off on the selected screen")
    }

    private func ring(_ on: Bool) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(on ? Color.lxPurple : Color.white.opacity(0.08), lineWidth: on ? 2 : 1)
            .shadow(color: on ? Color.lxPurple.opacity(0.55) : .clear, radius: 6)
    }

    @ViewBuilder private func tile(_ it: Item) -> some View {
        let showing = screensShowing(it.name)
        let current = isCurrentOnTarget(it.name)
        let convertible = it.kind == .needsConvert
        let favorite = wall.collection.favorites.contains(it.name)
        let body = VStack(alignment: .leading, spacing: 5) {
            // Fixed 16:9 box; the thumbnail fills it as an overlay, so a 21:9 (or any) wallpaper can't widen its tile
            // and spill over the neighbouring tiles.
            Color.black.opacity(0.5)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let img = thumbs.image(it.thumb) {
                        Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                            .saturation(convertible ? 0.25 : 1)
                            .opacity(convertible ? 0.45 : 1)
                    } else if it.kind == .checking {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .overlay { if convertible { convertOverlay(it) } }
                .overlay(alignment: .topLeading) { if !showing.isEmpty { badges(showing) } }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(ring(current))
            Text(it.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
            Text(facts(it)).font(.system(size: 10, design: .monospaced)).foregroundStyle(Color.lxAsh).lineLimit(1)
        }
        if convertible || it.kind == .checking {
            body
        } else {
            Button { wall.apply(it.name, to: target) } label: { body.contentShape(Rectangle()) }
                .buttonStyle(TileStyle())
                .help("Show \(it.displayName) on \(target == "all" ? "every screen" : (wall.screens.first { $0.id == target }?.name ?? "screen"))")
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 4) {
                        if it.thumb != nil {
                            Button { frameItem = it } label: { Image(systemName: "crop").frame(width: 24, height: 24) }
                                .help("Frame on a display").accessibilityLabel("Frame \(it.displayName)")
                        }
                        Button { wall.toggleFavorite(it.name) } label: {
                            Image(systemName: favorite ? "heart.fill" : "heart")
                                .foregroundStyle(favorite ? Color.pink : .white).frame(width: 24, height: 24)
                        }.help(favorite ? "Remove favorite" : "Add favorite").accessibilityLabel("Toggle favorite for \(it.displayName)")
                    }
                    .font(.system(size: 12, weight: .medium)).buttonStyle(.plain).foregroundStyle(.white)
                    .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 6)).padding(5)
                }
        }
    }

    private func facts(_ it: Item) -> String {
        if library.unreadable.contains(it.key) { return "Unreadable file" }
        var s = it.meta?.facts ?? (it.kind == .needsConvert ? "Conversion required" : "Checking…")
        if it.kind == .needsConvert { s += "  \(it.ext)" }
        return s
    }

    @ViewBuilder private func convertOverlay(_ it: Item) -> some View {
        VStack(spacing: 6) {
            if let p = library.converting[it.name] {
                Text(p < 0 ? "Converting…" : "Converting \(Int(p * 100)) %")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule().fill(Color.lxPurple).frame(width: max(4, 110 * CGFloat(max(0, p))))
                        .animation(.easeOut(duration: 0.25), value: p)
                }
                .frame(width: 110, height: 3)
            } else if library.unreadable.contains(it.key) {
                Text("Can’t read video").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.lxRose)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([it.url]) }.buttonStyle(ChipStyle())
            } else if Tools.ffmpeg == nil {
                Text("ffmpeg not found").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.lxAmber)
                Text("brew install ffmpeg").font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.white)
            } else if let err = library.convertErrors[it.name] {
                Text(err).font(.system(size: 10)).foregroundStyle(Color.lxRose).lineLimit(2).multilineTextAlignment(.center)
                Button("Retry") { library.convert(it.name) }.buttonStyle(ChipStyle())
            } else {
                Text("Needs converting").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.lxAmber)
                Button("Convert") { library.convert(it.name) }.buttonStyle(ChipStyle())
                    .help("Make an HEVC copy next to it with ffmpeg")
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(.black.opacity(0.50))
    }

    private var emptyState: some View {
        VStack(spacing: 9) {
            Image(systemName: "display.and.arrow.down").font(.system(size: 32, weight: .light)).foregroundStyle(Color.lxPurple)
            Text("Choose your first live wallpaper").font(.system(size: 16, weight: .semibold))
            Text("Drop videos here or on the menu bar icon.\nCopies go to Movies/Wallpapers. Your originals stay in place.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Add videos…", action: addVideos).buttonStyle(MainStyle()).padding(.top, 4).disabled(library.importing)
            Text("MP4, MOV and M4V  ·  More formats with FFmpeg").font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(DotField().clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.lxSurface))
    }

    private var footer: some View {
        HStack(spacing: 9) {
            if !library.items.isEmpty {
                Button(action: addVideos) { Label("Add videos…", systemImage: "plus") }
                    .buttonStyle(MainStyle()).disabled(library.importing)
            }
            Button(action: openFolder) { Label("Open folder", systemImage: "folder") }.buttonStyle(ChipStyle())
            Button(action: openChooser) { Label("Browse", systemImage: "rectangle.stack") }
                .buttonStyle(ChipStyle())
                .help("Full-screen chooser · \(shortcuts.current.label)")
                .disabled(!library.items.contains { $0.kind == .playable })
            Spacer()
            Button("Quit LaxWall", action: quit).buttonStyle(PlainTextStyle())
        }
    }

    private var settings: some View {
        VStack(spacing: 15) {
            toggleRow("Glass transition", detail: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? "Reduce Motion is on" : nil,
                      isOn: Binding(get: { wall.transition != .none }, set: { wall.transition = $0 ? .glassOuter : .none }))
            toggleRow("Pause on battery", detail: wall.batteryOverride ? "Playing until plugged in" : (wall.onBattery ? "On battery now" : nil),
                      isOn: Binding(get: { wall.pauseOnBattery }, set: { wall.pauseOnBattery = $0 }))
            toggleRow("Start at login", detail: loginNote, detailColor: .secondary,
                      isOn: Binding(get: { login }, set: { v in
                          let err = Login.set(v)
                          login = Login.enabled
                          loginNote = err ?? (Login.needsApproval ? "Approve in System Settings › Login Items" : nil)
                      }))
            toggleRow("Local commands", detail: commands.error ?? "Allow apps in this login session to control LaxWall",
                      isOn: Binding(get: { commands.enabled }, set: commands.setEnabled))
            Divider()
            HStack {
                Text("Browse shortcut")
                Spacer()
                Button(shortcuts.recording ? "Press keys…  ⎋" : shortcuts.current.label) { shortcuts.record() }.frame(minWidth: 92)
                Button("Reset") { shortcuts.set(.standard) }
                Button("Disable") { shortcuts.set(.off) }
            }
            HStack {
                Text(shortcuts.message ?? "Click the shortcut to change it. Use F for favorites and ⌘R to shuffle in Browse.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            HStack {
                Label("Appearance follows macOS", systemImage: "circle.lefthalf.filled")
                Spacer()
                Text(Tools.ffmpeg == nil ? "FFmpeg optional" : "FFmpeg available")
            }.font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { if Login.needsApproval { loginNote = "Approve in System Settings › Login Items" } }
        .onDisappear { shortcuts.stopRecording() }
    }

    private func toggleRow(_ title: String, detail: String?, detailColor: Color = .lxAsh, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 12))
            if let detail { Text(detail).font(.system(size: 10.5)).foregroundStyle(detailColor).lineLimit(1) }
            Spacer()
            Toggle("", isOn: isOn).accessibilityLabel(title).toggleStyle(.switch).controlSize(.mini).labelsHidden().tint(.lxPurple)
        }
    }
}

// MARK: - pieces

/// A display drawn to its real aspect ratio, showing what plays on it.
struct DisplayShape: View {
    let aspect: CGFloat
    let image: NSImage?
    let lit: Bool
    let playing: Bool
    var maxW: CGFloat = 52
    var maxH: CGFloat = 30

    var body: some View {
        let w = min(maxW, maxH * aspect), h = w / aspect
        ZStack {
            Color(white: 0.06)
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).opacity(playing ? 1 : 0.55) }
        }
        .frame(width: w, height: h)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
            .strokeBorder(lit ? Color.lxPurple : Color.white.opacity(0.18), lineWidth: lit ? 1.5 : 1))
        .shadow(color: lit ? Color.lxPurple.opacity(0.45) : .black.opacity(0.4), radius: lit ? 5 : 2)
    }
}

/// Static dot field, drawn once (Canvas, no animation).
struct DotField: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 9
            let c = CGPoint(x: size.width / 2, y: size.height * 0.36)
            let maxD = hypot(size.width, size.height) * 0.55
            var y: CGFloat = step / 2
            while y < size.height {
                var x: CGFloat = step / 2
                while x < size.width {
                    let d = hypot(x - c.x, y - c.y) / maxD
                    let a = max(0, 0.30 * (1 - d * 1.15))
                    if a > 0.01 {
                        let s: CGFloat = d < 0.3 ? 1.6 : 1.2
                        ctx.fill(Path(CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s)), with: .color(Color.lxAsh.opacity(a)))
                    }
                    x += step
                }
                y += step
            }
        }
        .allowsHitTesting(false)
    }
}

struct ChipStyle: ButtonStyle {
    var round = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, round ? 0 : 10).padding(.vertical, round ? 0 : 5)
            .background(Group {
                if round { Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.2 : 0.1)) }
                else { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.2 : 0.1)) }
            })
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct MainStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.lxPurple.opacity(configuration.isPressed ? 0.8 : 1)))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct PlainTextStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11.5)).foregroundStyle(Color.lxAsh.opacity(configuration.isPressed ? 0.6 : 1))
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct TileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { TileBody(configuration: configuration) }
    struct TileBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        var body: some View {
            configuration.label
                .brightness(hover ? 0.05 : 0)
                .scaleEffect(configuration.isPressed ? 0.975 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { hover = $0 }
        }
    }
}
