#!/bin/bash
# Generate and validate the login job on stdout. Never load/stop a service here.
set -euo pipefail
umask 077
label=local.deskferry.mic.receiver
dir="$HOME/Applications/屏渡麦克风"
app="$dir/屏渡麦克风（声卡版）.app"
bin="$app/Contents/MacOS/DeskFerryMic"
[[ -x "$bin" && -O "$bin" && ! -L "$app" && ! -L "$dir" ]]
[[ -O "$dir/identity/sender.x963" && ! -L "$dir/identity/sender.x963" &&
   "$(stat -f %Lp "$dir/identity/sender.x963")" == 600 ]]
codesign --verify --strict -R='anchor apple generic and identifier "local.deskferry.mic.receiver"' "$app"
[[ "$(plutil -extract LSUIElement raw -o - "$app/Contents/Info.plist")" == true ]]
p="$(mktemp "${TMPDIR:-/tmp}/deskferry-login.XXXXXXXX")"
trap 'rm -f "$p"' EXIT
plutil -create xml1 "$p"
plutil -insert Label -string "$label" "$p"
plutil -insert AssociatedBundleIdentifiers -string "$label" "$p"
plutil -insert ProgramArguments -xml '<array/>' "$p"
plutil -insert ProgramArguments.0 -string "$bin" "$p"
plutil -insert ProgramArguments.1 -string '--standby' "$p"
plutil -insert LimitLoadToSessionType -string Aqua "$p"
plutil -insert RunAtLoad -bool true "$p"
plutil -insert KeepAlive -xml '<dict><key>SuccessfulExit</key><false/></dict>' "$p"
plutil -insert ThrottleInterval -integer 30 "$p"
plutil -lint -s "$p"
cat "$p"
