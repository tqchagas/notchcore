#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

SKIP_BUILD=0
LAUNCH=1
DEST_APP="/Applications/NotchCore.app"

for arg in "$@"; do
  case "$arg" in
    --skip-build) SKIP_BUILD=1 ;;
    --no-launch) LAUNCH=0 ;;
    *)
      echo "Usage: $0 [--skip-build] [--no-launch]" >&2
      exit 1
      ;;
  esac
done

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  "$ROOT_DIR/scripts/build-release.sh"
fi

SRC_APP="$ROOT_DIR/dist/NotchCore.app"
if [[ ! -d "$SRC_APP" ]]; then
  echo "error: $SRC_APP does not exist. Run scripts/build-release.sh first." >&2
  exit 1
fi

echo "==> Stopping any running NotchCore instance"
osascript -e 'tell application id "com.notchcore.app" to quit' >/dev/null 2>&1 || true
sleep 0.6
pkill -x NotchCore >/dev/null 2>&1 || true

echo "==> Installing NotchCore.app to $DEST_APP"
rm -rf "$DEST_APP"
ditto "$SRC_APP" "$DEST_APP"
xattr -cr "$DEST_APP" 2>/dev/null || true

if [[ "$LAUNCH" -eq 1 ]]; then
  echo "==> Launching $DEST_APP"
  open "$DEST_APP"
fi

echo "Done! NotchCore installed at $DEST_APP"
