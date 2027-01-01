#!/bin/bash
# Even "package" only runs the isolated hosts. Never starts a live receiver,
# installs a driver, changes default inputs, or restarts an audio service.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mode="${1:-test}"
case "$mode" in
    test) signing="-" ;;
    package)
        signing="$(security find-identity -v -p codesigning | awk '/"Apple Development: /{print $2}')"
        [[ "$signing" =~ ^[[:xdigit:]]{40}$ ]] || { echo "需要唯一的本地 Apple Development 签名身份"; exit 1; } ;;
    *) echo "Usage: script/build_and_run.sh [test|package]"; exit 2 ;;
esac
[[ ! -L .work ]]
mkdir -p .work
out="$(mktemp -d "$PWD/.work/$mode.XXXXXXXX")"
driver="$out/DeskFerryInput.driver"
app="$out/屏渡麦克风（声卡版）.app"
mkdir -p "$driver/Contents/MacOS" "$app/Contents/"{MacOS,Resources} "$out/identity"
# New isolated signing key for each test. A repeatable local key for packaging.
keydir="$out/identity"
if [[ "$mode" == package ]]; then
    keydir="$PWD/.work/identity"
    [[ ! -L "$keydir" ]]
    mkdir -p "$keydir"
    [[ "$(stat -f %Lp "$keydir")" == 700 && -O "$keydir" ]]
fi
xcrun swift script/LocalKey.swift "$keydir"
if [[ "$mode" == package ]]; then cp "$keydir/sender.x963" "$out/identity/"; fi
export DF_TEST_KEY="$out/identity/sender.x963"
cc=(-std=c11 -arch arm64 -mmacosx-version-min=14.4 -O2 -Wall -Wextra -Werror)
swift=(-target arm64-apple-macos14.4 -parse-as-library -swift-version 5 -warnings-as-errors -D DESKFERRY_HAL)
libs=(-framework CoreAudio -framework CoreFoundation -framework Security)
plutil -lint Driver/Info.plist
cp Driver/Info.plist "$driver/Contents/"
xcrun clang "${cc[@]}" -I"$keydir" -fvisibility=hidden -bundle Driver/{Plugin,Transport}.c \
    "${libs[@]}" -o "$driver/Contents/MacOS/DeskFerryInput"
codesign --force --sign "$signing" --timestamp=none --options runtime "$driver"
codesign --verify --strict -R='identifier "local.deskferry.watchmic.driver"' "$driver"

# Run against the signed .driver, in a test process without a real HAL host.
xcrun clang "${cc[@]}" Tests/Host.c "${libs[@]}" -o "$out/host"
"$out/host" "$driver"
xcrun swiftc "${swift[@]}" Receiver/InputSwitch.swift Tests/SwitchTests.swift -o "$out/switch"
"$out/switch"
xcrun clang "${cc[@]}" -DDF_BRIDGE_TEST -Dmain=TestSuiteMain -c Tests/Host.c -o "$out/Host.o"
xcrun swiftc "${swift[@]}" -import-objc-header Tests/ProcessHost.h ../Shared/*.swift \
    ../Watch/WatchLink.swift ../Mac/MicSession.swift Receiver/*.swift Tests/DriverFlow.swift \
    "$out/Host.o" -o "$out/flow"
"$out/flow" "$driver" "$DF_TEST_KEY"
unset DF_TEST_KEY
xcrun swiftc "${swift[@]}" ../Shared/*.swift ../Mac/MicSession.swift Tests/DeadlineTests.swift -o "$out/deadlines"
"$out/deadlines"

# The menu-bar receiver has only the independent input driver path.
plutil -lint ../Mac/Info.plist
cp ../Mac/Info.plist "$app/Contents/Info.plist"
xcrun swiftc "${swift[@]}" -O ../Shared/*.swift ../Mac/{ReceiverApp,MicSession,BluetoothReceiver}.swift \
    Receiver/*.swift MenuBar/*.swift -o "$app/Contents/MacOS/DeskFerryMic"
mkdir "$out/Mic.iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" ../Watch/Assets.xcassets/AppIcon.appiconset/AppIcon.png \
        --out "$out/Mic.iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((2*size))" "$((2*size))" ../Watch/Assets.xcassets/AppIcon.appiconset/AppIcon.png \
        --out "$out/Mic.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns -o "$app/Contents/Resources/Mic.icns" "$out/Mic.iconset"
codesign --force --sign "$signing" --options runtime --timestamp=none "$app"
codesign --verify --strict -R='identifier "local.deskferry.mic.receiver"' "$app"
if nm -u "$app/Contents/MacOS/DeskFerryMic" | grep -E 'AudioHardwareCreateProcessTap|AVAudioEngine|AudioHardwareCreateAggregateDevice'; then
    echo "Unexpected speaker/tap path" >&2; exit 1
fi
if nm -u "$driver/Contents/MacOS/DeskFerryInput" | grep -E 'AudioObject(Get|Set)|AudioHardwareCreate|AVAudioEngine'; then
    echo "Unexpected HAL client dependency" >&2; exit 1
fi
echo "Verified local $mode. No device or receiver activated."
echo "$out"
