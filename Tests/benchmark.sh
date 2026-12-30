#!/bin/zsh
# Profile the release-optimized sources with temporary files and isolated defaults.
set -euo pipefail
cd "${0:A:h:h}"
command -v ffmpeg >/dev/null || { echo "The benchmark requires FFmpeg." >&2; exit 1; }
work=$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)/LaxWall-bench.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
ffmpeg -v error -f lavfi -i testsrc2=size=1920x1080:rate=24:duration=5 -an -c:v h264_videotoolbox "$work/test.mp4"
ffmpeg -v error -i "$work/test.mp4" -vf scale=560:-2 -frames:v 1 "$work/poster.jpg"
inputs=()
for source in Sources/*.swift; do
    [[ "$source" == Sources/main.swift ]] || inputs+=("$source")
done
swiftc -O -swift-version 5 -D LAXWALL_TEST "${inputs[@]}" Tests/Performance/main.swift -o "$work/bench"
"$work/bench" "$work" "${1:-500}"
