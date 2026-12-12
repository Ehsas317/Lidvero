#!/bin/bash
# chaos-config.sh — CHAOS MONKEY 2: config/data corruption tests for BAT.
#
# Isolation is env-only ($HOME does NOT isolate on macOS: cfprefsd serves the
# suite by domain and NSHomeDirectory ignores $HOME — verified empirically):
#   BAT_DEFAULTS_SUITE=com.bat.chaos2   (suite redirect; migration skipped)
#   BAT_LOG_DIR=/tmp/bat-chaos2-logs    (EventLog redirect)
# Every BAT run carries both vars; seeding touches ONLY the chaos2 domain.
# The real com.bat.app suite is never written — its hash and the real
# events.jsonl stat are compared before/after (T0/final gate).
# Exit code: 0 iff all tests pass.
set -u

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR" || exit 1
BIN="$REPO_DIR/.build/release/BAT"
SUITE="com.bat.chaos2"
LOGDIR="/tmp/bat-chaos2-logs"
LOGFILE="$LOGDIR/events.jsonl"
PYBIN="$(command -v python3 || echo /usr/bin/python3)"
SELFTEST_TIMEOUT=120
STATUS_TIMEOUT=10

PASS_N=0; FAIL_N=0
note_pass() { echo "PASS $1 — $2"; PASS_N=$((PASS_N+1)); }
note_fail() { echo "FAIL $1 — $2"; FAIL_N=$((FAIL_N+1)); }
note_skip() { echo "SKIP $1 — $2"; }

# Build if the binary is missing or older than any source.
if [ ! -x "$BIN" ] || [ -n "$(find "$REPO_DIR/Sources" -name '*.swift' -newer "$BIN" -print -quit 2>/dev/null)" ]; then
  echo "== building BAT (swift build -c release) =="
  swift build -c release >/dev/null 2>&1 || { echo "FAIL BUILD — swift build -c release failed"; exit 1; }
fi
[ -x "$BIN" ] || { echo "FAIL BUILD — $BIN missing after build"; exit 1; }

real_hash() { defaults read com.bat.app 2>/dev/null | sort | shasum -a 256 | awk '{print $1}'; }
real_events_stat() { stat -f '%z:%m' "$HOME/Library/Logs/BAT/events.jsonl" 2>/dev/null || echo none; }
REAL_HASH_BEFORE="$(real_hash)"
REAL_EVENTS_BEFORE="$(real_events_stat)"

cleanup_all() {
  chmod -R u+w "$LOGDIR" 2>/dev/null
  rm -rf "$LOGDIR"
  defaults delete "$SUITE" >/dev/null 2>&1
}
trap 'cleanup_all; exit 130' INT TERM

# run_bat <timeout-secs> <args...> → OUT, RC. RC 124 = our timeout; >=128 = signal.
run_bat() {
  local t="$1"; shift
  OUT=$(env BAT_DEFAULTS_SUITE="$SUITE" BAT_LOG_DIR="$LOGDIR" timeout "$t" "$BIN" "$@" 2>&1)
  RC=$?
}
crashed() { [ "$RC" -eq 124 ] || [ "$RC" -ge 128 ]; }
tail3() { echo "$OUT" | tail -n 3 | tr '\n' ' '; }
ensure_logfile() {
  if [ ! -f "$LOGFILE" ]; then run_bat "$SELFTEST_TIMEOUT" selftest; fi
}

echo "== CHAOS-CONFIG (suite=$SUITE logdir=$LOGDIR) =="
echo "real com.bat.app hash(before): $REAL_HASH_BEFORE"

# ---------- T0: isolation gate ----------
cleanup_all
run_bat "$STATUS_TIMEOUT" status
T0_OK=1; T0_WHY=""
[ "$RC" -eq 0 ] || { T0_OK=0; T0_WHY="status rc=$RC"; }
echo "$OUT" | grep -q '(not enrolled)' || { T0_OK=0; T0_WHY="$T0_WHY status not empty: $(echo "$OUT" | head -n1)"; }
[ "$(real_hash)" = "$REAL_HASH_BEFORE" ] || { T0_OK=0; T0_WHY="$T0_WHY real suite changed during T0"; }
if [ "$T0_OK" -eq 1 ]; then
  note_pass "T0" "isolation gate: chaos2 status not-enrolled, real suite hash unchanged"
else
  note_fail "T0" "isolation gate FAILED ($T0_WHY) — refusing to run corrupting tests against possibly-real data"
  for t in T1 T2 T3 T4 T5 T6 T7; do note_skip "$t" "blocked by T0 gate"; done
