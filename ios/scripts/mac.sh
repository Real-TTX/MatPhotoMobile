#!/bin/bash
# From the PC (Git Bash): copies ios/ of MatPhotoMobile to the Mac (MAC_HOST, default mac-mini; MAC_DIR, default Development/MatPhotoMobile/ios) and runs
# scripts/build.sh there with the same arguments. MATKIT_LOCAL=1 copies the checkout of MatKit beside this repository (../../MatKit) to
# Development/MatKit there too and builds with it instead of MatKit's tag.
#   scripts/mac.sh test
#   MATPHOTO_SERVER=http://… MATPHOTO_TOKEN=… scripts/mac.sh screenshots
#   scripts/mac.sh archive | testflight   MatPhoto in Release: checked, or signed and uploaded to TestFlight (docs/RELEASE.md)
#   scripts/mac.sh fetch-screenshots     copies build/screenshots of the Mac into build/screenshots here
set -euo pipefail
cd "$(dirname "$0")/.."
host=${MAC_HOST:-mac-mini}
dir=${MAC_DIR:-Development/MatPhotoMobile/ios}

if [ "${1:-}" = "fetch-screenshots" ]; then
  mkdir -p build/screenshots
  ssh "$host" "cd $dir/build/screenshots && tar -cf - *.png \$(find . -maxdepth 1 -name '*.txt')" | tar -xf - -C build/screenshots
  ls build/screenshots
  exit 0
fi

# the sources only (what the Mac builds is its own: build/, the .xcodeproj); folders removed here go there too
tar --exclude=./.git --exclude=./build --exclude='*.xcodeproj' --exclude=.DS_Store -czf - . \
  | ssh "$host" "mkdir -p $dir && cd $dir && rm -rf App Resources ShareExtension Shared Tests UITests WidgetShared Widgets scripts project.yml matkit-local.yml && tar -xzf -"

# MatKit beside the app (MATKIT_LOCAL=1): ../../MatKit of the PC as ../../MatKit of the Mac
if [ -n "${MATKIT_LOCAL:-}" ] && [ "$MATKIT_LOCAL" != false ]; then
  [ -f ../../MatKit/Package.swift ] || { echo "MATKIT_LOCAL: no MatKit in ../../MatKit (clone github.com/Real-TTX/MatKit beside MatPhotoMobile)" >&2; exit 1; }
  tar -C ../../MatKit --exclude=./.git --exclude=./.build --exclude=./build -czf - . \
    | ssh "$host" "mkdir -p $dir/../../MatKit && cd $dir/../../MatKit && rm -rf Sources Tests Package.swift && tar -xzf -"
fi

env_vars=""
# every MATPHOTO_* (the test servers), MatKit beside it, the simulator and the language of the screenshots
for name in $(compgen -v | grep -E '^(MATPHOTO_|SCREENSHOT_|SIM_UDID$|SIM_KEEP$|LAUNCH_ARGS$|MATKIT_LOCAL$|TEST_ONLY$|WIDGET_TESTS$)'); do
  if [ -n "${!name:-}" ]; then
    env_vars+="$name=$(printf '%q' "${!name}") "
  fi
done

ssh "$host" "cd $dir && $env_vars bash scripts/build.sh $*"
