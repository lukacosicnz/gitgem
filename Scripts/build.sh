#!/bin/bash
# Builds DerivedData/Gitgem.app.
#
#   Scripts/build.sh            build
#   Scripts/build.sh install    build, copy to /Applications, and open it
#
# Made for this Mac's processor, and signed for this Mac only unless CODE_SIGN_IDENTITY names a certificate from your
# keychain, for example "Developer ID Application". Needs Xcode 27.
set -euo pipefail
cd "$(dirname "$0")/.."

identity=${CODE_SIGN_IDENTITY:--}
products=DerivedData/Build/Products/Release
app=DerivedData/Gitgem.app

echo "Building Gitgem…"
log=DerivedData/build.log
mkdir -p DerivedData
# Spotlight only finds the installed one.
touch DerivedData/.metadata_never_index
if ! xcodebuild -project Gitgem.xcodeproj -scheme Gitgem -configuration Release -derivedDataPath DerivedData \
  -destination 'generic/platform=macOS' ARCHS="$(uname -m)" CODE_SIGN_IDENTITY="$identity" CODE_SIGN_STYLE=Manual build >"$log" 2>&1; then
  grep -E "error:" "$log" || tail -n 30 "$log"
  echo "The build failed. The whole log is in $log." >&2
  exit 1
fi
rm -rf "$app"
ditto "$products/Gitgem.app" "$app"
codesign --verify --strict "$app"
echo "Built $app ($(lipo -archs "$app/Contents/MacOS/Gitgem"))"

if [ "${1:-}" = install ]; then
  target=/Applications/Gitgem.app
  # It finishes what it is doing in a repo before it quits.
  if pkill -xU "$UID" Gitgem; then
    for _ in $(seq 120); do pgrep -xqU "$UID" Gitgem || break; sleep 0.5; done
    if pgrep -xqU "$UID" Gitgem; then echo "Gitgem is still busy. Quit it and try again." >&2; exit 1; fi
  fi
  rm -rf "$target"
  ditto "$app" "$target"
  # Its folder is as old as the first build otherwise, and then macOS goes on showing the icon it had.
  touch "$target"
  # An app gets the variables of the shell that opens it, for example those of an agent's session. From the Dock it gets none.
  env -i HOME="$HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin open "$target"
  echo "Installed $target"
fi
