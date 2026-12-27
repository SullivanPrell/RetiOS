#!/usr/bin/env bash
#===----------------------------------------------------------------------===#
# Copyright (c) 2026 RetiOS contributors.
#
# Licensed under the Reticulum License. See LICENSE in the repository root for
# the full license text, and NOTICE for attribution of the upstream project
# this file is derived from.
#
# SPDX-License-Identifier: LicenseRef-Reticulum
#===----------------------------------------------------------------------===#

#
# Capture a screenshot of each macOS screen, for reviewing how the Mac build
# actually looks.
#
# XCUITest needs an Accessibility grant and has to activate the app, which fails whenever
# another app holds focus. This script opens the app on the screen it wants (`-startTab`,
# DEBUG only) and captures the window by its ID, so it works in the background and needs only
# the Screen Recording permission.
#
# Launch arguments reach top-level screens, an open conversation or room, the Settings panes,
# and the logs window. For anything deeper, drive the app from Xcode.
#
# Every launch uses `-stackOffline YES`, so no interface is ever registered and
# nothing touches the network or the radios.
#
# Usage:  scripts/mac-screens.sh [output-dir [screen...]]
#         (default: /tmp/retios-mac, every screen)
set -euo pipefail

cd "$(dirname "$0")/.."

OUT="${1:-/tmp/retios-mac}"
DD=".dd-mac"
APP="$DD/Build/Products/Debug/RetiOS.app"
BIN="$APP/Contents/MacOS/RetiOS"
# Screen names, each with the launch arguments that open it in launch_args.
# The Micron page editor is iOS only, so there's no `nomadNet:pages`.
SCREENS=(messages messages-open calls nomadNet rrc rrc-room interfaces tools tools-lookup
  identity settings-general settings-propagation settings-background settings-stamps logs)
[ $# -gt 1 ] && SCREENS=("${@:2}")

launch_args() {
  case "$1" in
    # The hash is DemoData.peerAHash.
    messages-open) echo "-startTab messages -openConversation 0d0d0d00000000000000000000000000" ;;
    rrc-room) echo "-startTab rrc -openRoom general" ;;
    tools-lookup) echo "-startTab tools -startSection lookup" ;;
    settings-*) echo "-openWindow settings -settingsPane ${1#settings-}" ;;
    logs) echo "-openWindow logs" ;;
    *) echo "-startTab $1" ;;
  esac
}

step() { printf '\n\033[1;36m▸ %s\033[0m\n' "$1"; }

step "build (macOS, ad-hoc signed)"
# The entitlements are dropped for this local run; they only gate Yggdrasil,
# which a screenshot tour never touches.
xcodebuild build \
  -project RetiOS.xcodeproj -scheme RetiOS \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DD" \
  -skipPackagePluginValidation \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
  CODE_SIGN_ENTITLEMENTS= PROVISIONING_PROFILE_SPECIFIER= \
  > /tmp/retios-mac-build.log 2>&1 \
  || { echo "build failed — see /tmp/retios-mac-build.log"; exit 1; }

mkdir -p "$OUT"

# Finds the window by process, because a developer may have another RetiOS running from Xcode.
window_id() {
  python3 - "$1" <<'PY'
import sys, Quartz
want_pid = int(sys.argv[1])
opts = Quartz.kCGWindowListOptionAll | Quartz.kCGWindowListExcludeDesktopElements
for w in Quartz.CGWindowListCopyWindowInfo(opts, Quartz.kCGNullWindowID):
    if w.get('kCGWindowOwnerPID') == want_pid and w.get('kCGWindowIsOnscreen'):
        print(w.get('kCGWindowNumber'))
        sys.exit(0)
sys.exit(1)
PY
}

for screen in "${SCREENS[@]}"; do
  step "capture $screen"
  "$BIN" -ApplePersistenceIgnoreState YES -hasCompletedOnboarding YES -stackOffline YES -seedDemoData YES \
    $(launch_args "$screen") >/dev/null 2>&1 &
  pid=$!

  # Wait for the window rather than sleeping a fixed amount: the first frame
  # can lag behind process start.
  wid=""
  for _ in $(seq 1 40); do
    if wid=$(window_id "$pid" 2>/dev/null); then break; fi
    sleep 0.5
  done

  if [ -n "$wid" ]; then
    # Let the screen settle. The stack finishes coming up shortly after the
    # first frame, so a shorter wait catches every screen mid-"Starting…".
    sleep 4
    wid=$(window_id "$pid")      # re-resolve: SwiftUI can replace the window
    if screencapture -x -o -l "$wid" "$OUT/$screen.png"; then
      echo "  → $OUT/$screen.png"
    else
      echo "  ✗ couldn't capture '$screen' (is the display locked or asleep?)"
    fi
  else
    echo "  ✗ no window appeared for '$screen'"
  fi

  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
done

printf '\n\033[1;32m✓ screens in %s\033[0m\n' "$OUT"
