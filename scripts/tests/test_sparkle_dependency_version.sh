#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
EXPECTED_VERSION="2.9.6"

yaml_version="$({
  awk '
    $1 == "Sparkle:" { in_sparkle = 1; next }
    in_sparkle && $1 == "exactVersion:" {
      gsub(/"/, "", $2)
      print $2
      exit
    }
  ' "$ROOT_DIR/project.yml"
})"

project_version="$({
  awk '
    /repositoryURL = "https:\/\/github.com\/sparkle-project\/Sparkle"/ { in_sparkle = 1; next }
    in_sparkle && /version = / {
      gsub(/;/, "", $3)
      print $3
      exit
    }
  ' "$ROOT_DIR/Treemux.xcodeproj/project.pbxproj"
})"

if [[ "$yaml_version" != "$EXPECTED_VERSION" ]]; then
  echo "project.yml pins Sparkle $yaml_version; expected $EXPECTED_VERSION." >&2
  exit 1
fi

if [[ "$project_version" != "$EXPECTED_VERSION" ]]; then
  echo "Treemux.xcodeproj pins Sparkle $project_version; expected $EXPECTED_VERSION." >&2
  exit 1
fi

echo "Sparkle dependency version test passed."
