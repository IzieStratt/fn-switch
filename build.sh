#!/bin/sh
# Builds FnSwitch.app. `./build.sh install` also copies it to ~/Applications and starts it.
set -eu
cd "$(dirname "$0")"

app=build/FnSwitch.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
version=$(sed -n 's/^let version = "\(.*\)"$/\1/p' Sources/main.swift)
swiftc -O -module-cache-path build/module-cache Sources/main.swift -o "$app/Contents/MacOS/FnSwitch"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>top.izie.fnswitch</string>
    <key>CFBundleName</key><string>FnSwitch</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleExecutable</key><string>FnSwitch</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"

if [ "${1:-}" = install ]; then
    if launchctl list | grep -q sh.brew.fn-switch; then
        echo "The Homebrew copy is running. Stop it first: brew services stop fn-switch"
        exit 1
    fi
    pkill -x FnSwitch || true
    while pgrep -x FnSwitch >/dev/null; do sleep 0.2; done
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/FnSwitch.app"
    cp -R "$app" "$HOME/Applications/"
    open "$HOME/Applications/FnSwitch.app"
fi
