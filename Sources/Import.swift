import Foundation

struct ImportResult {
    var added = [String]()
    var existing = 0
    var skipped = 0
    var failures = 0

    var message: String {
        var parts = [String]()
        if !added.isEmpty { parts.append("Added \(added.count)") }
        if existing > 0 { parts.append("\(existing) already in library") }
        if skipped > 0 { parts.append("\(skipped) unsupported or empty") }
        if failures > 0 { parts.append("\(failures) failed. Check access and free space.") }
        return parts.joined(separator: " · ")
    }
}

enum VideoImport {
    static let native: Set<String> = ["mp4", "mov", "m4v"]
    static let convertible: Set<String> = ["webm", "mkv", "avi", "flv", "wmv", "ogv", "mpg", "mpeg", "ts", "3gp"]
    static let extensions = native.union(convertible)

    /// Atomically publish a complete file in the same directory, without ever
    /// replacing an existing entry (including links and concurrent imports).
    static func finish(_ temporary: URL, as destination: URL, conversion: Bool = false) throws -> URL {
        let folder = destination.deletingLastPathComponent()
        let base = destination.deletingPathExtension().lastPathComponent
        let ext = destination.pathExtension
        var target = destination
        for index in 1...10000 {
            if renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            let code = errno
            guard code == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            let suffix = conversion ? "-hevc-\(index)" : " (\(index + 1))"
            target = folder.appendingPathComponent("\(base)\(suffix).\(ext)")
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Run on a background thread. Only complete copies become visible to the folder watcher.
    static func copy(_ urls: [URL], into folder: URL) -> ImportResult {
        let fs = FileManager.default
        var result = ImportResult()
        for url in urls {
            guard url.isFileURL, extensions.contains(url.pathExtension.lowercased()) else {
                result.skipped += 1
                continue
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let source = url.standardizedFileURL
                let info = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0,
                      !url.lastPathComponent.hasPrefix(".") else {
                    result.skipped += 1
                    continue
                }
                try fs.createDirectory(at: folder, withIntermediateDirectories: true)
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                let base = url.deletingPathExtension().lastPathComponent
                var target = destination
                var index = 1
                while fs.fileExists(atPath: target.path) {
                    let other = try target.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    if other.isRegularFile == true, other.isSymbolicLink != true,
                       source == target.standardizedFileURL || (other.fileSize == info.fileSize && fs.contentsEqual(atPath: source.path, andPath: target.path)) {
                        break
                    }
                    index += 1
                    target = folder.appendingPathComponent("\(base) (\(index)).\(url.pathExtension)")
                }
                guard !fs.fileExists(atPath: target.path) else {
                    result.existing += 1
                    continue
                }
                let temporary = folder.appendingPathComponent(".laxwall-\(UUID().uuidString).tmp")
                defer { try? fs.removeItem(at: temporary) }
                try fs.copyItem(at: source, to: temporary)
                guard try temporary.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                let saved = try finish(temporary, as: destination)
                result.added.append(saved.lastPathComponent)
            } catch {
                result.failures += 1
            }
        }
        return result
    }
}
