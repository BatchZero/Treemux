#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
FIXTURE_APP="${TEST_APP_PATH:-}"

if [[ -z "$FIXTURE_APP" || ! -d "$FIXTURE_APP" ]]; then
  echo "Set TEST_APP_PATH to an unsigned Treemux.app fixture." >&2
  exit 2
fi

source "$ROOT_DIR/scripts/sparkle_tools.sh"

TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/treemux-adhoc-signing-test.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT

/usr/bin/ditto "$FIXTURE_APP" "$TEST_DIR/Treemux.app"
/usr/bin/codesign --remove-signature "$TEST_DIR/Treemux.app" >/dev/null 2>&1 || true
sparkle_codesign_adhoc_app "$TEST_DIR/Treemux.app"

/usr/bin/codesign --verify --deep --strict "$TEST_DIR/Treemux.app"

# Capture codesign output before matching. Piping into `grep -q` lets grep
# exit at the first match; codesign then dies of SIGPIPE (141) and, under
# `pipefail`, the whole check fails even though the flag is present.
signature_flags() {
  local details
  details="$(/usr/bin/codesign -dvv "$1" 2>&1)" || return 1
  grep -E 'flags=' <<< "$details" || true
}

if [[ "$(signature_flags "$TEST_DIR/Treemux.app")" =~ runtime ]]; then
  echo "The ad-hoc host app must not enable hardened runtime." >&2
  exit 1
fi

sparkle_components=(
  "$TEST_DIR/Treemux.app/Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app"
  "$TEST_DIR/Treemux.app/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
  "$TEST_DIR/Treemux.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Installer.xpc"
  "$TEST_DIR/Treemux.app/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc"
)

for component in "${sparkle_components[@]}"; do
  if ! [[ "$(signature_flags "$component")" =~ runtime ]]; then
    echo "Missing hardened runtime signature: $component" >&2
    exit 1
  fi
done

echo "Sparkle ad-hoc signing test passed."
