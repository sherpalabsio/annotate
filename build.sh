#!/bin/zsh
set -e
cd "${0:A:h}"
app=~/Applications/Annotate.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
swiftc -O main.swift -o "$app/Contents/MacOS/Annotate"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Annotate</string>
  <key>CFBundleIdentifier</key><string>local.annotate</string>
  <key>CFBundleExecutable</key><string>Annotate</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Annotate asks Finder which image is selected.</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>local.annotate</string>
      <key>CFBundleURLSchemes</key><array><string>annotate</string></array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Image</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.image</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST
ext="$app/Contents/PlugIns/AnnotateAction.appex"
mkdir -p "$ext/Contents/MacOS"
swiftc -O -application-extension -parse-as-library -module-name AnnotateAction action/Action.swift \
  -Xlinker -e -Xlinker _NSExtensionMain -o "$ext/Contents/MacOS/AnnotateAction"
cp action/Info.plist "$ext/Contents/Info.plist"
mkdir -p "$ext/Contents/Resources"
swift action/icon.swift "$ext/Contents/Resources" action/icon.svg
codesign --force --sign - --entitlements action/entitlements.plist "$ext"
codesign --force --sign - "$app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"
pluginkit -a "$ext"
sleep 1
pluginkit -a "$ext"
pluginkit -e use -i local.annotate.action

/System/Library/CoreServices/pbs -update
