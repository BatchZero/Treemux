#!/usr/bin/env bash
# Builds `treemux-helper` for Linux — Treemux Server on remote hosts
# (docs/plans/2026-11-30-session-persistence-handoff.md §5 W1).
#
# The macOS app is built by XcodeGen; this script stages the daemon sources
# (Sources/treemux-helper + the shared SessionDaemon/{Protocol,Replay,
# ProgramStatus} folders) into `.linux-helper/` as one SwiftPM executable
# module and builds them with the Swift toolchain — by default inside the
# official `swift` Docker image.
#
# Usage:
#   scripts/build-linux-helper.sh                      # aarch64 (host arch), glibc, inside Docker
#   scripts/build-linux-helper.sh --arch x86_64        # x86_64 (emulated container)
#   scripts/build-linux-helper.sh --static             # fully static binary via the Static Linux SDK
#   scripts/build-linux-helper.sh --arch x86_64 --static
#   scripts/build-linux-helper.sh --no-docker          # use the local toolchain (Linux host / cross SDK)
#   scripts/build-linux-helper.sh --test               # also run scripts/tests/treemux_helper_integration.py
#   scripts/build-linux-helper.sh --output dist/linux  # copy the binary(s) there as
#                                                      # treemux-helper-<arch>-linux[-static]
#                                                      # (+ .version for `server install`)
#
# Requirements: Docker with the build image
#   docker build -t treemux-linux-helper -f scripts/linux-helper/Dockerfile scripts/linux-helper
# (swift:6.3 + Static Linux SDK + python3), or — with --no-docker — a Swift 6.3
# toolchain whose release matches the installed Static Linux SDK exactly.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$ROOT/.linux-helper"
IMAGE="${SWIFT_DOCKER_IMAGE:-treemux-linux-helper}"
HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
  arm64|aarch64) ARCH="aarch64" ;;
  x86_64|amd64) ARCH="x86_64" ;;
  *) ARCH="$HOST_ARCH" ;;
esac
STATIC=0
USE_DOCKER=1
RUN_TESTS=0
OUTPUT=""
VERSION="${TREEMUX_APP_VERSION:-}"
STRIP=1

while [ $# -gt 0 ]; do
  case "$1" in
    --arch) ARCH="$2"; shift 2 ;;
    --static) STATIC=1; shift ;;
    --no-docker) USE_DOCKER=0; shift ;;
    --test) RUN_TESTS=1; shift ;;
    --output) OUTPUT="$2"; shift 2 ;;
    --version) VERSION="$2"; shift 2 ;;
    --no-strip) STRIP=0; shift ;;
    --image) IMAGE="$2"; shift 2 ;;
    -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

echo "== staging daemon sources into $STAGE"
rm -rf "$STAGE"
mkdir -p "$STAGE/Sources/treemux-helper/Shared"
cp -R "$ROOT/Sources/treemux-helper/." "$STAGE/Sources/treemux-helper/"
for d in Protocol Replay ProgramStatus VT; do
  cp -R "$ROOT/Treemux/Services/SessionDaemon/$d" "$STAGE/Sources/treemux-helper/Shared/$d"
done
cp "$ROOT/scripts/linux-helper/Package.swift" "$STAGE/Package.swift"
# The integration test drives the built binary from inside the container.
if [ "$RUN_TESTS" = 1 ]; then
  mkdir -p "$STAGE/tests"
  cp "$ROOT/scripts/tests/treemux_helper_integration.py" "$STAGE/tests/"
fi

run_build() {
  set -euo pipefail
  cd "${SRC:-/src}"
  rm -rf .build/*/release 2>/dev/null || true
  local args=(-c release)
  if [ "$STATIC" = 1 ]; then
    args+=(--swift-sdk "$ARCH-swift-linux-musl")
  fi
  swift build "${args[@]}"
  # SwiftPM ≥ 6 lays out triples (`.build/<triple>/release`); older ones use `.build/release`.
  BIN="$(ls -t .build/*/release/treemux-helper .build/release/treemux-helper 2>/dev/null | head -1)"
  # Static SDK binaries carry ~130 MB of debug info; llvm-strip (multi-target)
  # from the toolchain removes it. Keep a copy of the unstripped binary for
  # symbolication when STRIP=0.
  if [ "$STRIP" != 0 ]; then
    # llvm-objcopy (multi-target) preferred; GNU strip only knows the host arch.
    if command -v llvm-objcopy >/dev/null 2>&1; then
      llvm-objcopy --strip-debug "$BIN" "$BIN.tmp" && mv "$BIN.tmp" "$BIN"
    elif command -v strip >/dev/null 2>&1; then
      strip --strip-debug "$BIN" || true
    fi
  fi
  echo "== binary: $BIN"
  ls -la "$BIN"
  (command -v file >/dev/null && file "$BIN") || true
  if [ "$RUN_TESTS" = 1 ]; then
    echo "== integration test (installs python3 in the container)"
    (apt-get update -qq && apt-get install -y -qq python3 >/dev/null) || echo "(python3 unavailable; skipping integration test)"
    python3 tests/treemux_helper_integration.py "${SRC:-/src}/$BIN"
  fi
}

if [ "$USE_DOCKER" = 1 ]; then
  if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "== building image $IMAGE"
    docker build -t "$IMAGE" -f "$ROOT/scripts/linux-helper/Dockerfile" "$ROOT/scripts/linux-helper"
  fi
  docker run --rm -v "$STAGE":/src -w /src "$IMAGE" bash -c "$(declare -f run_build); STATIC=$STATIC RUN_TESTS=$RUN_TESTS ARCH=$ARCH STRIP=$STRIP; run_build"
else
  SRC="$STAGE" run_build
fi

BIN="$(ls "$STAGE"/.build/*/release/treemux-helper "$STAGE"/.build/release/treemux-helper 2>/dev/null | head -1 || true)"
if [ -n "$OUTPUT" ]; then
  mkdir -p "$OUTPUT"
  SUFFIX=""; [ "$STATIC" = 1 ] && SUFFIX="-static"
  DEST="$OUTPUT/treemux-helper-$ARCH-linux$SUFFIX"
  cp "$BIN" "$DEST"
  # `treemux-helper server install` reads the sibling .version file (Linux
  # binaries cannot run on the build host to be asked).
  if [ -z "$VERSION" ] && [ -f "$ROOT/Treemux/Info.plist" ]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Treemux/Info.plist" 2>/dev/null || true)"
  fi
  echo "${VERSION:-dev}" > "$DEST.version"
  echo "== copied to $DEST (version ${VERSION:-dev})"
fi