fi

if [ "$T0_OK" -eq 1 ]; then

# ---------- T1: corrupt pendingNotify → quarantine ----------
HEX=$(printf 'BAT-CHAOS-NOT-JSON\x00\xff\xfe\x01\x02 garbage {broken' | xxd -p | tr -d '\n')
defaults write "$SUITE" pendingNotify -data "$HEX" >/dev/null 2>&1
run_bat "$SELFTEST_TIMEOUT" selftest
if [ "$RC" -eq 0 ] && ! crashed && defaults read "$SUITE" pendingNotifyCorrupt >/dev/null 2>&1; then
  note_pass "T1" "corrupt pendingNotify quarantined to pendingNotifyCorrupt, selftest rc=0, no crash"
else
  note_fail "T1" "rc=$RC corruptKey=$(defaults read "$SUITE" pendingNotifyCorrupt >/dev/null 2>&1 && echo yes || echo no) tail: $(tail3)"
fi

# ---------- T2: corrupt events.jsonl + 6MB junk tail, rotation ----------
ensure_logfile
printf 'this is not json\n{"broken":\n\x00\xff garbage line\n' >> "$LOGFILE"
head -c 6291456 /dev/zero | tr '\0' 'J' >> "$LOGFILE"
printf '\n' >> "$LOGFILE"
run_bat "$STATUS_TIMEOUT" status; T2_SRC=$RC; T2_SOUT="$OUT"
run_bat "$SELFTEST_TIMEOUT" selftest; T2_STC=$RC
T2_PYOK=0
if "$PYBIN" - "$LOGFILE" <<'PYEOF'
import json, sys
path = sys.argv[1]
def valid(line):
    try:
        obj = json.loads(line)
        return isinstance(obj, dict) and "event" in obj
    except Exception:
        return False
cur = [l for l in open(path, "rb").read().split(b"\n") if l.strip()]
cur_bad = [l for l in cur if not valid(l)]
backup = path + ".1"
import os
head = 0; bak_ok = False
if os.path.exists(backup):
    for l in open(backup, "rb").read().split(b"\n"):
        if not l.strip():
            continue
        if valid(l):
            head += 1
        else:
            break
    bak_ok = head >= 1
print(f"[t2-validate] current lines={len(cur)} bad={len(cur_bad)} backupValidHead={head} backupOk={bak_ok}")
sys.exit(0 if (not cur_bad and bak_ok) else 1)
PYEOF
then T2_PYOK=1; fi
if [ "$T2_SRC" -eq 0 ] && [ "$T2_STC" -eq 0 ] && [ "$T2_PYOK" -eq 1 ]; then
  note_pass "T2" "status/selftest survive invalid lines + 6MB junk; rotated; current log all-valid JSON, backup head intact"
else
  note_fail "T2" "status_rc=$T2_SRC selftest_rc=$T2_STC jsonValidateOk=$T2_PYOK statusTail: $(echo "$T2_SOUT" | tail -n1)"
fi

# ---------- T3: out-of-range settings → clamped reads, no crash ----------
defaults write "$SUITE" retries        -int 999   >/dev/null 2>&1
defaults write "$SUITE" warningSeconds -int -50   >/dev/null 2>&1
defaults write "$SUITE" alarmSeconds   -int 99999 >/dev/null 2>&1
defaults write "$SUITE" batteryFloor   -int 500   >/dev/null 2>&1
defaults write "$SUITE" smtpPort       -int 0     >/dev/null 2>&1
defaults write "$SUITE" idleGuardMinutes -int 9999 >/dev/null 2>&1
run_bat "$STATUS_TIMEOUT" status; T3_SRC=$RC
run_bat "$SELFTEST_TIMEOUT" selftest; T3_STC=$RC
if [ "$T3_SRC" -eq 0 ] && [ "$T3_STC" -eq 0 ]; then
  note_pass "T3" "retries=999 warning=-50 alarm=99999 floor=500 smtpPort=0 idle=9999: status+selftest rc=0 (getters clamp)"
else
  note_fail "T3" "status_rc=$T3_SRC selftest_rc=$T3_STC tail: $(tail3)"
fi

