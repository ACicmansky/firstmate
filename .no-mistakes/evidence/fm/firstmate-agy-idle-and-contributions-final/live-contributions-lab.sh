#!/usr/bin/env bash
# Live drive of bin/fm-contributions.sh arm --if-owned (startup path) and the
# captain-hold re-arms, against the REAL scripts from the gate worktree, in a
# marked disposable lab home (bin/fm-lab-home.sh). The only boundary stub is
# `gh` (the forge): every other binary is the product's own.
#
# Usage: live-contributions-lab.sh <root-of-scripts> <label>
#   <root-of-scripts> is the worktree (fixed) or a base-commit export.
set -u
ROOT=${1:?root}
LABEL=${2:-fixed}
EV=~/.no-mistakes/evidence/01MASTQW03QECP9NDCKNM35GKV
NOW=2026-09-16T08:00:00Z
HEAD_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
LAB=
FAILURES=0

say() { printf '%s\n' "$*"; }
ok() { say "ok - [$LABEL] $*"; }
bad() { say "NOT OK - [$LABEL] $*"; FAILURES=$((FAILURES + 1)); }

teardown() {
  if [ -n "$LAB" ]; then
    rm -rf -- "$LAB"
    LAB=
  fi
}
trap teardown EXIT

mint() { # <name>
  LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX") || { bad "mktemp failed"; exit 1; }
  "$ROOT/bin/fm-lab-home.sh" create "$LAB" >/dev/null || { bad "lab home not minted"; exit 1; }
  mkdir -p "$LAB/forge" "$LAB/fakebin" "$LAB/wt"
  printf '#!/bin/sh\nexit 1\n' > "$LAB/fakebin/tmux"
  printf '#!/bin/sh\nexit 0\n' > "$LAB/fakebin/no-mistakes"
  printf '# Backlog\n\n## Queued\n' > "$LAB/data/backlog.md"
  printf '%s\n' "$HEAD_A" > "$LAB/forge/head"
  for f in comments reviews inline threads labels events; do printf '[]\n' > "$LAB/forge/$f.json"; done
  cat > "$LAB/fakebin/gh" <<'SH'
#!/usr/bin/env bash
set -eu
case "$*" in
  'pr view '*headRefOid,reviewDecision*)
    jq -n --arg head "$(cat "$FORGE/head")" '{headRefOid:$head,reviewDecision:"APPROVED"}' ;;
  'pr view '*headRefOid*) cat "$FORGE/head" ;;
  'pr view '*state*) printf 'OPEN\n' ;;
  'api repos/o/r/pulls/8'|'api repos/o/r/pulls/9'|'api repos/o/r/pulls/10')
    jq -n --arg head "$(cat "$FORGE/head")" --arg state "$(cat "$FORGE/state" 2>/dev/null || printf open)" '
      {state:(if $state == "open" then "open" else "closed" end),user:{login:"author"},head:{sha:$head},draft:false,
       mergeable:(if $state == "open" then true else null end),
       merged_at:(if $state == "merged" then "2026-09-16T07:00:00Z" else null end)}' ;;
  'api user') printf '{"login":"HomeAccount"}\n' ;;
  'api repos/o/r/issues/'*'/events?'*) jq -s . "$FORGE/events.json" ;;
  'api repos/o/r/issues/'*'/comments?'*) jq -s . "$FORGE/comments.json" ;;
  'api repos/o/r/pulls/'*'/reviews?'*) jq -s . "$FORGE/reviews.json" ;;
  'api repos/o/r/pulls/'*'/comments?'*) jq -s . "$FORGE/inline.json" ;;
  'api graphql '*)
    jq '[{data:{repository:{pullRequest:{reviewThreads:{nodes:.,pageInfo:{hasNextPage:false,endCursor:null}}}}}}]' "$FORGE/threads.json" ;;
  'api repos/o/r/commits/'*'/check-runs?'*)
    printf '[{"check_runs":[{"name":"test","id":1,"status":"completed","conclusion":"success","started_at":"2026-09-16T08:00:00Z"}]}]\n' ;;
  'api repos/o/r/commits/'*'/statuses?'*) printf '[[]]\n' ;;
  'api repos/o/r') printf '{"permissions":{"push":false}}\n' ;;
  *) printf 'unexpected gh fixture call: %s\n' "$*" >&2; exit 1 ;;
esac
SH
  chmod +x "$LAB/fakebin/gh" "$LAB/fakebin/tmux" "$LAB/fakebin/no-mistakes"
}

