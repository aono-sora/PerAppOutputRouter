#!/bin/zsh
set -e
cd "$(dirname "$0")"
APP=PerAppOutputRouter.app
TMP=$(mktemp -d)
rm -rf $APP; mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos14.4 -o $TMP/PerAppOutputRouter-$arch Sources/*.swift
done
lipo -create $TMP/PerAppOutputRouter-arm64 $TMP/PerAppOutputRouter-x86_64 -output $APP/Contents/MacOS/PerAppOutputRouter
rm -rf $TMP
cp Info.plist $APP/Contents/Info.plist
cp Resources/AppIcon.icns $APP/Contents/Resources/AppIcon.icns
codesign --force --sign - --identifier local.PerAppOutputRouter $APP
echo built $APP
