#!/usr/bin/env bash
# Offline regression test for deterministic scrubbing in generate-release-notes.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Extract helper functions from generate-release-notes.sh without executing main.
TMP_LIB="$(mktemp)"
trap 'rm -f "$TMP_LIB"' EXIT
sed '/^main "\$@"$/d' "${SCRIPT_DIR}/generate-release-notes.sh" > "${TMP_LIB}"

# shellcheck source=/dev/null
source "${TMP_LIB}"

INPUT=$(cat <<'EOF'
## Bug Fixes
* fix(calculations): All Calculations filters and sort recovery by @aabrodskiy in https://github.com/transpara/tstudio/pull/1357
* fix(docker): bump Node base image to 24.22.1 for CVE-2026-111497 by @dieguscl
* dashboard: judge a drill-in by the last click ([#1407](https://github.com/transpara/tview/issues/1407)) (57eefd1234567890abcdef1234567890abcdef12)
* Public manifest stays linked: [versions.yaml](https://github.com/transpara/transpara/releases/download/2.13.0/versions.yaml)
EOF
)

OUT="$(printf '%s\n' "$INPUT" | format_notes_body "tstudio")"

fail() { echo "FAIL: $*" >&2; echo "--- OUTPUT ---" >&2; echo "$OUT" >&2; exit 1; }

grep -q '^##### Bug Fixes$' <<<"$OUT" || fail "header not flattened to h5"
! grep -q '@aabrodskiy' <<<"$OUT" || fail "@aabrodskiy handle leaked"
! grep -q '@dieguscl' <<<"$OUT" || fail "@dieguscl handle leaked"
! grep -q 'github.com/transpara/tstudio' <<<"$OUT" || fail "private tstudio URL leaked"
! grep -q 'github.com/transpara/tview' <<<"$OUT" || fail "private tview URL leaked"
! grep -q '57eefd1234567890abcdef1234567890abcdef12' <<<"$OUT" || fail "40-char commit SHA leaked"
grep -q 'https://github.com/transpara/transpara/releases/download/2.13.0/versions.yaml' <<<"$OUT" \
  || fail "public transpara/transpara link was stripped"

echo "All TechnicalReleaseNotes scrub assertions passed."
