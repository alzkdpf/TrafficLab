#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
test_args=(--package-path "$project_root" --build-system native)
sdk_path="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
if [ -d "$sdk_path" ]; then test_args+=(--sdk "$sdk_path"); fi
frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
if [ -d "$frameworks/Testing.framework" ]; then
    test_args+=(-Xswiftc -F -Xswiftc "$frameworks" -Xlinker "-F$frameworks" -Xlinker -rpath -Xlinker "$frameworks")
fi
swift test "${test_args[@]}"
