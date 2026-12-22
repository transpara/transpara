#!/usr/bin/env bash
# Offline regression test for the exit status of migration.sh and fix-skipped-migrations.sh.
# A stub kubectl on PATH simulates the replay Job (succeeded / failed / never finishes) and
# the marker patch (ok / fails). No cluster is involved. Needs bash and jq.
#
# Usage: scripts/test-repair-scripts.sh [repo-root]   (defaults to this checkout)
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"

cat > "$WORK/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
# FAKE_JOB=succeeded|failed|pending  FAKE_PATCH=ok|fail
echo "$*" >> "$CALLS"
S=""; F=""
case "$FAKE_JOB" in succeeded) S=1 ;; failed) F=1 ;; esac
jsonpath=""; for a in "$@"; do case "$a" in jsonpath=*) jsonpath=${a#jsonpath=} ;; esac; done
case " $* " in
  *" get cm tinstaller-state "*) echo 0.280.0 ;;
  *" get deploy tsystem-api -o json "*)
    echo '{"spec":{"template":{"spec":{"containers":[{"image":"example.invalid/x/tsystem-api:1.0.0"}]}}}}' ;;
  *" get deploy tsystem-api "*) echo example.invalid/x/tsystem-api:1.0.0 ;;
  *" get jobs "*) : ;;                      # no upgrade Job running
  *" apply "*) cat > "$APPLIED"; echo "job.batch/replay created" ;;
  *" wait "*"condition=complete"*) [ "$FAKE_JOB" = succeeded ] ;;
  *" wait "*"condition=failed"*) [ "$FAKE_JOB" = failed ] ;;
  *" logs "*) echo "Simulated migration log" ;;
  *" get job "*)
    out=${jsonpath//\{.status.succeeded\}/$S}; out=${out//\{.status.failed\}/$F}
    out=$(sed -E 's/\{"([^"]*)"\}/\1/g' <<<"$out"); printf '%b' "$out" ;;
  *" get pods "*) echo "replay-abcde   0/1   Error" ;;
  *" patch cm tinstaller-state "*) [ "$FAKE_PATCH" = ok ] && echo "configmap/tinstaller-state patched" ;;
  *) echo "stub kubectl: unexpected call: $*" >&2; exit 97 ;;
esac
STUB
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/sleep"   # old scripts poll for 20 min; don't
chmod +x "$WORK/bin/kubectl" "$WORK/bin/sleep"

PASS=0; FAILS=0
# run <script> <job-state> <patch> <want: 0|nonzero> <want-marker: yes|no> [args...]
run() {
  local script=$1 job=$2 patch=$3 want=$4 marker=$5; shift 5
  local name="$script job=$job patch=$patch args=[$*]" rc=0
  : > "$WORK/calls"; : > "$WORK/applied"
  CALLS="$WORK/calls" APPLIED="$WORK/applied" FAKE_JOB=$job FAKE_PATCH=$patch \
    PATH="$WORK/bin:$PATH" REPLAY_TIMEOUT_S=0 POLL_S=0 \
    bash "$ROOT/$script" "$@" > "$WORK/out" 2>&1 || rc=$?
  local ok=1 why=""
  if [ "$want" = 0 ] && [ "$rc" != 0 ]; then ok=0; why="exit $rc, want 0"; fi
  if [ "$want" = nonzero ] && [ "$rc" = 0 ]; then ok=0; why="exit 0, want nonzero"; fi
  if grep -q 'patch cm tinstaller-state' "$WORK/calls"; then got=yes; else got=no; fi
  # With a failing patch the call is attempted but must not count as an advanced marker.
  if [ "$patch" = ok ] && [ "$got" != "$marker" ]; then ok=0; why="$why marker patched=$got, want $marker"; fi
  if [ "$job" = failed ] && ! grep -q 'failed=1' "$WORK/out"; then ok=0; why="$why no 'failed=1' diagnostic"; fi
  if [ $ok = 1 ]; then PASS=$((PASS+1)); echo "ok   $name (exit $rc)"
  else FAILS=$((FAILS+1)); echo "FAIL $name: $why"; sed 's/^/     | /' "$WORK/out" | tail -5; fi
}

for s in migration.sh fix-skipped-migrations.sh; do
  run "$s" succeeded ok   0       yes 0.272.0
  run "$s" failed    ok   nonzero no  0.272.0
  run "$s" pending   ok   nonzero no  0.272.0
  run "$s" succeeded fail nonzero yes 0.272.0
  run "$s" succeeded ok   0       no  --dry-run 0.272.0
  run "$s" failed    ok   nonzero no  --dry-run 0.272.0
done
run migration.sh succeeded ok 0       no --only enable_tcache_auth 0.272.0
run migration.sh failed    ok nonzero no --only enable_tcache_auth 0.272.0

# fix-skipped-migrations.sh must create the Job in $NS, not the kubeconfig's default namespace.
: > "$WORK/calls"; : > "$WORK/applied"
CALLS="$WORK/calls" APPLIED="$WORK/applied" FAKE_JOB=succeeded FAKE_PATCH=ok NS=custom-ns \
  PATH="$WORK/bin:$PATH" REPLAY_TIMEOUT_S=0 POLL_S=0 \
  bash "$ROOT/fix-skipped-migrations.sh" 0.272.0 > /dev/null 2>&1 || true
if [ "$(jq -r .metadata.namespace "$WORK/applied" 2>/dev/null)" = custom-ns ] \
   && grep -q '^-n custom-ns apply' "$WORK/calls"; then
  PASS=$((PASS+1)); echo "ok   fix-skipped-migrations.sh creates the Job in \$NS"
else
  FAILS=$((FAILS+1)); echo "FAIL fix-skipped-migrations.sh creates the Job in \$NS"
fi

echo "# pass $PASS"; echo "# fail $FAILS"
[ "$FAILS" = 0 ]
