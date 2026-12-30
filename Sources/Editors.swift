import SwiftUI

struct FrameEditor: View {
    @ObservedObject var wall: WallpaperController
    let item: Item
    let image: NSImage?
    @State var display: String
    @State private var framing = Framing()
    @State private var origin: Framing?
    let done: () -> Void

    private var screen: ScreenInfo? { wall.screens.first { $0.id == display } }
    private func load() {
        framing = wall.collection.frames[display]?[item.name] ?? Framing()
        origin = nil
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Label("Frame wallpaper", systemImage: "crop").font(.headline)
                Spacer()
                Picker("Display", selection: $display) {
                    ForEach(wall.screens) { Text($0.name).tag($0.id) }
                }.labelsHidden().frame(maxWidth: 230)
            }
            if let screen {
                GeometryReader { box in
                    let scale = min(box.size.width / screen.frame.width, box.size.height / screen.frame.height)
                    let size = CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
                    let r = framing.rect(in: size, aspect: item.aspect)
                    Color.black
                        .frame(width: size.width, height: size.height)
                        .overlay(alignment: .topLeading) {
                            if let image {
                                Image(nsImage: image).resizable()
                                    .frame(width: r.width, height: r.height)
                                    .offset(x: r.minX, y: r.minY)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.primary.opacity(0.18)))
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 1).onChanged { value in
                            if origin == nil { origin = framing }
                            framing = (origin ?? framing).moved(by: value.translation, in: size, aspect: item.aspect)
                        }.onEnded { _ in origin = nil })
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text(framing.fit ? "Fit shows the whole video with black bars where needed." : "Drag the image to reposition it. Zoom in for more room to move.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    Picker("Scale", selection: $framing.fit) {
                        Text("Fill").tag(false)
                        Text("Fit").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 124)
                    Image(systemName: "magnifyingglass")
                    Slider(value: $framing.zoom, in: 1...3).disabled(framing.fit).accessibilityLabel("Zoom")
                    Text("\(Int(((framing.fit ? 1 : framing.zoom) * 100).rounded()))%")
                        .monospacedDigit().frame(width: 42)
                    Button("Reset") { framing = Framing() }
                }
            } else {
                Text("Choose a connected display.").frame(maxHeight: .infinity)
            }
            HStack {
                Text(item.displayName).font(.subheadline).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button(wall.states[display]?.file == item.name ? "Save frame" : "Set wallpaper") {
                    wall.saveFrame(framing, name: item.name, id: display)
                    done()
                }.keyboardShortcut(.defaultAction).disabled(screen == nil)
            }
        }
        .padding(18)
        .onAppear(perform: load)
        .onChange(of: display) { _, _ in load() }
    }
}

struct PlaylistEditor: View {
    @ObservedObject var wall: WallpaperController
    @ObservedObject var library: Library
    @ObservedObject var thumbs: ThumbCache
    var rotate: (Source) -> Void
    @State private var id = ""
    @State private var draft = ""
    @State private var editing = false
    @State private var creating = false
    @State private var deleting = false
    private var lists: [Playlist] { wall.collection.lists }
    private var selected: Playlist? { lists.first { $0.id == id } }
    private var title: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var available: [Item] { library.items.filter { $0.kind == .playable } }
    private var valid: Bool {
        !title.isEmpty && !lists.contains { ($0.id != id || creating) && $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame }
    }

    private func save() {
        guard valid else { return }
        if creating {
            let list = Playlist(title: title)
            wall.collection.lists.append(list)
            id = list.id
        } else if let i = lists.firstIndex(where: { $0.id == id }) {
            wall.collection.lists[i].title = title
        }
        editing = false
    }

