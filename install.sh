#!/bin/zsh
# Build + install OpenChamber.pock widget for Pock.
# Toolchain: swiftc (CLT only). PockKit import is provided by a compile-time
# shim module (PockKitShim.swift); at runtime the REAL PockKit.framework
# (copied from the installed Dock.pock) is embedded in this bundle.
set -e
cd "$(dirname "$0")"

SRC="$HOME/Library/Application Support/Pock/Widgets/Dock.pock/Contents/Frameworks"
W="$HOME/Library/Application Support/Pock/Widgets"
WIDGET_ID="local.pock.openchamber"
mkdir -p objs build

echo "== 1. compile PockKit shim module (import stub) =="
mkdir -p build/PockKit.framework/Modules/PockKit.swiftmodule
swiftc -swift-version 5 -target x86_64-apple-macos10.15 -module-name PockKit \
  -parse-as-library -emit-module \
  -emit-module-path build/PockKit.framework/Modules/PockKit.swiftmodule/x86_64.swiftmodule \
  PockKitShim.swift || { echo "SHIM MODULE FAILED"; exit 1; }

echo "== 2. compile widget =="
swiftc -swift-version 5 -target x86_64-apple-macos10.15 -module-name OpenChamber -parse-as-library \
  -whole-module-optimization \
  -F build -framework PockKit \
  -emit-object -o objs/NotifyWidget.o \
  Sources/NotifyState.swift Sources/NotifyWidget.swift || { echo "COMPILE FAILED"; exit 1; }

echo "== 3. link bundle binary =="
if swiftc -target x86_64-apple-macos10.15 -o build/OpenChamber objs/NotifyWidget.o \
     "$SRC/PockKit.framework/Versions/A/PockKit" "$SRC/TinyConstraints.framework/Versions/A/TinyConstraints" \
     -Xlinker -bundle -Xlinker -rpath -Xlinker "@executable_path/../Frameworks" 2> build/link.log; then
  grep -vE "auto-linked" build/link.log | head -5 || true
else
  head -20 build/link.log
  echo "LINK FAILED"; exit 1
fi
otool -h build/OpenChamber | grep -q "        8  " || { echo "filetype check failed"; exit 1; }
otool -L build/OpenChamber | grep -E "PockKit|TinyConstraints|swift" | head -8

echo "== 4. build parser test =="
swiftc -swift-version 5 -target x86_64-apple-macos10.15 -o build/parsertest \
  Sources/NotifyState.swift Tests/main.swift || { echo "TEST BUILD FAILED"; exit 1; }

echo "== 5. package OpenChamber.pock =="
rm -rf build/OpenChamber.pock
mkdir -p build/OpenChamber.pock/Contents/MacOS build/OpenChamber.pock/Contents/Resources
cat > build/OpenChamber.pock/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleExecutable</key><string>OpenChamber</string>
	<key>CFBundleIdentifier</key><string>local.pock.openchamber</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>OpenChamber</string>
	<key>CFBundlePackageType</key><string>BNDL</string>
	<key>CFBundleShortVersionString</key><string>1.0.0</string>
	<key>CFBundleSupportedPlatforms</key>
	<array><string>MacOSX</string></array>
	<key>CFBundleVersion</key><string>BUILD_DATE_PLACEHOLDER</string>
	<key>LSMinimumSystemVersion</key><string>10.15</string>
	<key>NSPrincipalClass</key><string>OpenChamber.NotifyWidget</string>
	<key>PKWidgetAuthor</key><string>aaateh</string>
</dict>
</plist>
PLIST
plutil -replace CFBundleVersion -string "$(date +%Y.%m.%d)" build/OpenChamber.pock/Contents/Info.plist
cp build/OpenChamber build/OpenChamber.pock/Contents/MacOS/OpenChamber
cp Resources/*.png build/OpenChamber.pock/Contents/Resources/
cp -R "$SRC/PockKit.framework" build/OpenChamber.pock/Contents/Frameworks/
cp -R "$SRC/TinyConstraints.framework" build/OpenChamber.pock/Contents/Frameworks/
codesign --force --deep -s - build/OpenChamber.pock >/dev/null 2>&1
echo "signed: $(codesign -dv build/OpenChamber.pock 2>&1 | grep -m1 Identifier)"

echo "== 6. stop Pock, reorder widgets (OpenChamber left of Status) =="
if [ "${NO_RESTART:-0}" = "1" ]; then
  echo "NO_RESTART: skipping Pock restart and defaults reorder (order already set)"
else
pkill -x Pock 2>/dev/null || true
sleep 2
python3 - "$WIDGET_ID" <<'PY'
import plistlib, subprocess, sys, tempfile, os
widget_id = sys.argv[1]
raw = subprocess.run(["defaults", "export", "com.pigigaldi.pock", "-"],
                     capture_output=True).stdout
d = plistlib.loads(raw)
key = "NSTouchBarConfig: PockTouchBarController"
cfg = d.setdefault(key, {})
items = cfg.setdefault("CurrentItems", [])
changed = False
if widget_id not in items:
    if "com.pigigaldi.pock.Status" in items:
        items.insert(items.index("com.pigigaldi.pock.Status"), widget_id)
    else:
        items.append(widget_id)
    changed = True
cfg["CurrentItems"] = items
print("order now:", items)
if changed:
    fd, tmp = tempfile.mkstemp(suffix=".plist")
    os.close(fd)
    with open(tmp, "wb") as f:
        plistlib.dump(d, f)
    subprocess.run(["defaults", "import", "com.pigigaldi.pock", tmp], check=True)
    os.unlink(tmp)
    print("defaults updated")
else:
    print("already in order, no changes")
PY
fi

echo "== 7. install widget =="
rm -rf "$W/OpenChamber.pock"
cp -R build/OpenChamber.pock "$W/OpenChamber.pock"
echo "installed: $W/OpenChamber.pock"

echo "== 8. start Pock =="
if [ "${NO_RESTART:-0}" = "1" ]; then
  echo "NO_RESTART: Pock will be restarted once by the caller"
else
open -a Pock
sleep 6
pgrep -lx Pock && echo "POCK RUNNING" || echo "WARNING: Pock is not running (check manually: open -a Pock)"
fi
