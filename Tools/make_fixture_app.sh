#!/bin/zsh
# make_fixture_app.sh <dir> <name> <bundle-id>
# Builds a minimal launchable app that activates, then quits after a second.
set -e
DIR=$1; NAME=$2; ID=$3
APP="$DIR/$NAME.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>fixture</string>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
SRC=$(mktemp -d)/main.swift
cat > "$SRC" <<'SWIFT'
import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.regular)
DispatchQueue.main.async { app.activate() }
DispatchQueue.main.asyncAfter(deadline: .now() + 1) { app.terminate(nil) }
app.run()
SWIFT
swiftc -O "$SRC" -o "$APP/Contents/MacOS/fixture"
