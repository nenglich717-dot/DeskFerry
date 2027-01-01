#!/bin/bash
# Package a single signed driver. No install scripts, services, receiver,
# signing material or restarts. A human still approves installation in Installer.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
[[ "${1:-}" =~ ^package\.[a-zA-Z0-9]{8}$ ]] || exit 2
src="$PWD/.work/$1/DeskFerryInput.driver"
[[ -d "$src" && ! -L "$src" && -z "$(find "$src" -type l -print)" ]]
/usr/bin/codesign --verify --strict -R='anchor apple generic and identifier "local.deskferry.watchmic.driver"' "$src"
dest="/Library/Audio/Plug-Ins/HAL"
[[ -d "$dest" && ! -L "$dest" && ! -e "$dest/DeskFerryInput.driver" && ! -L "$dest/DeskFerryInput.driver" ]] || {
    echo '目标已存在或系统路径异常，停止打包。'; exit 3; }
out="$(mktemp -d "$PWD/.work/installer.XXXXXXXX")"
root="$out/root"
mkdir "$root"
/usr/bin/ditto --norsrc --noextattr "$src" "$root/DeskFerryInput.driver"
find "$root" -type d -exec chmod 755 {} +
find "$root" -type f -exec chmod 644 {} +
chmod 755 "$root/DeskFerryInput.driver/Contents/MacOS/DeskFerryInput"
/usr/bin/codesign --verify --strict "$root/DeskFerryInput.driver"
/usr/bin/pkgbuild --analyze --root "$root" "$out/components.plist"
/usr/bin/plutil -replace 0.BundleIsRelocatable -bool NO "$out/components.plist"
pkg="$out/DeskFerryInput-1.pkg"
/usr/bin/pkgbuild --root "$root" --component-plist "$out/components.plist" \
    --install-location "$dest" --ownership recommended \
    --identifier local.deskferry.watchmic.input.pkg --version 1 "$pkg"
/usr/sbin/pkgutil --expand-full "$pkg" "$out/expanded"
[[ ! -e "$out/expanded/Scripts" ]]
/usr/bin/diff -rq "$root" "$out/expanded/Payload"
/usr/bin/codesign --verify --strict "$out/expanded/Payload/DeskFerryInput.driver"
/usr/bin/lsbom -pfMUG "$out/expanded/Bom"
/usr/bin/shasum -a 256 "$pkg"
