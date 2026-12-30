# LaxWall

Play local videos as live wallpapers on your Mac. Frame the same clip differently on each display, rotate a playlist, or set a morning, evening and night schedule. LaxWall lives in the menu bar and leaves your system desktop picture unchanged.

[Apple silicon DMG](https://github.com/laxoniix/LaxWall/releases/download/v1.0.0/LaxWall-1.0.0-Apple-Silicon.dmg) · [Intel DMG](https://github.com/laxoniix/LaxWall/releases/download/v1.0.0/LaxWall-1.0.0-Intel.dmg) · [Offline demo](https://github.com/laxoniix/LaxWall/releases/download/v1.0.0/LaxWall-demo.html) · [Controls](#controls) · [Privacy](#privacy) · [MIT license](LICENSE)

[![LaxWall demo showing a moonlit lake](docs/night.webp)](https://laxoniix.github.io/LaxWall/)

## Installation

**macOS 14 or later · Apple silicon or Intel**

Download the [disk image for your Mac](https://github.com/laxoniix/LaxWall/releases/latest). Choose the chip shown in **About This Mac**. Open the DMG and drag LaxWall to Applications. Both builds use ad hoc signatures and have not been notarized by Apple. macOS may block them. Read [Apple’s guidance](https://support.apple.com/en-us/102445) or build from source below.

The [release](https://github.com/laxoniix/LaxWall/releases/tag/v1.0.0) includes SHA-256 checksums. Tests ran on Apple silicon and under Rosetta. Native Intel hardware has not been tested.

### Build from source

The app builds locally with Swift, AppKit, SwiftUI, AVFoundation and Metal. Run `xcode-select --install` if you need the Command Line Tools. After installation, open Terminal and run

```sh
git clone https://github.com/laxoniix/LaxWall.git
cd LaxWall
./build.sh
open build/LaxWall.app
```

Look for the display-and-wave icon in the menu bar. A filled icon means at least one desktop is playing. Quit the running copy before rebuilding. To launch at login, put the app in its permanent location first, then enable **Start at login**.

## Controls

1. Drag a video onto the menu bar icon or into the open panel. **Add videos…** opens the macOS file picker and accepts multiple files. Copies go into Movies/Wallpapers in your home folder. You can also use **Open folder** and manage that folder directly in Finder.
2. Select a display, **Both**, or **All displays**, then click a thumbnail. **None** restores the ordinary desktop for that selection. A manual selection stops automatic changes for the selected screens.
3. Click the heart to save a favorite. Click the crop symbol to adjust **one display at a time**. The editor uses a still frame. Choose **Fit** to see the whole clip, or **Fill** to zoom and drag. **Reset** centers the video. **Save frame** preserves the active schedule. **Set wallpaper** switches that display to the selected video.
4. Open **Browse** for the full-screen live chooser. It opens on the display under the pointer. Swipe or use ← and → to browse, ↑ and ↓ to choose a display, F to favorite, ⌘R to shuffle, Return to apply, Escape or ⌘W to close. Click a side card to bring it forward or the center card to apply it.

## Playlists and schedules

- In **Playlists**, name a list, select videos in order, then use the arrows to rearrange them. **Rotate…** opens the schedule editor with that list selected. Removing a list leaves the files intact.
- In **Schedule**, select the target display first. **Rotate** cycles through all playable videos, favorites or a named list. Choose a change interval from a minute to a day. **Daily schedule** has three editable local start times. Each can play one video or rotate through a collection until the following start time. The last slot carries through midnight.
- Click **Apply** to save. Applying a rotation starts with the first available video. A daily schedule follows the current local time, even after sleep. **Manual** keeps the current video and stops automatic changes. A missing list or empty source is flagged in the panel.
- Screens remember settings by display ID. Favorites, playlist membership, framing and manual selections use filenames. Renaming or moving a video can break those links.

## Settings

- **Glass transition** switches between live wallpapers using Metal. Reduce Motion, a covered screen or missing frames can skip the wipe.
- **Pause on battery** defaults to on for a fresh setup. **Play until plugged in** makes a temporary exception. Playback pauses on lock, sleep, session switch, and when macOS reports a desktop fully covered. A maximized window can leave the menu bar strip visible, so it may not count as fully covered.
- **Start at login** registers this app at its current location. Set it after placing the app where you intend to keep it.
- Click **Browse shortcut** to record a letter or number with ⌥ or ⌃, optionally adding ⌘ and Shift. Escape cancels. The default is ⌃⌥⇧⌘W. Reset and Disable are available. Hammerspoon is unnecessary.
- The menu bar panel follows the system appearance. The chooser keeps its high-contrast controls over the desktop.

## Video files

MP4, MOV and M4V use AVFoundation. Actual compatibility depends on the codec. Optional FFmpeg and ffprobe with the fd protocol support conversion and thumbnails for additional formats including MKV and WebM. Conversion creates a silent HEVC MP4 alongside the original. The library hides a converted source while its generated copy remains available. Originals are preserved.

Import copies in the background. A same-name identical file is skipped. Different content gets a numbered name. The folder watcher picks up Finder changes. The library skips symbolic links. Use regular, self-contained video files.

## Privacy

- The Mac app uses local media files. It has no accounts, analytics, advertising, or built-in downloads. The [website demo](https://laxoniix.github.io/LaxWall/) previews a selected file in your browser.
- Videos stay in `~/Movies/Wallpapers`. Thumbnail and metadata caches live in `~/Library/Caches/com.laxoniix.laxwall`. Preferences include local filenames, playlists and screen assignments. The bundle ID stays `com.laxoniix.laxwall` for compatibility.
- LaxWall looks for optional media tools in standard Homebrew and system locations. Only use trusted binaries and videos. The app passes an open file descriptor to the tools. If a file fails to convert, check your FFmpeg version and codec support.
- Local automation is off by default. When enabled, other processes in your login session can send commands to LaxWall. Keep it disabled unless you use local shortcuts or scripts.

To uninstall, turn off **Start at login**, quit LaxWall, and move the app to Trash. Removing the app leaves your videos, settings and cached files in place.

## Tests

Run [Tests/run.sh](Tests/run.sh) in a graphical Mac session with FFmpeg and ffprobe installed. The suite uses generated clips, disposable preferences and offscreen windows. Pass an existing directory to save panel screenshots.

```sh
Tests/run.sh
```

Physical display changes, lock and sleep, battery switching, Finder drag and drop and login startup still need hands-on verification. Before reporting an issue, remove private filenames and desktop images from screenshots and logs.

## Local automation

First enable **Settings → Local commands** in the running app.

```sh
B=build/LaxWall.app/Contents/MacOS/LaxWall
"$B" --send status
"$B" --send pause
"$B" --send play
"$B" --send 'apply:example.mp4:all'
"$B" --send 'none:all'
"$B" --send chooser
"$B" --send chooser:next
"$B" --send chooser:close
/usr/bin/log show --last 5m --predicate 'subsystem == "com.laxoniix.laxwall"' --style compact
```

Targets can also be a display name or UUID. The older MacBook and Ultrawide aliases are retained. The command channel uses a local message port. Disable **Local commands** to close the port.

## Code map

- Sources/main.swift and Shortcut.swift handle the status item, import panel, drag target, commands and keyboard shortcut.
- Library.swift and Import.swift handle the watched folder, copying, validation, previews and optional conversion.
- Wallpaper.swift, Screens.swift and PlaybackPlan.swift manage playback, timing, display identity, saved collections and framing.
- Popover.swift and Editors.swift implement the panel, playlists, schedules and frame editor.
- Chooser.swift implements live Cover Flow. Transition.swift blends the outgoing and incoming video frames using the saved crops.
- Icons.swift draws the menu bar icon. Tools/AppIcon.swift creates the app icon at build time.
- docs/ contains the static website and original demonstration artwork.

## Packaging

Run `Tools/package.sh` with [dmgbuild](https://github.com/dmgbuild/dmgbuild) 1.6.5 on your path to create both DMGs and a checksum file under `build/releases`. The script builds in a temporary directory and refuses to overwrite existing packages. It does not publish or notarize anything.

## License

[MIT](LICENSE) · laxoniix