    private func edit(_ change: (inout [String]) -> Void) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        change(&wall.collection.lists[i].videos)
    }

    var body: some View {
        let playable = available
        let ordered = selected?.videos ?? []
        let positions = Dictionary(ordered.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        return VStack(alignment: .leading, spacing: 12) {
            if editing {
                HStack {
                    TextField("Playlist name", text: $draft).textFieldStyle(.roundedBorder).onSubmit(save)
                    if !lists.isEmpty { Button("Cancel") { editing = false } }
                    Button(creating ? "Create" : "Rename", action: save).disabled(!valid)
                }
                if !valid && !title.isEmpty { Text("That name is already in use.").font(.caption) }
            } else if let list = selected {
                HStack {
                    Picker("Playlist", selection: $id) {
                        ForEach(lists) { Text($0.title).tag($0.id) }
                    }.labelsHidden().frame(maxWidth: 240, alignment: .leading)
                    Button { draft = ""; creating = true; editing = true } label: { Image(systemName: "plus") }.help("New playlist")
                    Button { draft = list.title; creating = false; editing = true } label: { Image(systemName: "pencil") }.help("Rename")
                    Button { deleting = true } label: { Image(systemName: "trash") }.help("Delete playlist")
                    Spacer()
                    Button("Rotate…") { rotate(.list(id)) }.disabled(!playable.contains { positions[$0.name] != nil })
                }
                if deleting {
                    HStack {
                        Text("Remove this playlist? The videos will stay in your library.").font(.caption)
                        Spacer()
                        Button("Cancel") { deleting = false }
                        Button("Remove", role: .destructive) {
                            wall.collection.lists.removeAll { $0.id == id }
                            chooseFirst()
                        }
                    }
                }
            }
            if let list = selected, !editing {
                Text("Select videos in playback order. Use the arrows to reorder them.")
                    .font(.subheadline).foregroundStyle(.secondary)
                let names = ordered + playable.compactMap { positions[$0.name] == nil ? $0.name : nil }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(names, id: \.self) { name in playlistRow(name, list: list, index: positions[name]) }
                    }
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.stack").font(.largeTitle).foregroundStyle(Color.lxPurple)
                    Text(creating ? "Create a playlist, then pick videos to rotate." : "Choose a new name for this playlist.")
                        .foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .onAppear(perform: chooseFirst)
        .onChange(of: id) { _, _ in deleting = false }
        .onChange(of: lists.map(\.id)) { _, ids in
            if !editing && !ids.contains(id) { chooseFirst() }
        }
    }

    private func chooseFirst() {
        deleting = false
        id = lists.first?.id ?? ""
        editing = lists.isEmpty
        creating = editing
        draft = ""
    }

    private func playlistRow(_ name: String, list: Playlist, index: Int?) -> some View {
        let item = library.item(named: name)
        return HStack(spacing: 10) {
            Button {
                edit { videos in
                    if index == nil { videos.append(name) } else { videos.removeAll { $0 == name } }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: index == nil ? "circle" : "checkmark.circle.fill")
                        .foregroundStyle(index == nil ? Color.secondary : Color.lxPurple)
                    if let image = thumbs.image(item?.thumb) {
                        Image(nsImage: image).resizable().scaledToFill().frame(width: 54, height: 30)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    Text(item?.displayName ?? name).lineLimit(1)
                    if item?.kind != .playable { Text("Unavailable").foregroundStyle(.secondary).font(.caption) }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if let index {
                Text("\(index + 1)").font(.caption).monospacedDigit()
                Button { edit { $0.swapAt(index, index - 1) } } label: { Image(systemName: "arrow.up") }
                    .disabled(index == 0).help("Move earlier")
                Button { edit { $0.swapAt(index, index + 1) } } label: { Image(systemName: "arrow.down") }
                    .disabled(index + 1 == list.videos.count).help("Move later")
            }
        }.padding(6).background(Color.lxSurface, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct ScheduleEditor: View {
    @ObservedObject var wall: WallpaperController
    @ObservedObject var library: Library
    let target: String
    let initial: Source?
    @State private var plan = PlaybackPlan()
    @State private var saved = false

    private var ids: [String] { wall.targetIDs(target) }
    private var playable: [Item] { library.items.filter { $0.kind == .playable } }
    private var sources: [Source] {
        switch plan.mode {
        case .manual: return []
        case .rotation: return [plan.source]
        case .daily: return plan.slots.map(\.source)
        }
    }
    private var problem: String? {
        if plan.mode == .daily, Set(plan.slots.map(\.minute)).count != plan.slots.count {
            return "Give each change its own start time."
        }
        for source in sources where wall.collection.videos(source, playable: playable.map(\.name)).isEmpty {
            return "Choose a source with at least one playable video."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Playback", selection: $plan.mode) {
                Text("Manual").tag(PlaybackPlan.Mode.manual)
                Text("Rotate").tag(PlaybackPlan.Mode.rotation)
                Text("Daily schedule").tag(PlaybackPlan.Mode.daily)
            }.pickerStyle(.segmented).labelsHidden()
            if plan.mode == .manual {
                Label("Keep the current wallpaper until you choose another.", systemImage: "hand.tap")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if plan.mode == .rotation {
                    HStack {
                        Text("Rotate through")
                        Spacer()
                        sourcePicker($plan.source, single: false)
                    }
                } else {
                    ForEach(plan.slots.indices, id: \.self) { i in
                        HStack {
                            Text(["Morning", "Evening", "Night"][i]).frame(width: 72, alignment: .leading)
                            DatePicker("Start", selection: time(i), displayedComponents: .hourAndMinute).labelsHidden()
                            Spacer()
                            sourcePicker($plan.slots[i].source, single: true)
                        }
                    }
                }
                if sources.contains(where: { if case .video = $0 { return false }; return true }) {
                    HStack {
                        Text("Change videos every")
                        Spacer()
                        Picker("Interval", selection: $plan.minutes) {
                            ForEach([1, 5, 10, 15, 30, 60, 120, 240, 360, 720, 1440], id: \.self) { n in
                                Text(n < 60 ? "\(n) min" : "\(n / 60) hr").tag(n)
                            }
                        }.labelsHidden().frame(width: 150, alignment: .trailing)
                    }
                }
                Text(plan.mode == .daily ? "Each start time uses local time. Playlists restart at the first video in each period." : "Rotation starts with the first available video and skips missing files.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            HStack {
                if let problem { Text(problem).font(.caption).foregroundStyle(.secondary) }
                else if saved { Label("Saved", systemImage: "checkmark").foregroundStyle(.secondary) }
                else if Set(ids.map { wall.collection.plans[$0] ?? PlaybackPlan(start: .distantPast) }).count > 1 {
                    Text("These displays have different settings. Saving replaces them.").font(.caption)
                } else { Text("Choosing a video manually stops its schedule.").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button(target == "all" ? "Apply to all displays" : "Apply") {
                    plan.start = Date()
                    wall.setPlan(plan, target: target)
                    saved = true
                }.buttonStyle(MainStyle()).disabled(problem != nil || ids.isEmpty)
            }
        }
        .controlSize(.small)
        .padding(16)
        .onAppear {
            if let id = ids.first, let current = wall.collection.plans[id] { plan = current }
            if let initial { plan.mode = .rotation; plan.source = initial }
        }
        .onChange(of: plan) { previous, current in
            if previous.mode != current.mode || previous.source != current.source || previous.slots != current.slots || previous.minutes != current.minutes { saved = false }
        }
    }

    private func time(_ i: Int) -> Binding<Date> {
        Binding(get: {
            let calendar = Calendar.current
            return calendar.date(from: DateComponents(year: 2001, month: 1, day: 15, hour: plan.slots[i].minute / 60, minute: plan.slots[i].minute % 60)) ?? Date()
        }, set: { date in
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            plan.slots[i].minute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        })
    }

    private func sourcePicker(_ binding: Binding<Source>, single: Bool) -> some View {
        Picker("Source", selection: binding) {
            Text("All videos").tag(Source.library)
            Text("Favorites").tag(Source.favorites)
            ForEach(wall.collection.lists) { list in Text(list.title).tag(Source.list(list.id)) }
            if single {
                Divider()
                ForEach(playable) { item in Text(item.displayName).tag(Source.video(item.name)) }
            }
            if wall.collection.videos(binding.wrappedValue, playable: playable.map(\.name)).isEmpty {
                switch binding.wrappedValue {
                case .video: Text("Missing video").tag(binding.wrappedValue)
                case .list(let id) where !wall.collection.lists.contains(where: { $0.id == id }):
                    Text("Deleted playlist").tag(binding.wrappedValue)
                default: EmptyView()
                }
            }
        }.labelsHidden().frame(width: 242, alignment: .trailing)
    }
}
