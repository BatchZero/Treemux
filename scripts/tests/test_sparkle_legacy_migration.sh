#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
source "$ROOT_DIR/scripts/sparkle_tools.sh"

TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/treemux-legacy-migration-test.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT

FAKE_TOOL="$TEST_DIR/generate_appcast"
CAPTURED_ARGS="$TEST_DIR/args"

cat > "$FAKE_TOOL" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CAPTURED_ARGS"
EOF
chmod +x "$FAKE_TOOL"

sparkle_tool_path() {
  printf '%s\n' "$FAKE_TOOL"
}

CAPTURED_ARGS="$CAPTURED_ARGS" sparkle_generate_appcast \
  "$TEST_DIR/archives" \
  "$TEST_DIR/private-key" \
  "https://example.com/releases/download/v0.0.30/" \
  "https://example.com/releases/tag/v0.0.30" \
  "https://example.com/releases/download/v0.0.30/Treemux-0.0.30.dmg" \
  "10" \
  "" \
  "$ROOT_DIR" \
  "$ROOT_DIR/Treemux.xcodeproj" \
  "Treemux" \
  "<29"

assert_arg_pair() {
  local expected_flag="$1"
  local expected_value="$2"
  local actual_value

  actual_value="$(awk -v flag="$expected_flag" '$0 == flag { getline; print; exit }' "$CAPTURED_ARGS")"
  if [[ "$actual_value" != "$expected_value" ]]; then
    echo "Expected $expected_flag $expected_value, got: ${actual_value:-<missing>}" >&2
    exit 1
  fi
}

assert_arg_pair \
  "--informational-update-versions" \
  "<29"
assert_arg_pair \
  "--link" \
  "https://example.com/releases/download/v0.0.30/Treemux-0.0.30.dmg"

VALID_FEED="$TEST_DIR/valid-feed.xml"
INVALID_FEED="$TEST_DIR/invalid-feed.xml"

cat > "$VALID_FEED" <<'EOF'
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <item>
      <link>https://example.com/releases/download/v0.0.30/Treemux-0.0.30.dmg</link>
      <sparkle:informationalUpdate>
        <sparkle:belowVersion>29</sparkle:belowVersion>
      </sparkle:informationalUpdate>
    </item>
  </channel>
</rss>
EOF

cat > "$INVALID_FEED" <<'EOF'
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <item>
      <link>https://example.com/releases/tag/v0.0.30</link>
    </item>
  </channel>
</rss>
EOF

sparkle_validate_legacy_migration \
  "$VALID_FEED" \
  "29" \
  "https://example.com/releases/download/v0.0.30/Treemux-0.0.30.dmg"

if sparkle_validate_legacy_migration \
  "$INVALID_FEED" \
  "29" \
  "https://example.com/releases/download/v0.0.30/Treemux-0.0.30.dmg" 2>/dev/null; then
  echo "Invalid appcast unexpectedly passed legacy migration validation." >&2
  exit 1
fi

echo "Sparkle legacy migration test passed."
