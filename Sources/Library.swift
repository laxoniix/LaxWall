import AppKit
import AVFoundation
import CoreServices
import os

let log = Logger(subsystem: "com.laxoniix.laxwall", category: "app")

struct Meta: Codable, Equatable {
    var width: Int
    var height: Int
    var fps: Double
    var duration: Double

    var facts: String {
        let fpsText = fps.isFinite && fps < 1e6 && fps >= 1 ? "\(Int(fps.rounded())) fps" : "– fps"
        let s = duration.isFinite && duration >= 0 && duration < 1e12 ? Int(duration.rounded()) : 0
        return "\(width)×\(height)  \(fpsText)  \(s / 60):" + String(format: "%02d", s % 60)
    }
}

struct Item: Identifiable, Equatable {
    enum Kind { case checking, playable, needsConvert }
    let name: String
    let url: URL
    var kind: Kind
    let key: String        // cache key: name + size + mtime
    var meta: Meta?
    var thumb: URL?
    var id: String { name }
    var title: String { (name as NSString).deletingPathExtension }
    var ext: String { url.pathExtension.lowercased() }
    /// "angel-bound-by-thorns.3840x2160" -> "angel bound by thorns" (resolution lives in the facts line)
    var displayName: String {
        var t = title.replacingOccurrences(of: #"[._ -]?\d{3,5}[xX×]\d{3,5}$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[-_]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? title : t
    }
}

enum LocalMedia {
    static func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
    }

    // Give FFmpeg one seekable descriptor. Never let a movie select a URL,
    // network protocol, arbitrary playlist or other input from the filesystem.
    static let restrictions = ["-protocol_whitelist", "fd", "-format_whitelist",
        "matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,avi,flv,asf,ogg,mpeg,mpegts"]

