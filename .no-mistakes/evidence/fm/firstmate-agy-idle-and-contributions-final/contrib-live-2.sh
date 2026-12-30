#!/usr/bin/env bash
# Live drive #2: the full retire -> re-arm -> settle loop of
# `fm-contributions.sh arm --if-owned` against the REAL forge (read-only gh
# reads of a real owned, CLOSED PR) in a disposable lab home. The real PR has
# maintainer comments, so the captain triages them through the product's own
# `ack` until the record owes no polling; then every branch is exercised with
# a real before/after contrast. The lab is removed on exit.
set -u
WT=${WT:?}
cd "$WT" || exit 1
PR=https://github.com/kunchenguid/firstmate/pull/9219
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX") || exit 1
cleanup() { rm -rf -- "$LAB"; }
trap cleanup EXIT
bin/fm-lab-home.sh create "$LAB" >/dev/null || { echo "lab create failed"; exit 1; }
printf '# Backlog\n\n## Queued\n\n- [ ] delivery - Contribution delivery %s (repo: firstmate) (kind: ship)\n' "$PR" > "$LAB/data/backlog.md"

run() { local label=$1; shift; printf '\n$ %s\n' "$label"; "$@" 2>&1; printf '[exit=%s]\n' "$?"; }
lab() { env FM_HOME="$LAB" "$@"; }
checks() {
  printf '   -> contributions.check.sh: '; [ -e "$LAB/state/contributions.check.sh" ] && echo PRESENT || echo ABSENT
  printf '   -> contributions.check-trust: '; [ -e "$LAB/state/contributions.check-trust" ] && echo PRESENT || echo ABSENT
}
rec() { jq -c '.records[0] | {state:.observation.state,error,pending:[.pending[].token],seen_n:(.seen|length)}' "$LAB/data/delivery/contributions.json" 2>&1; }

echo "lab home: $LAB   (gate env: NO_MISTAKES_GATE=${NO_MISTAKES_GATE:-unset})"
run "ownership pair the lab publishes (backlog row -> structured record with link)" sh -c \
  'bin/fm-fleet-snapshot.sh --contribution-input | jq -c "[.backlog.records[] | {id,structured,links,hold_bucket}]"'

run "fm-contributions.sh arm   (plain)" lab bin/fm-contributions.sh arm
run "fm-contributions.sh poll  (REAL gh reads)" lab bin/fm-contributions.sh poll
rec
echo "--- captain triage: ack every pending maintainer comment through the product CLI"
for token in $(jq -r '.records[0].pending[].token' "$LAB/data/delivery/contributions.json"); do
  lab bin/fm-contributions.sh ack delivery "$PR" "$token" && echo "   acked ${token%%:*}:${token#*:}" | cut -c1-60
done
run "fm-contributions.sh poll  (REAL re-read: the acked comments stay acknowledged)" lab bin/fm-contributions.sh poll
rec

echo; echo "===== A1: every owned PR final and nothing owed -> arm --if-owned must SKIP + UNREGISTER ====="
run "fm-contributions.sh arm --if-owned" lab bin/fm-contributions.sh arm --if-owned
checks
run "fm-contributions.sh arm --if-owned  (idempotent second start)" lab bin/fm-contributions.sh arm --if-owned
checks

echo; echo "===== A3: late captain hold under config/hold-pr-settle -> RE-ARM, owed closure delivered, then retire ====="
touch "$LAB/config/hold-pr-settle"
run "fm-captain-hold.sh hold delivery --until 2099-01-01 --reason 'Revisit the closed PR'" lab bin/fm-captain-hold.sh hold delivery --until 2099-01-01 --reason 'Revisit the closed PR'
checks
run "fm-contributions.sh arm --if-owned  (open dated hold still owes the unrecorded closure -> STAYS ARMED)" lab bin/fm-contributions.sh arm --if-owned
checks
run "fm-contributions.sh poll  (kept-alive poll delivers the owed closed event)" lab bin/fm-contributions.sh poll
rec
run "fm-contributions.sh ack delivery \$PR closed" lab bin/fm-contributions.sh ack delivery "$PR" closed
run "fm-contributions.sh arm --if-owned  (closure delivered + acked, no policy -> nothing owed -> UNREGISTER)" lab bin/fm-contributions.sh arm --if-owned
checks

echo; echo "===== A3c: late pr-policy -> RE-ARM, kept check settles it, then retire ====="
run "fm-captain-hold.sh pr-policy delivery \$PR closed close" lab bin/fm-captain-hold.sh pr-policy delivery "$PR" closed close
checks
run "fm-contributions.sh arm --if-owned  (policy owns the settlement -> STAYS ARMED)" lab bin/fm-contributions.sh arm --if-owned
checks
run "fm-contributions.sh poll  (kept-alive poll applies the policy)" lab bin/fm-contributions.sh poll
printf '   -> hold-pr-policy.json: '; [ -e "$LAB/data/delivery/hold-pr-policy.json" ] && echo PRESENT || echo ABSENT
run "fm-captain-hold.sh open delivery   (non-zero = the hold was closed by settlement)" lab bin/fm-captain-hold.sh open delivery
run "fm-contributions.sh arm --if-owned  (policy settled -> UNREGISTER)" lab bin/fm-contributions.sh arm --if-owned
checks

echo; echo "===== A4 (adversarial): config/pr-health-monitor arms unconditionally ====="
touch "$LAB/config/pr-health-monitor"
run "fm-contributions.sh arm --if-owned  (under pr-health-monitor -> ARMED)" lab bin/fm-contributions.sh arm --if-owned
checks
rm "$LAB/config/pr-health-monitor"
run "fm-contributions.sh arm --if-owned  (flag removed -> UNREGISTER)" lab bin/fm-contributions.sh arm --if-owned
checks

echo; echo "===== A5 (adversarial, fail-closed) on a record that WOULD retire ====="
cp "$LAB/data/delivery/contributions.json" "$LAB/good.json"
printf '{not json' > "$LAB/data/delivery/contributions.json"
run "fm-contributions.sh arm --if-owned  (unreadable record -> never unregister on a guess -> ARMED, exit 0)" lab bin/fm-contributions.sh arm --if-owned
checks
cp "$LAB/good.json" "$LAB/data/delivery/contributions.json"
mkdir -p "$LAB/badbin"
cat > "$LAB/badbin/jq" <<'SH'
#!/bin/sh
# Fault injection at the tool boundary: fail ONLY the arm predicate (the sole jq
# call carrying --argjson policies); every other jq call passes through.
for a; do
  [ "$a" = --argjson ] && { prev=1; continue; }
  [ "${prev:-0}" = 1 ] && [ "$a" = policies ] && { echo "jq: injected ownership-check failure" >&2; exit 3; }
  prev=0
done
exec /usr/bin/jq "$@"
SH
chmod +x "$LAB/badbin/jq"
run "fm-contributions.sh arm --if-owned  (jq fails on the ownership predicate -> FAIL CLOSED)" env PATH="$LAB/badbin:$PATH" FM_HOME="$LAB" bin/fm-contributions.sh arm --if-owned
checks
run "fm-contributions.sh arm --if-owned  (tool restored -> retires again, proving the fixture would have unregistered)" lab bin/fm-contributions.sh arm --if-owned
checks
echo; echo "lab removed on exit via trap"
