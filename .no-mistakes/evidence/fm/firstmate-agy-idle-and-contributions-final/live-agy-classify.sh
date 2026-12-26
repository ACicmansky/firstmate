#!/usr/bin/env bash
# Live drive: the real agy CLI in a lab tmux session (private socket), read by
# the REAL bin/fm-busy-lib.sh classifier (fm_busy_classify, tmux rendered
# capture) mid-turn and after the composer settles. Pane captures are saved as
# evidence. The throwaway HOME carries a copy of ~/.gemini, the method recorded
# in docs/verification/agy.md; the operator's own store is read, never written.
set -u
ROOT={run-worktree}
EV=~/.no-mistakes/evidence/01MASTQW03QECP9NDCKNM35GKV
AGY_BIN=$(command -v agy) || { echo "agy missing"; exit 1; }
FAIL=0
ok() { echo "ok - $*"; }
bad() { echo "NOT OK - $*"; FAIL=$((FAIL + 1)); }

LAB=$(mktemp -d "${TMPDIR:-/tmp}/fm-lab.XXXXXX")
"$ROOT/bin/fm-lab-home.sh" create "$LAB" >/dev/null
mkdir -p "$LAB/tmux" "$LAB/workspace"
export TMUX_TMPDIR="$LAB/tmux"
T() { tmux -L fm-lab "$@"; }
cleanup() {
  T kill-server >/dev/null 2>&1 || true
  "$ROOT/bin/fm-lab-home.sh" teardown "$LAB" >/dev/null 2>&1 || true
  rm -rf -- "$LAB"
}
trap cleanup EXIT

git -C "$LAB/workspace" init -q
git -C "$LAB/workspace" config user.email guard@local
git -C "$LAB/workspace" config user.name guard
git -C "$LAB/workspace" commit -q --allow-empty -m init
WS=$(cd "$LAB/workspace" && pwd -P)
AGY_HOME="$LAB/home"; mkdir -p "$AGY_HOME"
cp -R "$HOME/.gemini" "$AGY_HOME/.gemini"

# Non-zero window before the TUI reads its grid.
T new-session -d -s primary -x 120 -y 40 -c "$WS"
TARGET=primary:0.0
# The product scripts inherit $TMUX from the pane they run in; name the lab socket.
export TMUX="$LAB/tmux/tmux-$(id -u)/fm-lab,$(T display-message -p "#{pid}"),0"
capture() { T capture-pane -p -t "$TARGET" -S -60 2>/dev/null || true; }

# shellcheck source=/dev/null
. "$ROOT/bin/fm-backend.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-busy-lib.sh"
classify() { fm_busy_classify tmux "$TARGET" agy live-agy-probe "$LAB/state"; }

T send-keys -t "$TARGET" -l "HOME=\"$AGY_HOME\" $AGY_BIN --prompt-interactive \"Add 12345 and 67890. Reply with exactly the sum and nothing else\" --model gemini-3.8-flash-low --effort low --dangerously-skip-permissions"
T send-keys -t "$TARGET" Enter
screen=
for _ in $(seq 1 150); do
  screen=$(capture)
  case "$screen" in *"Do you trust the contents of this project?"*|*80235*) break ;; esac
  sleep 0.5
done
case "$screen" in *"Do you trust the contents of this project?"*) T send-keys -t "$TARGET" Enter ;; esac

busy=
for _ in $(seq 1 240); do
  screen=$(capture)
  v=$(classify)
  case "$v" in
    'busy agy-regex') busy=1; printf '%s\n' "$screen" > "$EV/agy-live-01-busy-pane.txt"; break ;;
  esac
  case "$screen" in *80235*) break ;; esac
  sleep 0.5
done
[ -n "$busy" ] && ok "real agy turn in flight: fm_busy_classify -> busy agy-regex (pane saved)" \
  || bad "the in-flight real agy turn never classified busy agy-regex (last: $v)"

settled=
for _ in $(seq 1 240); do
  screen=$(capture)
  case "$screen" in *80235*|*80,235*) ;; *) sleep 0.5; continue ;; esac
  v=$(classify)
  case "$v" in 'idle agy-regex') settled=1; break ;; esac
  sleep 0.5
done
printf '%s\n' "$screen" > "$EV/agy-live-02-settled-idle-pane.txt"
if [ -n "$settled" ]; then
  ok "real agy composer settled: fm_busy_classify -> idle agy-regex (pane saved)"
else
  bad "the settled real agy composer never classified idle agy-regex (last: $v)"
fi
case "$screen" in *80235*|*80,235*) ok "the real agy worker answered its prompt" ;; *) bad "no reply observed" ;; esac

# Adversarial on the live frame: the settled pane must not read busy.
printf '%s' "$screen" | fm_busy_agy_tail_busy && bad "settled pane still matches busy" || ok "settled live pane does not match the busy signature"
# And the mid-line phrase must not read idle (synthetic row fed to the matcher).
printf 'reply line\nPress ? for shortcuts later\n' | fm_busy_agy_tail_idle && bad "mid-line phrase read idle" || ok "a mid-line '? for shortcuts' does not read idle"
# Scrolled-out: the real busy frame with 12 later non-blank rows reads unknown.
{ cat "$EV/agy-live-01-busy-pane.txt"; for i in $(seq 1 14); do echo "later row $i"; done; } > "$EV/agy-live-03-scrolled-out-input.txt"
v=$(printf 'later row 14\n' | fm_busy_classify tmux "$TARGET" agy live-agy-probe "$LAB/state" "$(cat "$EV/agy-live-03-scrolled-out-input.txt")")
[ "$v" = "unknown agy-regex" ] && ok "a scrolled-out pinned row classifies unknown agy-regex" || bad "scrolled-out classified '$v'"

T send-keys -t "$TARGET" -l "/quit"; T send-keys -t "$TARGET" Enter
for _ in $(seq 1 60); do
  case "$(T display-message -p -t "$TARGET" '#{pane_current_command}' 2>/dev/null)" in *agy*) sleep 0.5 ;; *) break ;; esac
done
echo "SUMMARY agy-live failures=$FAIL"
[ "$FAIL" -eq 0 ]
