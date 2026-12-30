# LaxWall performance · 2026-12-31

## Scope

- Baseline 365d28b. The running app used 2.11% and 2.22% of one CPU core during normal playback in two five-window runs. No recent regression was reported.
- Workload. Open a warm library, browse filtered clips, and lay out Favorites and Playlists with half of the clips selected. Use 14 and 500 entries, then check another size of 137.
- Target. Keep library preparation below 5 ms for 500 cached clips. Avoid repeating searches on navigation. Preserve the actual video frame rate, decoder sharing, animation, controls, order and file handling.
- Method. Apple silicon on AC, macOS 26.2, two displays, normal desktop activity. Four paired rounds, alternating which build ran first. Eleven samples per build per round after two warmups. Swift optimization enabled for both. Temporary directories, isolated settings and offscreen views.
- Limits. These are median component timings, excluding human input, Finder, first-time video decoding and presentation of frames on the monitor. The search query is an optional automation command. Unfiltered browsing does not incur that search cost.

## Results

| Work for 500 clips | Before (ms) | After (ms) |
| --- | ---: | ---: |
| Scan unchanged files including directory enumeration | 6.552 | 3.595 |
| Prepare chooser data with a current folder watcher | 6.887 | 0.110 |
| Look up each filename once | 30.850 | 0.415 |
| Filter 250 favorites in library order | 19.664 | 0.525 |
| Three successive queries with warm labels | 7.283 | 1.022 |
| Six filtered index changes and item reads | 29.660 | 0.0039 |
| Initial Favorites view construction and layout | 93.659 | 46.651 |
| Initial Playlists view construction and layout | 77.133 | 61.430 |

The six index changes reuse matches. This isolates model work and does not time the animation. The item checksums agreed in every paired run. Regression tests also compare complete matches after changing the query, replacing metadata and removing files.

For 14 items, chooser preparation went from 0.165 to 0.006 ms and a forced scan from 0.172 to 0.125 ms. The full panel timings varied too much to establish a small-library UI win. For 137 items, chooser preparation went from 1.535 to 0.033 ms. No speedup is claimed for normal playback.

## What changed

| Suspect and control | Finding and decision |
| --- | --- |
| Repeated linear filename searches | Replacing a 500-item lookup pass with a map reduced a 33 ms control to 0.32 ms. Keep an index of the current rows. Rebuild it when membership or order changes. |
| Membership scans for each row | A set reduced a 20.8 ms control to 0.58 ms. Build transient sets or position maps once per view update. Keep the original ordering. |
| Refiltering on every movement | Using known matches took about 0.003 ms for six reads. Keep only the current matches and lazily normalized names for one chooser session. Invalidate both on new library contents. |
| Re-reading the directory on every open | Omitting the scan in a control reduced preparation to 0.16 ms. Check the directory stamp with an active watcher. Always scan on a change notification, missing watcher, or read error. Tests cover rapid renames, deletes and in-place edits. |
| First stamp implementation | Reading all folder attributes raised the small scan to 0.26 ms. Replaced it with stat and reused unchanged ordering. |
| Login setting and playback | The compiled login query cost about 1 ms. Leave this and the playback path alone. |

The index is bounded by the number of current files. The extra search strings and matches exist only while searching in the chooser. No new persistent cache, dependency or polling timer.

## Repeat

Run `Tests/benchmark.sh 500` on a Mac with FFmpeg, then repeat with 14 and 137. The test uses distinct filenames and hard links to a generated video so disk use stays small. It prints median and p95 milliseconds with output checks. Run `Tests/run.sh` with an optional existing output directory to check behavior and render the panels.