record() { # <id> <number> <state>
  mkdir -p "$LAB/data/$1"
  printf -- '- [ ] %s - Contribution %s https://github.com/o/r/pull/%s (repo: sample) (kind: ship)\n' \
    "$1" "$1" "$2" >> "$LAB/data/backlog.md"
  jq -n --arg task "$1" --arg url "https://github.com/o/r/pull/$2" \
    --arg head "$HEAD_A" --arg at "$NOW" --arg state "$3" '
    {schema:"fm-contributions.v1",task:$task,records:[{
      url:$url,kind:"pr",checked_at:$at,error:null,pending:[],seen:[],verdict:null,
      observation:{head:$head,state:$state,draft:false,mergeable:"mergeable",
        review_decision:"APPROVED",can_merge:false,
        checks:[{name:"test",id:1,status:"completed",conclusion:"success",started_at:$at}],
        reviews:[],events:[]}}]}' > "$LAB/data/$1/contributions.json"
}

# The home env an end user's session gives these scripts: no bypass, no path
# overrides; FM_HOME is the marked lab. Only the forge (gh) and tmux are stubs.
home() {
  PATH="$LAB/fakebin:$PATH" FORGE="$LAB/forge" FM_HOME="$LAB" FM_CONTRIBUTIONS_NOW="$NOW" "$@"
}
contrib() { home "$ROOT/bin/fm-contributions.sh" "$@"; }
hold() { home "$ROOT/bin/fm-captain-hold.sh" "$@"; }
bootstrap() { home env FM_BOOTSTRAP_NETWORK=skip "$ROOT/bin/fm-bootstrap.sh" "$@"; }
armed() { [ -f "$LAB/state/contributions.check.sh" ] && [ -f "$LAB/state/contributions.check-trust" ]; }
closed_event_tasks() {
  home "$ROOT/bin/fm-contributions.sh" pending | jq -c '[.[] | select(.type == "closed") | .task] | sort'
}

# --- A: startup retires the check once every owned PR is final ----------------
mint
record delivery 8 open
printf 'merged\n' > "$LAB/forge/state"
contrib arm >/dev/null 2>&1 || bad "A: initial arm failed"
armed && ok "A: plain arm registered contributions.check.sh (+trust)" || bad "A: initial arm did not register"
contrib poll >/dev/null 2>&1 || bad "A: merging poll failed"
obs=$(jq -r '.records[0].observation.state' "$LAB/data/delivery/contributions.json")
[ "$obs" = merged ] && ok "A: poll saved the merged observation" || bad "A: saved observation is '$obs'"
out=$(bootstrap 2>&1) || bad "A: bootstrap exited non-zero: $out"
case "$out" in *'MISSING: contribution observation'*'armed'*) bad "A: bootstrap reported a missing arm: $out" ;; esac
if armed; then
  bad "A: startup kept contributions.check.sh registered although every owned PR is final"
else
  ok "A: startup (fm-bootstrap.sh arm --if-owned) unregistered contributions.check.sh and its trust"
fi

# --- D1: an unreadable record fails closed and keeps the check armed ----------
printf 'not json at all\n' > "$LAB/data/delivery/contributions.json"
out=$(bootstrap 2>&1) || bad "D1: bootstrap exited non-zero: $out"
case "$out" in *'MISSING: contribution observation'*'armed'*) bad "D1: bootstrap reported a missing arm: $out" ;; esac
armed && ok "D1: unreadable record armed unconditionally (fail closed)" || bad "D1: unreadable record let startup unregister the check"

# --- D2: a failed retirement is surfaced, not hidden ---------------------------
record delivery 8 open
printf 'merged\n' > "$LAB/forge/state"
contrib poll >/dev/null 2>&1 || bad "D2: poll failed"
mv "$LAB/state/contributions.check.sh" "$LAB/state/parked-check.sh"
ln -s "$LAB/state/parked-check.sh" "$LAB/state/contributions.check.sh"
out=$(bootstrap 2>&1) || bad "D2: bootstrap exited non-zero: $out"
case "$out" in
  *'MISSING: contribution observation could not be armed; coverage is unconfirmed'*)
    ok "D2: startup surfaced the failed retirement: MISSING line printed" ;;
  *) bad "D2: startup hid the failed retirement: $out" ;;
esac
[ -L "$LAB/state/contributions.check.sh" ] && ok "D2: the unsafe symlinked check was left in place" || bad "D2: unsafe check was removed or replaced"
teardown

# --- B: an open dated hold keeps the check armed and gets its closed event ----
mint
record delivery 8 open
printf 'closed\n' > "$LAB/forge/state"
contrib arm >/dev/null 2>&1 || bad "B: initial arm failed"
contrib poll >/dev/null 2>&1 || bad "B: closing poll failed"
touch "$LAB/config/hold-pr-settle"
hold hold delivery --reason 'Revisit' --until 2099-01-01 >/dev/null 2>&1 || bad "B: dated hold failed"
out=$(bootstrap 2>&1) || bad "B: bootstrap exited non-zero: $out"
armed && ok "B: startup kept the check while a dated captain hold owns a final closure" \
  || bad "B: startup unregistered the check under an open dated hold (config/hold-pr-settle)"
