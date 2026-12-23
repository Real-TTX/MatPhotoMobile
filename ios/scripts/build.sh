#!/bin/bash
# Runs on the Mac (in ios/ of MatPhotoMobile): generates the Xcode project and builds, tests or starts MatPhoto in the simulator.
# MATKIT_LOCAL=1 builds with the checkout ../../MatKit (the folder beside this repository) instead of MatKit's tag (project.yml).
#   scripts/build.sh build         builds the app for the simulator
#   scripts/build.sh test          unit tests of the app in the simulator (TEST_ONLY="<Class>[/<test>] …": only these)
#   scripts/build.sh run           builds, installs and starts the app in the simulator (the window of Simulator.app opens)
#   scripts/build.sh screenshots   the UI tests walking through every screen; PNGs in build/screenshots
#                                  (MatPhoto: MATPHOTO_SERVER + MATPHOTO_TOKEN for the walk through a real MatPhoto; MatDo: MATDO_DEMO=1, MATDO_SERVER, MATDO_TOKEN;
#                                  SCREENSHOT_ONLY="<test> …" runs only these tests of ScreenshotTests, SCREENSHOT_CLASS=<class> another class of the UI tests)
#   scripts/build.sh archive       the app as it ships: an unsigned Release archive and a look at it (scripts/testflight.sh)
#   scripts/build.sh testflight    the same signed and uploaded to TestFlight (docs/RELEASE.md)
# SIM_UDID picks a simulator; else build and run take the newest iPhone Pro (the one a person tries the app on), test and
# screenshots the newest iPhone Pro Max – and shut it down again when they booted it (SIM_KEEP=1 keeps it running).
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

app=MatPhoto
bundle=info.schmoldt.matphoto
prefix=MATPHOTO_
icon_source="ThixPhoto's branding/png/thixphoto-ios-1024.png (the mark of the photo family)"

command -v xcodegen >/dev/null || { echo "xcodegen is missing: brew install xcodegen (or its release in ~/bin)" >&2; exit 1; }

[ -f "Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png" ] || { echo "the icon of $app is missing: $icon_source" >&2; exit 1; }

# XcodeGen reads MATKIT_LOCAL (include matkit-local.yml): empty is off
export MATKIT_LOCAL=${MATKIT_LOCAL:-false}
if [ "$MATKIT_LOCAL" != false ]; then
  [ -f ../../MatKit/Package.swift ] || { echo "MATKIT_LOCAL: no MatKit in ../../MatKit" >&2; exit 1; }
  MATKIT_LOCAL=true
fi
xcodegen generate --quiet

# simulator <kind>: "Pro" or "Pro Max"
simulator() {
  if [ -n "${SIM_UDID:-}" ]; then echo "$SIM_UDID"; return; fi
  # the newest runtime lists last – twice under one name when two builds of it are installed (the first "iOS 27.2" had only
  # the iPhone Duo), so every section of that name counts; its first iPhone <n> <kind>, else its first iPhone
  local kind="$1" list runtime devices line
  list=$(xcrun simctl list devices available)
  runtime=$(echo "$list" | grep -E '^-- iOS [0-9.]+ --$' | tail -1)
  devices=$(echo "$list" | awk -v rt="$runtime" '/^-- /{on=($0==rt); next} on && /^ +iPhone/')
  line=$(echo "$devices" | grep -E "iPhone [0-9]+ $kind \\(" | head -1)
  [ -n "$line" ] || line=$(echo "$devices" | head -1)
  echo "$line" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/'
}

# a simulator booted for a test run is shut down at the end, also when the run fails; one that already ran stays
shut_down_after() {
  if [ -z "${SIM_KEEP:-}" ] && ! xcrun simctl list devices | grep -qF "($1) (Booted)"; then
    trap "xcrun simctl shutdown $1 2>/dev/null || true" EXIT
  fi
}

pretty() {
  if command -v xcbeautify >/dev/null; then xcbeautify --quiet; else grep -E 'error:|\.swift:[0-9]+:[0-9]+: warning: |\*\* .* \*\*|Test Case .* (passed|failed)|Executed [0-9]+ test' || true; fi
}

xcode() {
  set -o pipefail
  local status=0
  xcodebuild -project $app.xcodeproj -derivedDataPath build/dd "$@" 2>&1 | tee build/xcodebuild.log | pretty || status=$?
  # no error and no failed test in it: a simulator that did not start, a package that could not be loaded … – the end of the log says it
  if [ $status != 0 ] && ! grep -qE 'error:|Test Case .* failed' build/xcodebuild.log; then
    echo "-- the end of build/xcodebuild.log:"
    tail -n 40 build/xcodebuild.log | cut -c1-400
  fi
  return $status
}

