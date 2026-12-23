#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="build/屏幕切换.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/App.iconset
swift Icon.swift
iconutil -c icns build/App.iconset -o "$app/Contents/Resources/ScreenSwitch.icns"
cp Info.plist "$app/Contents/"
swiftc -O -target "$(uname -m)-apple-macos13.0" Displays.swift Hardware.swift Updater.swift ScreenSwitch.swift -o "$app/Contents/MacOS/ScreenSwitch"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
