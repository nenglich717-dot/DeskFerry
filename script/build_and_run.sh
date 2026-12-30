#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift build --configuration release --product Suihang
app="$(swift build --configuration release --show-bin-path)/Suihang"
codesign --verify --strict "$app"
case "${1:-run}" in
    run|--verify) "$app" probe ;;
    --debug) lldb -- "$app" probe ;;
    *) echo "build_and_run.sh [--verify|--debug]" >&2; exit 2 ;;
esac
