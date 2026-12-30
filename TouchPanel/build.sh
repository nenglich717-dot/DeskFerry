#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
dir="$PWD/.work/touch-panel"
out="$HOME/Applications/随航触控.app"
bundle=local.suihang.touchtrial
files=(TouchPanel/{Layout,Motion,Login,Input,Surface,Pad,Keyboard,Panel,main}.swift)
mkdir -p "$dir/backup"

verify_panel() {
  [[ -d "$1" && ! -L "$1" ]]
  [[ "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist")" == "$bundle" ]]
  codesign --verify --strict -R="anchor apple generic and identifier \"$bundle\"" "$1"
}

case "${1:-}" in
  test)
    xcrun swiftc -swift-version 5 -DVERIFY -g -o "$dir/verify" "${files[@]}" TouchPanel/Verify.swift
    "$dir/verify" "$dir"
    ;;
  build)
    identity="$(security find-identity -v -p codesigning | awk '/"Apple Development: / {print $2}')"
    if ! [[ "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
      echo "请先核对本机的 Apple Development 证书。未替换已有应用。" >&2
      exit 1
    fi
    mkdir -p "$HOME/Applications"
    staging="$(mktemp -d "$HOME/Applications/.suihang-panel.XXXXXXXX")"
    app="$staging/随航触控.app"
    mkdir -p "$app/Contents/MacOS"
    plutil -lint TouchPanel/Info.plist
    cp TouchPanel/Info.plist "$app/Contents/Info.plist"
    xcrun swiftc -swift-version 5 -O -o "$app/Contents/MacOS/SuihangTouch" "${files[@]}"
    codesign --force --sign "$identity" --timestamp=none --identifier "$bundle" --options runtime "$app"
    verify_panel "$app"
    if [[ -e "$out" || -L "$out" ]]; then
      verify_panel "$out"
      backup="$dir/backup/$(basename "$staging").tar"
      tar -cf "$backup" -C "$HOME/Applications" "随航触控.app"
      tar -tf "$backup" >/dev/null
      mv "$out" "$staging/previous"
    fi
    if ! mv "$app" "$out"; then
      if [[ -d "$staging/previous" ]]; then mv "$staging/previous" "$out"; fi
      exit 1
    fi
    verify_panel "$out"
    if [[ -d "$staging/previous" ]]; then
      # Retain only the verified archive. Launch Services must never find a
      # second, obsolete copy of the panel after an update.
      mkdir "$staging/check"
      tar -xf "$backup" -C "$staging/check"
      verify_panel "$staging/check/随航触控.app"
      diff -qr "$staging/previous" "$staging/check/随航触控.app"
      /usr/bin/trash "$staging/previous" "$staging/check"
    fi
    rmdir "$staging"
    ;;
  install|run)
    verify_panel "$out"
    if [[ "$1" == install ]]; then
      open -g --stdout "$dir/state.log" --stderr "$dir/app.log" "$out" --args --enable-login
    else
      open -g --stdout "$dir/state.log" --stderr "$dir/app.log" "$out"
    fi
    ;;
  *) echo "Usage: ./TouchPanel/build.sh test | build | install | run" >&2; exit 2 ;;
esac
