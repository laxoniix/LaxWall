#!/bin/zsh
# Offscreen tests and screenshots. Real settings, desktop and movie folder are never used.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null || { echo "Tests require FFmpeg and ffprobe"; exit 1; }
WORK=$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)/LaxWall-tests.XXXXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/in" "$WORK/collision"
ffmpeg -v error -f lavfi -i "testsrc2=size=640x360:rate=24:duration=2" -an -c:v h264_videotoolbox "$WORK/in/Glacier.mp4"
ffmpeg -v error -f lavfi -i "smptebars=size=240x360:rate=24:duration=2" -an -c:v h264_videotoolbox "$WORK/collision/Glacier.mp4"
ffmpeg -v error -i "$WORK/in/Glacier.mp4" -c copy "$WORK/in/Glacier.mkv"
printf "broken clip" > "$WORK/in/Bad.mov"
: > "$WORK/in/Zero.mp4"
for f in Sources/*.swift; do
    if [[ "$f" != "Sources/main.swift" ]]; then inputs+=("$f"); fi
done
swiftc -warnings-as-errors -swift-version 5 -D LAXWALL_TEST "$inputs[@]" Tests/main.swift -o "$WORK/tests"
"$WORK/tests" "$WORK" "$@"