    static func input(_ url: URL) -> FileHandle? {
        guard url.isFileURL else { return nil }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else {
            close(fd)
            return nil
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
}

enum Tools {
    static func find(_ name: String) -> String? {
        ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"].map { "\($0)/\(name)" }
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            .first { path in
                var info = stat()
                return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG &&
                    (info.st_uid == getuid() || info.st_uid == 0) && info.st_mode & S_IWOTH == 0 &&
                    FileManager.default.isExecutableFile(atPath: path)
            }
    }
    static let ffmpeg = find("ffmpeg")
    static let ffprobe = find("ffprobe")
}

/// The wallpaper folder: listing, watching (FSEvents, no polling), metadata + thumbnail cache, conversion.
@MainActor
final class Library: ObservableObject {
    @Published private(set) var importing = false
    @Published var importMessage: String?
    @Published private(set) var lastAdded: String?
    @Published private(set) var folderIssue: String?

    func add(_ urls: [URL]) {
        guard !urls.isEmpty, !importing else { return }
        importing = true
        importMessage = nil
        lastAdded = nil
        Task {
            let destination = folder
            let result = await Task.detached(priority: .userInitiated) {
                VideoImport.copy(urls, into: destination)
            }.value
            rescan()
            importing = false
            lastAdded = result.added.first
            importMessage = result.message
        }
    }

    let folder: URL
    let cache: URL
    @Published private(set) var items: [Item] = []
    @Published private(set) var converting: [String: Double] = [:]   // name -> 0...1 (or -1 unknown)
    @Published private(set) var convertErrors: [String: String] = [:]
    var onChange: (() -> Void)?

    private var stream: FSEventStreamRef?
    private struct DirectoryStamp: Equatable {
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ folder: URL) {
            var info = stat()
            guard stat(folder.path, &info) == 0 else { return nil }
            inode = info.st_ino
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }
    private var lastScan: DirectoryStamp?
    private var preparing = false
    private var queue: [String] = []
    private var indexByName: [String: Int] = [:]
    private var failedKeys: Set<String> = []
    private var prepared = Set<String>()
    @Published private(set) var unreadable = Set<String>()

    func markFailed(_ key: String) {
        failedKeys.insert(key)
        prepared.remove(key)
        rescan()
    }
    private var converted: [String: String] = [:]
    private var conversionsURL: URL { cache.appendingPathComponent("conversions.json") }

    init(directory: URL? = nil, cacheDirectory: URL? = nil, watching: Bool = true) {
        folder = directory ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/Wallpapers", isDirectory: true)
        cache = cacheDirectory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("com.laxoniix.laxwall", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: conversionsURL),
           let records = try? JSONDecoder().decode([String: String].self, from: data) { converted = records }
        rescan()
        if folderIssue == nil { pruneCaches() }
        if watching { watch() }
    }

    /// Only reclaim generated, long-unreferenced metadata in the app cache.
    private func pruneCaches() {
        let retained = Set(items.map(\.key)).union(converted.keys)
        let directory = cache
        DispatchQueue.global(qos: .utility).async {
            let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let cutoff = Date().addingTimeInterval(-7 * 86400)
            for file in files where ["jpg", "json"].contains(file.pathExtension) {
                let key = file.deletingPathExtension().lastPathComponent
                guard key.count <= 16, UInt64(key, radix: 16) != nil, !retained.contains(key),
                      let attrs = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
                      attrs.isRegularFile == true, attrs.isSymbolicLink != true,
                      let date = attrs.contentModificationDate, date < cutoff else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func item(named name: String) -> Item? {
        guard let index = indexByName[name] else { return nil }
        return items[index]
    }

    func favoritesOnly(_ names: [String]) -> [Item] {
        let favorites = Set(names)
        return items.filter { favorites.contains($0.name) }
    }

    // MARK: scanning

    /// Finder additions/removals can precede the coalesced FSEvents callback.
    /// Check the directory once, and keep in-place edits on the full watcher path.
    func refreshForPresentation() {
        guard stream != nil, folderIssue == nil, let lastScan, lastScan == DirectoryStamp(folder) else {
            rescan()
            return
        }
    }

    func rescan() {
        lastScan = DirectoryStamp(folder)
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            if folderIssue != nil { folderIssue = nil }
        } catch {
            folderIssue = "Can’t read Movies/Wallpapers. Check folder access."
            if !items.isEmpty {
                items = []
                indexByName.removeAll()
                queue.removeAll()
                prepared.removeAll()
                onChange?()
            }
            return
        }
        let resources = Set(keys)
        var found: [Item] = []
        var changed = false
        found.reserveCapacity(urls.count)
        for u in urls {
            let ext = u.pathExtension.lowercased()
            let kind: Item.Kind
            if VideoImport.native.contains(ext) { kind = .playable }
            else if VideoImport.convertible.contains(ext) { kind = .needsConvert }
            else { continue }
            let v = try? u.resourceValues(forKeys: resources)
            guard v?.isRegularFile == true, v?.isSymbolicLink != true, (v?.fileSize ?? 0) > 0 else { continue }
            let name = u.lastPathComponent
            let key = Self.hash("\(name)|\(v?.fileSize ?? 0)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)")
            var it: Item
            if let old = item(named: name), old.key == key {
                it = old
                if old.kind != .needsConvert && failedKeys.contains(key) {
                    it.kind = .needsConvert
                    changed = true
                }
            } else {
                changed = true
                it = Item(name: name, url: u, kind: kind, key: key)
                loadCached(&it)
                if kind == .playable {
                    if failedKeys.contains(key) { it.kind = .needsConvert }
                    else if it.meta == nil { it.kind = .checking }
                }
            }
            found.append(it)
        }
        // The watcher can fire again for our own writes. When every file matched
        // its previous version, its sort order, thumbnail and queued work are intact.
        if !changed && found.count == items.count && converted.isEmpty { return }
        // Only hide a source when we made a converted copy from this exact file.
        let keysOnDisk = Set(found.map(\.key))
        failedKeys.formIntersection(keysOnDisk)
        prepared.formIntersection(keysOnDisk)
        if !unreadable.isSubset(of: keysOnDisk) { unreadable.formIntersection(keysOnDisk) }
        let present = Set(found.map(\.name))
        let stale = convertErrors.keys.filter { !present.contains($0) }
        for name in stale { convertErrors[name] = nil }
        let live = converted.filter { keysOnDisk.contains($0.key) && present.contains($0.value) }
        if live != converted {
            converted = live
            saveConversions()
        }
        let playableNames = Set(found.filter { $0.kind == .playable }.map(\.name))
        found.removeAll { item in
            guard item.kind == .needsConvert, let output = converted[item.key] else { return false }
            return playableNames.contains(output)
        }
        found.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if found != items {
            items = found
            // Only scans change order or membership. Preparing a thumbnail just updates its row.
            indexByName = Dictionary(found.indices.map { (found[$0].name, $0) }, uniquingKeysWith: { first, _ in first })
            onChange?()
        }
        queue = found.reversed().compactMap { it in
            (it.meta == nil || it.thumb == nil) && !prepared.contains(it.key) ? it.name : nil
        }
        pump()
    }

    private func saveConversions() {
        if let data = try? JSONEncoder().encode(converted) {
            try? data.write(to: conversionsURL, options: .atomic)
        }
    }

    private func loadCached(_ it: inout Item) {
        let jpg = cache.appendingPathComponent(it.key + ".jpg"), json = cache.appendingPathComponent(it.key + ".json")
        if FileManager.default.fileExists(atPath: jpg.path) { it.thumb = jpg }
        if let d = try? Data(contentsOf: json), let m = try? JSONDecoder().decode(Meta.self, from: d) { it.meta = m }
    }

    private func pump() {
        guard !preparing, let name = queue.popLast(), let it = item(named: name) else { return }
        prepared.insert(it.key)
        preparing = true
        Task { @MainActor in
            await self.prepare(it)
            self.preparing = false
            self.pump()
        }
    }

    /// One-time work per file: metadata + thumbnail, both written to the cache.
    private func prepare(_ it: Item) async {
        let jpg = cache.appendingPathComponent(it.key + ".jpg"), json = cache.appendingPathComponent(it.key + ".json")
        var meta: Meta?
        var ok = false
        if it.kind != .needsConvert {
            let asset = LocalMedia.asset(it.url)
            do {
                guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
                let (size, t, fps) = try await track.load(.naturalSize, .preferredTransform, .nominalFrameRate)
                let dur = try await asset.load(.duration)
                let playable = try await asset.load(.isPlayable)
                guard playable, dur.seconds.isFinite, dur.seconds > 0 else { throw CocoaError(.fileReadUnsupportedScheme) }
                let r = CGRect(origin: .zero, size: size).applying(t)
                guard r.width.isFinite, r.height.isFinite,
                      (1...65536).contains(abs(r.width)), (1...65536).contains(abs(r.height)) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                meta = Meta(width: Int(abs(r.width)), height: Int(abs(r.height)), fps: Double(fps), duration: dur.seconds)
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                gen.maximumSize = CGSize(width: 560, height: 560)
                let at = CMTime(seconds: min(1.0, max(0, dur.seconds * 0.1)), preferredTimescale: 600)
                let cg = try await gen.image(at: at).image
                if let data = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
                    try? data.write(to: jpg, options: .atomic); ok = FileManager.default.fileExists(atPath: jpg.path)
                }
            } catch {
                log.notice("prepare failed for \(it.name, privacy: .private): \(error.localizedDescription, privacy: .private)")
                // A partial copy will get a new key as soon as its size or modification time changes.
                markFailed(it.key)
                return
            }
        } else {
            meta = await probe(it.url)
            if meta != nil {
                ok = await ffmpegThumb(it.url, to: jpg)
            } else if Tools.ffprobe != nil || failedKeys.contains(it.key) {
                unreadable.insert(it.key)
            }
        }
        if let meta, !failedKeys.contains(it.key), let d = try? JSONEncoder().encode(meta) {
            try? d.write(to: json, options: .atomic)
        }
        if let i = indexByName[it.name], items[i].key == it.key {
            var row = items[i]
            row.meta = meta ?? row.meta
            if ok { row.thumb = jpg }
            if it.kind == .checking { row.kind = .playable }
            if row != items[i] { items[i] = row }
            if it.kind == .checking {
                if converted.values.contains(it.name) { rescan() }
                onChange?()
            }
        }
    }

    private func probe(_ url: URL) async -> Meta? {
        guard let ffprobe = Tools.ffprobe else { return nil }
        let args = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height,avg_frame_rate:format=duration", "-of", "json"] + LocalMedia.restrictions + ["fd:"]
        guard let d = await run(ffprobe, input: url, arguments: args),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let s = (j["streams"] as? [[String: Any]])?.first else { return nil }
        let fr = (s["avg_frame_rate"] as? String ?? "0/1").split(separator: "/").compactMap { Double($0) }
        let fps = fr.count == 2 && fr[1] > 0 ? fr[0] / fr[1] : 0
        let dur = Double((j["format"] as? [String: Any])?["duration"] as? String ?? "0") ?? 0
        return Meta(width: s["width"] as? Int ?? 0, height: s["height"] as? Int ?? 0, fps: fps, duration: dur)
    }

    private func ffmpegThumb(_ url: URL, to jpg: URL) async -> Bool {
        guard let ffmpeg = Tools.ffmpeg else { return false }
        let args = ["-loglevel", "error", "-nostdin"] + LocalMedia.restrictions +
            ["-i", "fd:", "-frames:v", "1", "-vf", "scale=560:560:force_original_aspect_ratio=decrease",
             "-f", "image2pipe", "-c:v", "mjpeg", "pipe:1"]
        guard let data = await run(ffmpeg, input: url, arguments: args), !data.isEmpty else { return false }
        do { try data.write(to: jpg, options: .atomic); return true }
        catch { return false }
    }

    /// Drain stdout while the child is running, including thumbnails larger than a pipe buffer.
    private nonisolated func run(_ exe: String, input: URL, arguments: [String]) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                guard let file = LocalMedia.input(input) else { continuation.resume(returning: nil); return }
                defer { try? file.close() }
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: exe)
                process.arguments = arguments
                process.standardInput = file
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { continuation.resume(returning: nil); return }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 30) { [weak process] in
                    if process?.isRunning == true { process?.terminate() }
                }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: process.terminationStatus == 0 ? data : nil)
            }
        }
    }

    // MARK: conversion

    private var jobs: [String: (process: Process, temporary: URL)] = [:]

    func cancelConversions() {
        for job in jobs.values {
            if job.process.isRunning { job.process.terminate() }
            try? FileManager.default.removeItem(at: job.temporary)
        }
        jobs.removeAll()
        converting.removeAll()
    }

    func convert(_ name: String) {
        guard converting[name] == nil, let it = item(named: name), it.kind == .needsConvert else { return }
        guard let ffmpeg = Tools.ffmpeg else { convertErrors[name] = "ffmpeg not found"; return }
        guard let input = LocalMedia.input(it.url) else { convertErrors[name] = "Video unavailable"; return }
        defer { try? input.close() }
        convertErrors[name] = nil
        let destination = folder.appendingPathComponent(it.title + ".mp4")
        let tmp = folder.appendingPathComponent(".laxwall-converting-\(UUID().uuidString).mp4")
        let duration = it.meta?.duration ?? 0
        converting[name] = -1

        let p = Process(), outPipe = Pipe(), errPipe = Pipe()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.standardInput = input
        p.arguments = ["-hide_banner", "-nostdin", "-n"] + LocalMedia.restrictions +
                      ["-i", "fd:", "-an", "-map_metadata", "-1", "-c:v", "hevc_videotoolbox", "-q:v", "60",
                       "-tag:v", "hvc1", "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-progress", "pipe:1", "-nostats", tmp.path]
        p.standardOutput = outPipe; p.standardError = errPipe
        let tail = ConversionLog()
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            tail.append(data)
        }
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            guard let s = String(data: data, encoding: .utf8), duration > 0 else { return }
            for line in s.split(separator: "\n") where line.hasPrefix("out_time_us=") {
                guard let us = Double(line.dropFirst(12)) else { continue }
                let frac = min(1, max(0, us / 1e6 / duration))
                DispatchQueue.main.async {
                    guard let self, let cur = self.converting[name] else { return }
                    if frac - cur >= 0.01 || cur < 0 { self.converting[name] = frac }
                }
            }
        }
        p.terminationHandler = { [weak self] proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            let status = proc.terminationStatus
            DispatchQueue.main.async {
                guard let self, self.jobs[name]?.temporary == tmp else {
                    try? FileManager.default.removeItem(at: tmp)
                    return
                }
                self.jobs[name] = nil
                self.converting[name] = nil
                if status == 0, let out = try? VideoImport.finish(tmp, as: destination, conversion: true) {
                    self.converted[it.key] = out.lastPathComponent
                    self.saveConversions()
                    log.notice("converted \(name, privacy: .private) -> \(out.lastPathComponent, privacy: .private)")
                } else {
                    try? FileManager.default.removeItem(at: tmp)
                    let errTail = tail.text
                    let last = errTail.split(separator: "\n").last.map(String.init) ?? "exit \(status)"
                    self.convertErrors[name] = "Convert failed: \(last)"
                    log.error("convert failed \(name, privacy: .private): \(errTail, privacy: .private)")
                }
                self.rescan()
            }
        }
        do {
            try p.run()
            jobs[name] = (p, tmp)
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            converting[name] = nil
            convertErrors[name] = "Couldn’t start FFmpeg"
        }
    }

    // MARK: watching (FSEvents, coalesced by the system; zero cost while nothing changes)

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func watch() {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let lib = Unmanaged<Library>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { lib.rescan() }
        }
        guard let s = FSEventStreamCreate(nil, cb, &ctx, [folder.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.6,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)) else { return }
        FSEventStreamSetDispatchQueue(s, DispatchQueue.main)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            return
        }
        stream = s
    }

    static func hash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h &*= 0x100000001b3 }
        return String(h, radix: 16)
    }
}

// Process can deliver stderr while its termination handler is running.
private final class ConversionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""
    var text: String { lock.withLock { buffer } }
    func append(_ data: Data) {
        let fragment = String(decoding: data, as: UTF8.self)
        lock.withLock { buffer = String((buffer + fragment).suffix(400)) }
    }
}
