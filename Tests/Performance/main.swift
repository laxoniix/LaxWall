import AppKit
import Foundation
import SwiftUI

let root = URL(fileURLWithPath: CommandLine.arguments[1])
guard let n = Int(CommandLine.arguments[2]), (10...2000).contains(n) else {
  fatalError("Choose a library size between 10 and 2000.")
}
let rounds = 11
let files = root.appendingPathComponent("clips-\(n)")
let cache = root.appendingPathComponent("previews-\(n)")
let fs = FileManager.default
// Distinct filenames with a warm, on-disk metadata and thumbnail cache.
// Hard links keep the test volume small. No clip playback is timed.
if !fs.fileExists(atPath: files.path) {
  try fs.createDirectory(at: files, withIntermediateDirectories: true)
  try fs.createDirectory(at: cache, withIntermediateDirectories: true)
  let jpg = try Data(contentsOf: root.appendingPathComponent("poster.jpg"))
  let json = try JSONEncoder().encode(Meta(width: 1920, height: 1080, fps: 24, duration: 5))
  for i in 0..<n {
    let scene = ["night-drive", "city_lights", "city_run", "forest-잔잔", "city-lights"][i % 5]
    let url = files.appendingPathComponent("\(scene)_\(i).1920x1080.mp4")
    try fs.linkItem(at: root.appendingPathComponent("test.mp4"), to: url)
    let v = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
    let key = MainActor.assumeIsolated {
      Library.hash(
        "\(url.lastPathComponent)|\(v.fileSize!)|\(v.contentModificationDate!.timeIntervalSince1970)"
      )
    }
    try json.write(to: cache.appendingPathComponent(key + ".json"))
    try jpg.write(to: cache.appendingPathComponent(key + ".jpg"))
  }
}
@MainActor
func measure(_ name: String, _ count: Int = rounds, _ action: () -> Int) {
  var times: [Double] = []
  var digest = 0
  for i in -2..<count {
    let start = DispatchTime.now().uptimeNanoseconds
    let result = autoreleasepool { action() }
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    if i >= 0 {
      times.append(elapsed)
      digest &+= result
    }
  }
  times.sort()
  print(
    name, String(format: "%.6f", times[count / 2]),
    String(format: "%.6f", times[Int(ceil(0.95 * Double(count))) - 1]), digest)
}
MainActor.assumeIsolated {
  _ = NSApplication.shared
  NSApp.setActivationPolicy(.prohibited)
  print("Operation median_ms p95_ms result_check")
  let library = Library(directory: files, cacheDirectory: cache, watching: true)
  precondition(
    library.items.count == n && library.items.allSatisfy { $0.thumb != nil && $0.kind == .playable }
  )
  let model = ChooserModel()
  model.all = library.items
  let names = library.items.map(\.name)
  let membership = names.enumerated().compactMap { $0.offset.isMultiple(of: 2) ? $0.element : nil }
  measure("scan") {
    library.rescan()
    return library.items.count
  }
  measure("open") {
    library.refreshForPresentation()
    model.all = library.items.filter {
      $0.kind != .checking && !library.unreadable.contains($0.key)
    }
    return model.filtered.count
  }
  measure("lookup") {
    var sum = 0
    for name in names { sum &+= library.item(named: name)?.key.utf8.count ?? 0 }
    return sum
  }
  measure("favorites") { library.favoritesOnly(membership).count }
  measure("query") {
    var sum = 0
    for word in ["cit", "city li", "city lights"] {
      model.query = word
      sum += model.filtered.count
    }
    return sum
  }
  model.query = "city lights"
  // Model-only navigation with a filter already set. No windows or animations here.
  measure("walk") {
    var sum = 0
    for i in 0..<6 {
      let count = model.filtered.count
      model.index = (i + 1) % max(1, count)
      sum += model.current?.name.utf8.count ?? 0
    }
    return sum
  }
  var settings = CollectionSettings()
  settings.favorites = membership
  settings.lists = [Playlist(title: "Night drive", videos: membership)]
  settings.save()
  // Construct each panel in an offscreen window and force initial SwiftUI layout.
  let wall = WallpaperController(previewWith: library)
  let ui = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 572, height: 600), styleMask: .borderless,
    backing: .buffered, defer: false)
  ui.isReleasedWhenClosed = false
  for page in [PopoverView.Page.library, .favorites, .playlists, .schedule] {
    measure("UI_" + page.rawValue) {
      let view = PopoverView(
        library: library, wall: wall, openFolder: {}, openChooser: {}, quit: {}, page: page)
      let host = NSHostingView(rootView: view)
      ui.contentView = host
      host.layoutSubtreeIfNeeded()
      let result = Int(host.fittingSize.height)
      ui.contentView = nil
      return result
    }
  }
  ui.close()
  Prefs.d.removePersistentDomain(forName: Prefs.suite)
}