# ---------- T4: invalid enum strings → defaults ----------
defaults write "$SUITE" notifyMethod "BOGUS-METHOD-XYZ" >/dev/null 2>&1
defaults write "$SUITE" alarmMode    "BOGUS-MODE-XYZ"   >/dev/null 2>&1
run_bat "$STATUS_TIMEOUT" status; T4_SRC=$RC; T4_SOUT="$OUT"
T4_MODE=$(echo "$T4_SOUT" | grep '^mode:' || true)
run_bat "$SELFTEST_TIMEOUT" selftest; T4_STC=$RC
if [ "$T4_SRC" -eq 0 ] && [ "$T4_STC" -eq 0 ] && [ "$T4_MODE" = "mode:     Chime only (test week)" ]; then
  note_pass "T4" "invalid notifyMethod/alarmMode: status mode falls back to chimeOnly, selftest rc=0"
else
  note_fail "T4" "status_rc=$T4_SRC selftest_rc=$T4_STC mode='$T4_MODE' tail: $(tail3)"
fi

# ---------- T5: address parser fuzz (invalid addresses only) ----------
TENK=$(printf 'A%.0s' $(seq 1 10000))
T5_OK=1; T5_DETAIL=""
i=0
for addr in "" "ZZZ" "::::" "$TENK" "💥💥💥💥" $'AA:BB\nCC:DD'; do
  i=$((i+1))
  run_bat 10 probe "$addr"
  if crashed; then T5_OK=0; T5_DETAIL="$T5_DETAIL probe#$i TIMEOUT/CRASH rc=$RC"; fi
done
i=0
for addr in "ZZZ" "" "💥💥"; do
  i=$((i+1))
  run_bat 30 enroll "$addr"
  if crashed || [ "$RC" -ne 1 ] || ! echo "$OUT" | grep -q 'RESULT: rejected'; then
    T5_OK=0; T5_DETAIL="$T5_DETAIL enroll#$i rc=$RC out=$(echo "$OUT" | tail -n1)"
  fi
done
if [ "$T5_OK" -eq 1 ]; then
  note_pass "T5" "probe x6 garbage (empty/ZZZ/::::/10k-A/unicode/newline) exit fast, no crash/hang; enroll x3 rejected gracefully rc=1"
else
  note_fail "T5" "fuzz failures:$T5_DETAIL"
fi

# ---------- T6: read-only log dir ----------
ensure_logfile
chmod 500 "$LOGDIR" 2>/dev/null
run_bat "$STATUS_TIMEOUT" status; T6_SRC=$RC
run_bat "$SELFTEST_TIMEOUT" selftest; T6_STC=$RC
chmod 700 "$LOGDIR" 2>/dev/null
if [ "$T6_SRC" -eq 0 ] && [ "$T6_STC" -eq 0 ]; then
  note_pass "T6" "chmod 500 BAT_LOG_DIR: status+selftest rc=0 (log failures swallowed); perms restored"
else
  note_fail "T6" "status_rc=$T6_SRC selftest_rc=$T6_STC tail: $(tail3)"
fi

# ---------- T7: missing log dir recreated ----------
rm -rf "$LOGDIR"
run_bat "$STATUS_TIMEOUT" status; T7_SRC=$RC
run_bat "$SELFTEST_TIMEOUT" selftest; T7_STC=$RC
if [ "$T7_SRC" -eq 0 ] && [ "$T7_STC" -eq 0 ] && [ -f "$LOGFILE" ]; then
  note_pass "T7" "rm -rf \$BAT_LOG_DIR: recreated with events.jsonl on next run (selftest logging)"
else
  note_fail "T7" "status_rc=$T7_SRC selftest_rc=$T7_STC logfileExists=$([ -f "$LOGFILE" ] && echo yes || echo no) tail: $(tail3)"
fi

fi  # T0 gate

# ---------- Final gate: real suite + real log untouched, cleanup ----------
REAL_HASH_AFTER="$(real_hash)"
REAL_EVENTS_AFTER="$(real_events_stat)"
cleanup_all
cleanup_note="chaos2 domain deleted, logdir removed"
if [ "$(real_hash)" = "$REAL_HASH_BEFORE" ] && [ "$REAL_EVENTS_AFTER" = "$REAL_EVENTS_BEFORE" ]; then
  note_pass "FINAL" "real com.bat.app hash unchanged ($REAL_HASH_AFTER), real events.jsonl stat unchanged; $cleanup_note"
else
  note_fail "FINAL" "REAL STATE CHANGED hashBefore=$REAL_HASH_BEFORE hashAfter=$REAL_HASH_AFTER eventsBefore=$REAL_EVENTS_BEFORE eventsAfter=$REAL_EVENTS_AFTER"
fi

echo "== CHAOS-CONFIG SUMMARY: $PASS_N passed, $FAIL_N failed =="
[ "$FAIL_N" -eq 0 ]
