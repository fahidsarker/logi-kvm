#!/bin/bash
# Installs LogiKVM for the current user and starts it at login. Run on both Macs.
# Usage: ./install.sh            Options+ sends the shortcut F19 or Ctrl+Option+Cmd+K (recommended)
#        ./install.sh square     read a button directly: square, gesture, back or forward
#        ./install.sh square --test gesture   switch with square, only log gesture clicks
#        ./install.sh --uninstall
set -euo pipefail
cd "$(dirname "$0")"

LABEL=local.logi-kvm
APP="$HOME/Applications/LogiKVM.app"
BUILT=dist/LogiKVM.app
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/logi-kvm.log"
DOMAIN="gui/$(id -u)"

# The visuals are a separate app that only reads the log. It needs no permission,
# and changing it never affects the switching app's permission.
VLABEL=local.logi-kvm.visuals
VAPP="$HOME/Applications/logi-kvm-visuals.app"
VOLD="$HOME/Applications/LogiKVM Visuals.app"   # name used by earlier versions
VBUILT="dist/logi-kvm-visuals.app"
VPLIST="$HOME/Library/LaunchAgents/$VLABEL.plist"

stop() {
  launchctl bootout "$DOMAIN/$1" 2>/dev/null || true
  for _ in $(seq 20); do launchctl print "$DOMAIN/$1" >/dev/null 2>&1 || return 0; sleep 0.25; done
}

if [[ "${1:-}" == "--uninstall" ]]; then
  stop "$LABEL"; stop "$VLABEL"
  rm -rf "$APP" "$PLIST" "$VAPP" "$VOLD" "$VPLIST"
  defaults delete "$VLABEL" >/dev/null 2>&1 || true
  tccutil reset ListenEvent "$LABEL" >/dev/null 2>&1 || true
  echo "LogiKVM removed."
  exit 0
fi

valid() { case "$1" in shortcut|square|gesture|back|forward) ;; *) echo "Button must be shortcut, square, gesture, back or forward"; exit 1;; esac; }
BUTTON="${1:-shortcut}"; valid "$BUTTON"
WATCH=""
if [[ "${2:-}" == "--test" ]]; then
  valid "${3:-}"
  WATCH="<string>--watch</string><string>$3</string>"
fi

# Build for Apple silicon and Intel. If dist/ already has the app, only rebuild when the source is newer.
if [[ ! -x $BUILT/Contents/MacOS/LogiKVM || -n "$(find Sources -newer $BUILT/Contents/MacOS/LogiKVM -name '*.swift')" ]]; then
  xcode-select -p >/dev/null 2>&1 || { echo "Building needs Apple's tools. Run: xcode-select --install"; exit 1; }
  echo "Building..."
  rm -rf $BUILT build; mkdir -p build $BUILT/Contents/MacOS
  for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -target $arch-apple-macosx12.0 Sources/*.swift -o build/$arch
  done
  lipo -create build/arm64 build/x86_64 -output $BUILT/Contents/MacOS/LogiKVM
  rm -rf build
  cat > $BUILT/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>LogiKVM</string>
  <key>CFBundleExecutable</key><string>LogiKVM</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PL
  codesign --force --sign - $BUILT
fi

if [[ ! -x "$VBUILT/Contents/MacOS/logi-kvm-visuals" || -n "$(find Visuals -newer "$VBUILT/Contents/MacOS/logi-kvm-visuals" -name '*.swift')" ]]; then
  xcode-select -p >/dev/null 2>&1 || { echo "Building needs Apple's tools. Run: xcode-select --install"; exit 1; }
  echo "Building visuals..."
  rm -rf "$VBUILT" build-visuals; mkdir -p build-visuals "$VBUILT/Contents/MacOS"
  swiftc -O -swift-version 5 -target arm64-apple-macosx12.0 Visuals/*.swift -o build-visuals/arm64 & arm=$!
  swiftc -O -swift-version 5 -target x86_64-apple-macosx12.0 Visuals/*.swift -o build-visuals/x86_64 & intel=$!
  wait $arm; wait $intel
  lipo -create build-visuals/arm64 build-visuals/x86_64 -output "$VBUILT/Contents/MacOS/logi-kvm-visuals"
  rm -rf build-visuals
  cat > "$VBUILT/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$VLABEL</string>
  <key>CFBundleName</key><string>logi-kvm-visuals</string>
  <key>CFBundleExecutable</key><string>logi-kvm-visuals</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PL
  codesign --force --sign - "$VBUILT"
fi

stop "$LABEL"; stop "$VLABEL"
# macOS ties the permission to the exact build, so clear the old grant when the build changes.
if [[ -d "$APP" ]] && ! cmp -s "$APP/Contents/MacOS/LogiKVM" "$BUILT/Contents/MacOS/LogiKVM"; then
  tccutil reset ListenEvent "$LABEL" >/dev/null 2>&1 || true
fi
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
rm -rf "$APP"; cp -R $BUILT "$APP"
# If this folder was AirDropped or downloaded, macOS marks the app as quarantined and won't start it.
xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true

cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>
    <string>$APP/Contents/MacOS/LogiKVM</string><string>--button</string><string>$BUTTON</string>$WATCH
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict></plist>
PL
launchctl bootstrap "$DOMAIN" "$PLIST"

rm -rf "$VAPP" "$VOLD"; cp -R "$VBUILT" "$VAPP"
xattr -dr com.apple.quarantine "$VAPP" 2>/dev/null || true
cat > "$VPLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$VLABEL</string>
  <key>ProgramArguments</key><array><string>$VAPP/Contents/MacOS/logi-kvm-visuals</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict></plist>
PL
launchctl bootstrap "$DOMAIN" "$VPLIST"

cat <<MSG
Installed (trigger: $BUTTON).
1. Turn on LogiKVM in System Settings > Privacy & Security > Input Monitoring.
2. In Logi Options+, set the mouse button to the keyboard shortcut Ctrl+Option+Cmd+K.
   (If you installed with a button name instead, set that button to do nothing.)
Check it with: ./logi-kvm status
MSG

# A running app doesn't notice a newly granted permission, so restart it once that's done.
sleep 2
if [[ -t 0 ]] && tail -1 "$LOG" | grep -q "Waiting for permission"; then
  read -r -p "Press Return after turning on LogiKVM in Input Monitoring... " _
  launchctl kickstart -k "$DOMAIN/$LABEL"
  sleep 5
  ./logi-kvm status || echo "Still no permission. Check the setting, then run ./install.sh again."
fi
