#!/bin/sh
set -eu
cd "$(dirname "$0")"
app=DeskTidy.app/Contents
mkdir -p "$app/MacOS"
swiftc Sources/*.swift -o "$app/MacOS/DeskTidy"
mkdir -p "$app/Resources/Samples"
cp Assets/DeskTidy.icns "$app/Resources/"
cp Samples/* "$app/Resources/Samples/"
cp Info.plist "$app/Info.plist"
codesign --force --sign - DeskTidy.app