contrib poll >/dev/null 2>&1 || bad "B: kept-alive poll failed"
ev=$(closed_event_tasks)
[ "$ev" = '["delivery"]' ] && ok "B: the kept check delivered the owed closed event to the hold" \
  || bad "B: closed events after the kept-alive poll: $ev"
teardown

# --- E: a late captain hold re-arms the retired check and gets its event ------
mint
record delivery 8 open
printf 'closed\n' > "$LAB/forge/state"
contrib arm >/dev/null 2>&1 || bad "E: initial arm failed"
contrib poll >/dev/null 2>&1 || bad "E: closing poll failed"
touch "$LAB/config/hold-pr-settle"
out=$(bootstrap 2>&1) || bad "E: bootstrap exited non-zero: $out"
armed && bad "E: restart left the check armed with no hold owning work" || ok "E: restart retired the check (no hold yet)"
out=$(hold hold delivery --reason 'Rework or drop?' 2>&1) || bad "E: late hold failed: $out"
case "$out" in *'could not be re-armed'*) bad "E: hold printed a re-arm diagnostic: $out" ;; esac
armed && ok "E: a late captain hold re-armed the contributions check (+trust)" || bad "E: a late captain hold did not re-arm the check"
contrib poll >/dev/null 2>&1 || bad "E: kept-alive poll failed"
ev=$(closed_event_tasks)
[ "$ev" = '["delivery"]' ] && ok "E: the late hold received its owed closed event" || bad "E: closed events after the re-arm: $ev"
# Adversarial: with hold-pr-settle absent the same hold must NOT arm.
teardown
mint
record delivery 8 open
printf 'closed\n' > "$LAB/forge/state"
contrib arm >/dev/null 2>&1 || bad "E2: initial arm failed"
contrib poll >/dev/null 2>&1 || bad "E2: closing poll failed"
out=$(bootstrap 2>&1) || bad "E2: bootstrap exited non-zero: $out"
armed && bad "E2: restart left the check armed" || ok "E2: restart retired the check (default-off home)"
out=$(hold hold delivery --reason 'No settle flag' 2>&1) || bad "E2: hold failed: $out"
if armed; then bad "E2: hold armed the check although config/hold-pr-settle is absent"; else ok "E2: without config/hold-pr-settle a captain hold leaves the check retired (default-off preserved)"; fi
teardown

# --- F: a late pr-policy on a fresh question re-arms and settles ---------------
mint
record delivery 8 open
printf 'closed\n' > "$LAB/forge/state"
contrib arm >/dev/null 2>&1 || bad "F: initial arm failed"
contrib poll >/dev/null 2>&1 || bad "F: closing poll failed"
touch "$LAB/config/hold-pr-settle"
out=$(bootstrap 2>&1) || bad "F: bootstrap exited non-zero: $out"
armed && bad "F: restart left the check armed" || ok "F: restart retired the check"
out=$(hold hold freshq --title 'Reopen the closed PR?' --reason 'Reopen it?' 2>&1) || bad "F: fresh hold failed: $out"
if armed; then bad "F: a hold over no owned contribution armed the check"; else ok "F: a plain hold over no owned contribution kept the check retired"; fi
out=$(hold pr-policy freshq https://github.com/o/r/pull/8 closed close 2>&1) || bad "F: pr-policy failed: $out"
case "$out" in *'could not be re-armed'*) bad "F: pr-policy printed a re-arm diagnostic: $out" ;; esac
armed && ok "F: a late pr-policy re-armed the check (+trust)" || bad "F: a late pr-policy did not re-arm the check"
contrib poll >/dev/null 2>&1 || bad "F: kept-alive poll failed"
[ ! -f "$LAB/data/freshq/hold-pr-policy.json" ] && ok "F: the kept check settled the declared policy" || bad "F: policy file still present"
if hold open freshq >/dev/null 2>&1; then bad "F: the fresh hold stayed open after its owed settlement"; else ok "F: the fresh hold was settled without a restart"; fi
teardown

# --- C: config/pr-health-monitor arms unconditionally -------------------------
mint
record delivery 8 open
printf 'merged\n' > "$LAB/forge/state"
contrib arm >/dev/null 2>&1 || bad "C: initial arm failed"
contrib poll >/dev/null 2>&1 || bad "C: merging poll failed"
touch "$LAB/config/pr-health-monitor"
out=$(bootstrap 2>&1) || bad "C: bootstrap exited non-zero: $out"
armed && ok "C: config/pr-health-monitor keeps the observer armed over a final home" \
  || bad "C: startup unregistered the observer under config/pr-health-monitor"
teardown

say "SUMMARY [$LABEL] failures=$FAILURES"
[ "$FAILURES" -eq 0 ]
