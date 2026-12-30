import Foundation

struct Playlist: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var title: String
    var videos: [String] = []
}

enum Source: Codable, Equatable, Hashable {
    case library, favorites, list(String), video(String)
}

struct TimeSlot: Codable, Hashable {
    var minute: Int
    var source: Source = .library
}

struct PlaybackPlan: Codable, Hashable {
    enum Mode: String, Codable { case manual, rotation, daily }
    var mode: Mode = .manual
    var source: Source = .library
    var minutes = 30
    var start = Date()
    var slots = [TimeSlot(minute: 420), TimeSlot(minute: 1020), TimeSlot(minute: 1320)]

    struct Selection {
        var file: String?
        var next: Date?
    }

    // Wall-clock slots follow local time across sleep, time zone changes and DST.
    // The night slot before sunrise belongs to the previous calendar day.
    func select(at now: Date, calendar: Calendar = .current, choices: (Source) -> [String]) -> Selection {
        guard mode != .manual else { return Selection() }
        var anchor = start
        var active = source
        var boundary: Date?
        if mode == .daily {
            var latest = Date.distantPast
            for slot in slots {
                let time = DateComponents(hour: slot.minute / 60, minute: slot.minute % 60, second: 0)
                if let next = calendar.nextDate(after: now, matching: time, matchingPolicy: .nextTime) {
                    boundary = min(boundary ?? next, next)
                }
                // Search forward from yesterday to include an exact boundary at "now".
                let today = calendar.startOfDay(for: now)
                let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
                for day in [yesterday, today] {
                    if let d = calendar.nextDate(after: day.addingTimeInterval(-1), matching: time, matchingPolicy: .nextTime),
                       d <= now, d > latest {
                        latest = d
                        active = slot.source
                    }
                }
            }
            guard latest != .distantPast else { return Selection(next: boundary) }
            anchor = latest
        }
        let files = choices(active)
        guard files.count > 1 else { return Selection(file: files.first, next: boundary) }
        let interval = Double(max(minutes, 1)) * 60
        // A clock correction may put "now" before the original anchor.
        let tick = floor(now.timeIntervalSince(anchor) / interval)
        let position = Int(tick.truncatingRemainder(dividingBy: Double(files.count)))
        let index = (position + files.count) % files.count
        let next = anchor.addingTimeInterval((tick + 1) * interval)
        return Selection(file: files[index], next: min(next, boundary ?? next))
    }
}

struct CollectionSettings: Codable, Equatable {
    var favorites: [String] = []
    var lists: [Playlist] = []
    var plans: [String: PlaybackPlan] = [:]
    var frames: [String: [String: Framing]] = [:]

    func videos(_ source: Source, playable: [String]) -> [String] {
        let available = Set(playable)
        switch source {
        case .library: return playable
        case .favorites: return favorites.filter(available.contains)
        case .list(let id): return lists.first { $0.id == id }?.videos.filter(available.contains) ?? []
        case .video(let name): return available.contains(name) ? [name] : []
        }
    }

    static let key = "collection.v1"
    static func read(_ defaults: UserDefaults = Prefs.d) -> Self {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        var clean = value
        var ids = Set<String>()
        clean.lists = clean.lists.filter { ids.insert($0.id).inserted }
        for i in clean.lists.indices {
            var names = Set<String>()
            clean.lists[i].videos = clean.lists[i].videos.filter { names.insert($0).inserted }
        }
        var favorites = Set<String>()
        clean.favorites = clean.favorites.filter { favorites.insert($0).inserted }
        for (id, var plan) in clean.plans {
            if plan.slots.count != 3 || plan.slots.contains(where: { !(0..<1440).contains($0.minute) }) {
                plan.slots = PlaybackPlan().slots
                plan.mode = .manual
            }
            if !(1...1440).contains(plan.minutes) { plan.minutes = 30 }
            if abs(plan.start.timeIntervalSinceReferenceDate) > 1e12 { plan.start = Date() }
            clean.plans[id] = plan
        }
        clean.frames = clean.frames.mapValues { videos in
            videos.mapValues { f in
                Framing(fit: f.fit, zoom: min(3, max(1, f.zoom)), x: min(1, max(0, f.x)), y: min(1, max(0, f.y)))
            }
        }
        return clean
    }

    func save(_ defaults: UserDefaults = Prefs.d) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

struct Framing: Codable, Equatable {
    var fit = false
    var zoom: CGFloat = 1
    var x: CGFloat = 0.5
    var y: CGFloat = 0.5

    // All coordinates use a top-left origin. Fit always shows the full video.
    func rect(in size: CGSize, aspect: CGFloat) -> CGRect {
        guard size.width > 0, size.height > 0, aspect > 0 else { return .zero }
        let height = fit ? min(size.width / aspect, size.height) : max(size.width / aspect, size.height) * zoom
        let width = height * aspect
        return CGRect(x: (size.width - width) * (fit ? 0.5 : x),
                      y: (size.height - height) * (fit ? 0.5 : y), width: width, height: height)
    }

    func moved(by delta: CGSize, in size: CGSize, aspect: CGFloat) -> Framing {
        var copy = self
        guard !fit else { return self }
        let r = rect(in: size, aspect: aspect)
        if r.width > size.width + 0.01 { copy.x = min(1, max(0, x - delta.width / (r.width - size.width))) }
        if r.height > size.height + 0.01 { copy.y = min(1, max(0, y - delta.height / (r.height - size.height))) }
        return copy
    }

    func mapping(in size: CGSize, aspect: CGFloat) -> SIMD4<Float> {
        let r = rect(in: size, aspect: aspect)
        guard !r.isEmpty else { return SIMD4(1, 1, 0, 0) }
        return SIMD4(Float(size.width / r.width), Float(size.height / r.height),
                     Float(-r.minX / r.width), Float(-r.minY / r.height))
    }
}

extension Item {
    var aspect: CGFloat {
        guard let meta, meta.height > 0, meta.width > 0 else { return 16 / 9 }
        return CGFloat(meta.width) / CGFloat(meta.height)
    }
}
