#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$project_root/dist/TrafficLab-0.1.17-macOS-arm64.dmg}"
if [[ "$(uname -m)" != arm64 ]]; then
    printf '%s\n' 'This installer build requires an Apple Silicon Mac.' >&2
    exit 1
fi
command -v uv >/dev/null
mkdir -p "$(dirname "$output")"
output="$(cd "$(dirname "$output")" && pwd)/$(basename "$output")"
work="$(mktemp -d /private/tmp/trafficlab-dmg.XXXXXX)"
mount="$work/mounted"
cleanup() {
    if [[ "${attached:-0}" == 1 ]]; then
        hdiutil detach "$mount" -quiet || return
    fi
    rm -rf "$work"
}
trap cleanup EXIT

app="$work/TrafficLab.app"
TRAFFICLAB_APP_PATH="$app" TRAFFICLAB_BUILD_CONFIGURATION=release \
    TRAFFICLAB_SWIFT_SCRATCH="$work/swift-build" bash "$project_root/scripts/build-app.sh"
resources="$app/Contents/Resources"
python_release="20261201"
python_archive="cpython-3.14.10%2B${python_release}-aarch64-apple-darwin-install_only.tar.gz"
python_digest="ade4bddbbe48904b26c1ac6fd2f54e68e6a33c90ff8dc3f2d45e441a8a950937"
curl --fail --location --silent --show-error --retry 3 \
    "https://github.com/astral-sh/python-build-standalone/releases/download/$python_release/$python_archive" \
    --output "$work/python.tar.gz"
printf '%s  %s\n' "$python_digest" "$work/python.tar.gz" | shasum -a 256 -c -
tar -xzf "$work/python.tar.gz" -C "$resources"
python="$resources/python/bin/python3.14"
site="$resources/python/lib/python3.14/site-packages"
uv pip sync --python "$python" --target "$site" "$project_root/reference/requirements-validation.lock"
"$python" "$project_root/scripts/harden-bundled-mitmproxy.py" "$site"
# pip-generated launchers have staging-time shebangs. Use the relative launcher below.
rm -rf "$site/bin"
# Dependency test suites and fixtures are unnecessary for the runtime installer.
find "$resources/python" -type d \( -name test -o -name tests -o -name testdata \) -prune -exec rm -rf {} +
find "$resources" -type d -name __pycache__ -prune -exec rm -rf {} +
# Keep Python's interpreter and installed runtime dependencies. The app
# does not build Python extensions, install packages, or launch IDLE.
stdlib="$resources/python/lib/python3.14"
rm -rf "$resources/python/include" "$stdlib/idlelib" "$stdlib/ensurepip" \
    "$stdlib"/config-*-darwin "$site/pip" "$site"/pip-*.dist-info
find "$resources/python/bin" -maxdepth 1 \
    \( -name 'pip*' -o -name 'idle*' -o -name 'python*-config' \) -delete
find "$resources/python/lib" -type f -name '*.a' -delete


cat > "$resources/mitmdump" <<'LAUNCHER'
#!/bin/sh
set -eu
resources="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
exec "$resources/python/bin/python3.14" -I -B -c 'from mitmproxy.tools.main import mitmdump; mitmdump()' "$@"
LAUNCHER
chmod 755 "$resources/mitmdump"
"$resources/mitmdump" --version
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"

# Populate a fresh writable image, including the Finder volume icon and install shortcut.
hdiutil create -quiet -size 512m -fs HFS+ -volname TrafficLab "$work/install.dmg"
mkdir "$mount"
hdiutil attach "$work/install.dmg" -nobrowse -mountpoint "$mount" -quiet
attached=1
ditto "$app" "$mount/TrafficLab.app"
ln -s /Applications "$mount/Applications"
cp "$resources/TrafficLab.icns" "$mount/.VolumeIcon.icns"
SetFile -a C "$mount"
hdiutil detach "$mount" -quiet
attached=0
hdiutil convert "$work/install.dmg" -quiet -format UDZO -o "$work/final.dmg"
hdiutil verify "$work/final.dmg" -quiet
mv "$work/final.dmg" "$output"
(cd "$(dirname "$output")" && shasum -a 256 "$(basename "$output")" > "$(basename "$output").sha256")
printf '%s\n' "$output"
