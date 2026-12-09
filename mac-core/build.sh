#!/bin/bash
# Сборка и установка ZB10S-Mac-Core.app (одно приложение + один LaunchAgent).
set -e
cd "$(dirname "$0")"
OUT=$(mktemp -d)/zb10s-core
swiftc -O -o "$OUT" zb10s-core.swift -framework AppKit -framework IOKit -framework SystemConfiguration
APP=/Applications/ZB10S-Mac-Core.app
launchctl bootout gui/$(id -u)/local.zb10s.core 2>/dev/null || true
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
cp "$OUT" "$APP/Contents/MacOS/zb10s-core"
codesign --force --sign "ZB10S Local Dev" --identifier local.zb10s.core "$APP"
cp local.zb10s.core.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.zb10s.core.plist
echo OK
