#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out="$PWD/.work"
[[ ! -L "$out" ]]
mkdir -p "$out"
case "${1:-test}" in
    test)
        xcrun swiftc -parse-as-library -warnings-as-errors -swift-version 5 Shared/Wire.swift Tests/StreamTests.swift -o "$out/test-stream"
        "$out/test-stream"
        xcrun swiftc -parse-as-library -warnings-as-errors -swift-version 5 Shared/{Wire,BLEVoice}.swift Mac/MicSession.swift Tests/LocalFlow.swift -o "$out/test-local"
        "$out/test-local"
        xcrun swiftc -parse-as-library -warnings-as-errors -swift-version 5 Shared/BLEVoice.swift Tests/BLEVoiceTests.swift -o "$out/test-voice"
        "$out/test-voice"
        xcrun swiftc -parse-as-library -warnings-as-errors -swift-version 5 Shared/*.swift Mac/MicSession.swift Watch/WatchLink.swift Tests/BLEFlow.swift -o "$out/test-ble"
        "$out/test-ble"
        xcrun swiftc -D RADIO_TEST -parse-as-library -warnings-as-errors -swift-version 5 Shared/Wire.swift Shared/BLEWire.swift Watch/BluetoothLink.swift Tests/RadioRecoveryTests.swift -o "$out/test-radio"
        "$out/test-radio"
        xcrun swiftc -D PULL_RECEIVER_TEST -parse-as-library -warnings-as-errors -swift-version 5 Shared/Wire.swift Shared/BLEWire.swift Mac/BluetoothReceiver.swift Tests/PullReceiverTests.swift -o "$out/test-pull-receiver"
        "$out/test-pull-receiver"
        xcrun --sdk watchos swiftc -target arm64_32-apple-watchos10.0 -sdk "$(xcrun --sdk watchos --show-sdk-path)" -swift-version 5 -parse-as-library -warnings-as-errors -typecheck Shared/*.swift Watch/*.swift
        ;;
    watch)
        xcodebuild -project WatchMic.xcodeproj -scheme WatchMic -configuration Release -sdk watchos \
          -destination 'generic/platform=watchOS' -derivedDataPath "$out/watchDerived" CODE_SIGNING_ALLOWED=NO build
        ;;
    *) echo "Usage: script/build_and_run.sh [test|watch]" >&2; exit 2 ;;
esac
