#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
build_args=(--package-path "$project_root" --build-system native --configuration "${TRAFFICLAB_BUILD_CONFIGURATION:-debug}")
# The host CLT's 27.x SDK declares SwiftUI macros without shipping their plugin.
# Use the installed 26.5 SDK when available; no downloaded toolchain is required.
if [[ "${TRAFFICLAB_BUILD_CONFIGURATION:-debug}" == release ]]; then
    build_args+=(-Xswiftc -DTRAFFICLAB_PACKAGED)
    if [[ -n "${TRAFFICLAB_SWIFT_SCRATCH:-}" ]]; then
        build_args+=(--scratch-path "$TRAFFICLAB_SWIFT_SCRATCH")
    fi
fi
sdk_path="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
if [ -d "$sdk_path" ]; then build_args+=(--sdk "$sdk_path"); fi
swift build "${build_args[@]}"
bin_path="$(swift build "${build_args[@]}" --show-bin-path)"
app_path="${TRAFFICLAB_APP_PATH:-$project_root/TrafficLab.app}"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$bin_path/TrafficLab" "$app_path/Contents/MacOS/TrafficLab"
if [[ "${TRAFFICLAB_BUILD_CONFIGURATION:-debug}" == release ]]; then
    strip -S -x "$app_path/Contents/MacOS/TrafficLab"
fi
for bundle in "$bin_path"/*.bundle; do
    if [ -d "$bundle" ]; then
        destination="$app_path/Contents/Resources/$(basename "$bundle")"
        rm -rf "$destination"
        cp -R "$bundle" "$app_path/Contents/Resources/"
        find "$destination" -type d -name __pycache__ -prune -exec rm -rf {} +
    fi
done
icon_work="$(mktemp -d)"
trap 'rm -rf "$icon_work"' EXIT
swift "$project_root/scripts/make-icon.swift" "$icon_work/master.png"
mkdir "$icon_work/TrafficLab.iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$icon_work/master.png" --out "$icon_work/TrafficLab.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$icon_work/master.png" --out "$icon_work/TrafficLab.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icon_work/TrafficLab.iconset" -o "$app_path/Contents/Resources/TrafficLab.icns"
cat > "$app_path/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>TrafficLab</string>
<key>CFBundleIdentifier</key><string>dev.trafficlab.desktop</string>
<key>CFBundleIconFile</key><string>TrafficLab</string>
<key>CFBundleName</key><string>TrafficLab</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.12</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSDocumentsFolderUsageDescription</key><string>TrafficLab uses this folder to read registered projects and run the development proxy engine.</string>
</dict></plist>
PLIST
mkdir -p "$app_path/Contents/Resources/ko.lproj"
cp "$project_root/Localization/ko.lproj/InfoPlist.strings" "$app_path/Contents/Resources/ko.lproj/"
codesign --force --deep --sign - "$app_path"
printf '%s\n' "$app_path"
