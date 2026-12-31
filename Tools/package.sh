#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
command -v dmgbuild >/dev/null || { echo "Install dmgbuild 1.6.5 first." >&2; exit 1; }
[[ ! -L build && ! -L build/releases ]] || exit 1
mkdir -p build/releases
output="$PWD/build/releases"
export LAXWALL_WORK=$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)/LaxWall-pack.XXXXXXXX")
trap 'rm -rf "$LAXWALL_WORK"' EXIT
mkdir "$LAXWALL_WORK"/{Sources,Tools,images}
cp Sources/*.swift "$LAXWALL_WORK/Sources/"
cp Tools/AppIcon.swift "$LAXWALL_WORK/Tools/"
cp build.sh "$LAXWALL_WORK/"
for cpu in arm64 x86_64; do
    LAXWALL_ARCH="$cpu" "$LAXWALL_WORK/build.sh"
    app="$LAXWALL_WORK/build/LaxWall.app"
    version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
    if [[ "$cpu" = arm64 ]]; then
        swift Tools/Installer.swift "$LAXWALL_WORK" "$version"
    fi
    [[ "$(lipo -archs "$app/Contents/MacOS/LaxWall")" = "$cpu" ]]
    if [[ "$cpu" = arm64 ]]; then name=Apple-Silicon; else name=Intel; fi
    file="LaxWall-$version-$name.dmg"
    [[ ! -e "$output/$file" && ! -e "$output/SHA256SUMS.txt" ]] || { echo "Output exists" >&2; exit 1; }
    dmgbuild -s Tools/dmg-settings.py LaxWall "$LAXWALL_WORK/images/$file"
    hdiutil verify -quiet "$LAXWALL_WORK/images/$file"
done
cd "$LAXWALL_WORK/images"
shasum -a 256 *.dmg > SHA256SUMS.txt
mv -n *.dmg SHA256SUMS.txt "$output/"