# A failed assertion reads the object files of the app for its stack. On the second disk (/Volumes/…) macOS asks on the screen whether the app may – over SSH
# nobody answers, and the test stands still instead of failing. Without debug symbols there is nothing to read; the line of the assertion is there all the same.
quiet_symbols=()
case "$PWD" in /Volumes/*) quiet_symbols=(GCC_GENERATE_DEBUGGING_SYMBOLS=NO) ;; esac

mkdir -p build
case "${1:-test}" in
  build)
    udid=$(simulator Pro)
    # without a simulator (none installed yet) it still compiles for the platform
    if [ -n "$udid" ]; then dest="id=$udid"; else dest="generic/platform=iOS Simulator"; fi
    xcode -scheme "$app" -destination "$dest" build
    ;;
  test)
    udid=$(simulator "Pro Max")
    shut_down_after "$udid"
    # the test servers of the app go to its unit tests too (MatDo: LiveMatDoTests)
    for name in $(compgen -v | grep -E "^$prefix"); do
      export "TEST_RUNNER_$name=${!name}"
    done
    only=""
    for one in ${TEST_ONLY:-}; do
      only="$only -only-testing:${app}Tests/$one"
    done
    xcode -scheme "$app" -destination "id=$udid" $only -collect-test-diagnostics never ${quiet_symbols[@]+"${quiet_symbols[@]}"} test
    ;;
  run)
    udid=$(simulator Pro)
    xcode -scheme "$app" -destination "id=$udid" build
    xcrun simctl boot "$udid" 2>/dev/null || true
    # Xcode 27 has no Simulator.app any more: DeviceHub (Xcode.app/Contents/Applications) shows devices and simulators
    sim_app="$(xcode-select -p)/Applications/Simulator.app"
    [ -d "$sim_app" ] || sim_app="$(xcode-select -p)/../Applications/DeviceHub.app"
    open "$sim_app" --args -CurrentDeviceUDID "$udid" \
      || echo "Simulator.app did not open (is someone signed in on the Mac?); the app runs in the simulator all the same" >&2
    xcrun simctl install "$udid" "build/dd/Build/Products/Debug-iphonesimulator/$app.app"
    # every MATPHOTO_* goes to the app (SIMCTL_CHILD_), kept there (<prefix>KEEP=1): it stays connected when started from the home screen
    for name in $(compgen -v | grep -E "^$prefix"); do
      export "SIMCTL_CHILD_$name=${!name}"
    done
    export "SIMCTL_CHILD_${prefix}KEEP=1"
    # LAUNCH_ARGS: e.g. "-SimulateBackground refresh" (a background task right after the start)
    # shellcheck disable=SC2086
    xcrun simctl launch --terminate-running-process "$udid" "$bundle" ${LAUNCH_ARGS:-}
    echo "running on $udid"
    ;;
  screenshots)
    udid=$(simulator "Pro Max")
    shut_down_after "$udid"
    rm -rf build/screenshots build/screenshots.xcresult
    mkdir -p build/screenshots
    xcrun simctl boot "$udid" 2>/dev/null || true
    # MatPhoto: the backup screen as it looks once the photos are allowed (not the question of the system)
    xcrun simctl privacy "$udid" grant photos "$bundle" 2>/dev/null || true
    # every MATPHOTO_* goes to the tests (TEST_RUNNER_), which hand it to the app; every SCREENSHOT_* too
    for name in $(compgen -v | grep -E "^($prefix|SCREENSHOT_)"); do
      export "TEST_RUNNER_$name=${!name}"
    done
    # SCREENSHOT_CLASS: another class of the UI tests (MatDo: ParityScreenshotTests), alone or with SCREENSHOT_ONLY
    only=""
    for one in ${SCREENSHOT_ONLY:-}; do
      case "$one" in
        -*) only="$only $one" ;;
        *) only="$only -only-testing:${app}UITests/${SCREENSHOT_CLASS:-ScreenshotTests}/$one" ;;
      esac
    done
    if [ -z "$only" ] && [ -n "${SCREENSHOT_CLASS:-}" ]; then
      only="-only-testing:${app}UITests/$SCREENSHOT_CLASS"
    fi
    # the runner in the simulator writes the pictures: onto the Mac mini's second disk it may not (macOS asks on its screen, nobody answers,
    # the test stands still), so they take the way over /tmp
    shots=$(mktemp -d /tmp/matphoto-shots.XXXXXX)
    ok=0
    TEST_RUNNER_SCREENSHOT_DIR="$shots" \
    TEST_RUNNER_MATPHOTO_SERVER="${MATPHOTO_SERVER:-}" TEST_RUNNER_MATPHOTO_TOKEN="${MATPHOTO_TOKEN:-}" \
    TEST_RUNNER_SCREENSHOT_LANGUAGE="${SCREENSHOT_LANGUAGE:-de}" TEST_RUNNER_SCREENSHOT_LOCALE="${SCREENSHOT_LOCALE:-de_DE}" \
      xcode -scheme "${app}Screenshots" -destination "id=$udid" -resultBundlePath build/screenshots.xcresult \
        $only -collect-test-diagnostics never ${quiet_symbols[@]+"${quiet_symbols[@]}"} test || ok=$?
    cp -R "$shots/." build/screenshots/ && rm -rf "$shots"
    ls build/screenshots
    exit $ok
    ;;
  widget-shots)
    # MatPhoto's widgets on the home screen, light and dark (WidgetScreenshotTests): the app fills their feed from the test MatPhoto, the test adds them
    # through the editing of the home screen. It changes the home screen and the language of the simulator: only on one of its own (SIM_UDID), never on
    # the one a person tries the app on. WIDGET_TESTS=shots only photographs what is there (the widgets stay on the home screen).
    [ -n "${SIM_UDID:-}" ] || { echo "widget-shots needs SIM_UDID: a simulator of its own" >&2; exit 2; }
    udid=$SIM_UDID
    rm -rf build/screenshots build/widgets-*.xcresult
    mkdir -p build/screenshots
    # adding them starts from a home screen as it comes (the simulator is erased: it is one of their own)
    if [ "${WIDGET_TESTS:-add}" = add ]; then
      xcrun simctl shutdown "$udid" 2>/dev/null || true
      xcrun simctl erase "$udid"
    fi
    # before it is booted here: afterwards it would count as one that ran already
    shut_down_after "$udid"
    xcrun simctl boot "$udid" 2>/dev/null || true
    # the widgets speak the language of the system: German (once, then the simulator starts again)
    lang=${SCREENSHOT_LANGUAGE:-de}
    if ! xcrun simctl spawn "$udid" defaults read -g AppleLanguages 2>/dev/null | grep -q "\"\\?$lang"; then
      xcrun simctl spawn "$udid" defaults write -g AppleLanguages -array "$lang"
      xcrun simctl spawn "$udid" defaults write -g AppleLocale "${SCREENSHOT_LOCALE:-de_DE}"
      xcrun simctl shutdown "$udid"; xcrun simctl boot "$udid"; sleep 20
    fi
    xcrun simctl privacy "$udid" grant photos "$bundle" 2>/dev/null || true
    for name in $(compgen -v | grep -E "^($prefix|SCREENSHOT_)"); do
      export "TEST_RUNNER_$name=${!name}"
    done
    # over /tmp, as the tour above
    shots=$(mktemp -d /tmp/matphoto-shots.XXXXXX)
    export TEST_RUNNER_SCREENSHOT_DIR="$shots"
    status=0
    # WIDGET_TESTS=gallery: only the lock screen, StandBy and the tint drawn by the app's gallery (the home screen stays as it is)
    if [ "${WIDGET_TESTS:-add}" = gallery ]; then
      xcode -scheme MatPhotoScreenshots -destination "id=$udid" -resultBundlePath build/widgets-gallery.xcresult \
        -only-testing:MatPhotoUITests/WidgetScreenshotTests/test3Gallery test || status=1
      cp -R "$shots/." build/screenshots/ && rm -rf "$shots"
      ls build/screenshots
      exit $status
    fi
    # WIDGET_TESTS=selection: "People, albums and more" set on the large photo widget of the last page (added before), its edit dialog photographed
    if [ "${WIDGET_TESTS:-add}" = selection ]; then
      xcrun simctl ui "$udid" appearance "${SCREENSHOT_LOOK:-light}"
      xcode -scheme MatPhotoScreenshots -destination "id=$udid" -resultBundlePath build/widgets-selection.xcresult \
        -only-testing:MatPhotoUITests/WidgetScreenshotTests/test4Selection test || status=1
      cp -R "$shots/." build/screenshots/ && rm -rf "$shots"
      ls build/screenshots
      exit $status
    fi
    if [ "${WIDGET_TESTS:-add}" = add ]; then
      xcrun simctl ui "$udid" appearance light
      xcode -scheme MatPhotoScreenshots -destination "id=$udid" -resultBundlePath build/widgets-add.xcresult \
        -only-testing:MatPhotoUITests/WidgetScreenshotTests/test1AddWidgets test || status=1
    fi
    for look in light dark; do
      xcrun simctl ui "$udid" appearance "$look"
      TEST_RUNNER_SCREENSHOT_SUFFIX="$look" xcode -scheme MatPhotoScreenshots -destination "id=$udid" -resultBundlePath "build/widgets-$look.xcresult" \
        -only-testing:MatPhotoUITests/WidgetScreenshotTests/test2Shot test || status=1
    done
    xcrun simctl ui "$udid" appearance light
    cp -R "$shots/." build/screenshots/ && rm -rf "$shots"
    ls build/screenshots
    exit $status
    ;;
  archive|testflight)
    bash scripts/testflight.sh "$1"
    ;;
  *)
    echo "unknown: $1" >&2
    exit 2
    ;;
esac
