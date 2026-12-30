#!/usr/bin/env bash
# Live drive of `fm-contributions.sh arm --if-owned` and the hold/pr-policy
# re-arms, against the REAL forge (read-only gh reads of a real owned, closed
# PR) inside a disposable lab home minted by bin/fm-lab-home.sh.
# Every command and its exit status is echoed; the lab is removed on exit.
set -u
WT=${WT:?}
cd "$WT" || exit 1
PR=https://github.com/kunchenguid/firstmate/pull/9219   # real PR, owned by this login, state CLOSED
LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX") || exit 1
cleanup() { rm -rf -- "$LAB"; }
trap cleanup EXIT
bin/fm-lab-home.sh create "$LAB" >/dev/null || { echo "lab create failed"; exit 1; }
mkdir -p "$LAB/tmux"
printf '# Backlog\n\n## Queued\n\n- [ ] delivery - Contribution delivery %s (repo: firstmate) (kind: ship)\n' "$PR" > "$LAB/data/backlog.md"

run() { # <label> <cmd...>
  local label=$1; shift
  printf '\n$ %s\n' "$label"
  "$@" 2>&1
  printf '[exit=%s]\n' "$?"
}
lab() { env FM_HOME="$LAB" "$@"; }
checks() {
  printf 'contributions.check.sh: '; [ -e "$LAB/state/contributions.check.sh" ] && echo present || echo ABSENT
  printf 'contributions.check-trust: '; [ -e "$LAB/state/contributions.check-trust" ] && echo present || echo ABSENT
}
record_state() {
  jq -c '.records[] | {url,kind,error,pending,seen:(.seen|length),state:.observation.state}' "$LAB/data/delivery/contributions.json" 2>&1
}

echo "lab home: $LAB (marker: $(ls -a "$LAB" | grep -c fm-lab) marker file(s))"
echo "real PR state per gh: $(gh pr view 9219 --repo kunchenguid/firstmate --json state,author --jq '"\(.state) by \(.author.login)"' 2>&1)"

run "fm-fleet-snapshot.sh --contribution-input | jq (ownership pair)" sh -c \
  'bin/fm-fleet-snapshot.sh --contribution-input | jq -c "[.backlog.records[] | {id,structured,links}]"'
run "fm-contributions.sh arm   (plain: registers the check)" lab bin/fm-contributions.sh arm
checks

run "fm-contributions.sh poll  (REAL gh reads; the closed PR becomes a final observation)" lab bin/fm-contributions.sh poll
record_state

echo; echo "===== A1: arm --if-owned must SKIP and UNREGISTER when every owned PR is final ====="
run "fm-contributions.sh arm --if-owned" lab bin/fm-contributions.sh arm --if-owned
checks

echo; echo "===== A3: a late captain hold under config/hold-pr-settle must RE-ARM ====="
touch "$LAB/config/hold-pr-settle"
run "fm-captain-hold.sh hold delivery --until 2099-01-01 --reason 'Revisit the closed PR'" lab bin/fm-captain-hold.sh hold delivery --until 2099-01-01 --reason 'Revisit the closed PR'
checks
echo "--- A3b: open-hold invariant: the dated hold still owes an unrecorded closure, so arm --if-owned must STAY ARMED"
run "fm-contributions.sh arm --if-owned  (open dated hold owns the closure)" lab bin/fm-contributions.sh arm --if-owned
checks
run "fm-contributions.sh poll  (kept-alive poll delivers the owed closed event)" lab bin/fm-contributions.sh poll
record_state
echo "--- ack the closed event, then the closure is recorded: arm --if-owned must unregister again"
run "fm-contributions.sh ack delivery $PR closed" lab bin/fm-contributions.sh ack delivery "$PR" closed
run "fm-contributions.sh arm --if-owned  (after ack)" lab bin/fm-contributions.sh arm --if-owned
checks

echo; echo "===== A3c: a late pr-policy must RE-ARM (and the kept check settles it) ====="
run "fm-captain-hold.sh pr-policy delivery $PR closed close" lab bin/fm-captain-hold.sh pr-policy delivery "$PR" closed close
checks
run "fm-contributions.sh arm --if-owned  (policy owns the settlement)" lab bin/fm-contributions.sh arm --if-owned
checks
run "fm-contributions.sh poll  (kept-alive poll applies the policy)" lab bin/fm-contributions.sh poll
printf 'hold-pr-policy.json: '; [ -e "$LAB/data/delivery/hold-pr-policy.json" ] && echo present || echo ABSENT
run "fm-captain-hold.sh open delivery  (non-zero = hold closed by settlement)" lab bin/fm-captain-hold.sh open delivery
run "fm-contributions.sh arm --if-owned  (all settled)" lab bin/fm-contributions.sh arm --if-owned
checks

echo; echo "===== A4 (adversarial): config/pr-health-monitor must keep arm --if-owned ARMED even when all final ====="
touch "$LAB/config/pr-health-monitor"
run "fm-contributions.sh arm --if-owned  (under pr-health-monitor)" lab bin/fm-contributions.sh arm --if-owned
checks
rm "$LAB/config/pr-health-monitor"
run "fm-contributions.sh arm --if-owned  (flag removed -> unregisters again)" lab bin/fm-contributions.sh arm --if-owned
checks

echo; echo "===== A5 (adversarial, fail-closed): broken inputs must never unregister on a guess ====="
cp "$LAB/data/delivery/contributions.json" "$LAB/contributions.good.json"
printf '{not json' > "$LAB/data/delivery/contributions.json"
run "fm-contributions.sh arm --if-owned  (unreadable record)" lab bin/fm-contributions.sh arm --if-owned
checks
cp "$LAB/contributions.good.json" "$LAB/data/delivery/contributions.json"
mkdir -p "$LAB/badbin"
printf '#!/bin/sh\nfor a; do [ "$a" = --argjson ] && prev=1 && continue; [ "${prev:-}" = 1 ] && [ "$a" = policies ] && { echo "jq: injected ownership-check failure" >&2; exit 3; }; prev=0; done\nexec /usr/bin/jq "$@"\n' > "$LAB/badbin/jq"
chmod +x "$LAB/badbin/jq"
run "fm-contributions.sh arm --if-owned  (jq fails ONLY on the arm predicate)" env PATH="$LAB/badbin:$PATH" FM_HOME="$LAB" bin/fm-contributions.sh arm --if-owned
checks
printf '%s\n' "--- sanity: the same wrapper passes other jq calls through:" >/dev/null
PATH="$LAB/badbin:$PATH" /usr/bin/jq -n --slurpfile s "$LAB/contributions.good.json" 'length' >/dev/null && echo "(wrapper ok)"
PATH="$LAB/badbin:$PATH" jq -n --argjson policies '[]' '1' ; echo "[injected predicate call exit=$?]"

echo; echo "lab removed: $( [ -e "$LAB" ] && echo NO || echo yes )"
