#!/bin/bash
# chaos-config.sh — CHAOS MONKEY 2: config/data corruption tests for Lidvero.
#
# Isolation is env-only ($HOME does NOT isolate on macOS: cfprefsd serves the
# suite by domain and NSHomeDirectory ignores $HOME — verified empirically):
#   LIDVERO_DEFAULTS_SUITE=com.lidvero.chaos2   (suite redirect; migration skipped)
#   LIDVERO_LOG_DIR=/tmp/lidvero-chaos2-logs    (EventLog redirect)
# Every Lidvero run carries both vars; seeding touches ONLY the chaos2 domain.
# The real com.lidvero.app suite is never written — its hash, its
# `defaults export` sha256, and the real events.jsonl are guarded
# before/after (T0/final gate; events tolerate owner-app appends — see
# events_intact below).
# Binary must be DEBUG: LIDVERO_DEFAULTS_SUITE is honored only in DEBUG builds
# (Settings.swift); a release binary silently reads the REAL suite. Built
# into $LIDVERO_SCRATCH_PATH (default .build-chaos) unless $LIDVERO_BIN is set; a
# sentinel probe proves env honoring before any corrupting test runs.
# Exit code: 0 iff all tests pass.
set -u

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_DIR" || exit 1
SCRATCH="${LIDVERO_SCRATCH_PATH:-$REPO_DIR/.build-chaos}"
BIN="${LIDVERO_BIN:-$SCRATCH/debug/Lidvero}"
SUITE="com.lidvero.chaos2"
LOGDIR="/tmp/lidvero-chaos2-logs"
LOGFILE="$LOGDIR/events.jsonl"
PYBIN="$(command -v python3 || echo /usr/bin/python3)"
SELFTEST_TIMEOUT=120
STATUS_TIMEOUT=10

PASS_N=0; FAIL_N=0
note_pass() { echo "PASS $1 — $2"; PASS_N=$((PASS_N+1)); }
note_fail() { echo "FAIL $1 — $2"; FAIL_N=$((FAIL_N+1)); }
note_skip() { echo "SKIP $1 — $2"; }

# Build (DEBUG only — see header) if missing or older than any source.
# An externally supplied $LIDVERO_BIN is never rebuilt in place; stale = SETUP error.
if [ ! -x "$BIN" ] || [ -n "$(find "$REPO_DIR/Sources" -name '*.swift' -newer "$BIN" -print -quit 2>/dev/null)" ] || [ "$REPO_DIR/Package.swift" -nt "$BIN" ]; then
  if [ -n "${LIDVERO_BIN:-}" ]; then
    echo "FAIL SETUP — LIDVERO_BIN=$BIN is missing or older than Sources (chaos suites must test a fresh DEBUG build). Rebuild it or unset LIDVERO_BIN to use $SCRATCH/debug/Lidvero"; exit 1
  fi
  if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer; fi
  echo "== building Lidvero (swift build --scratch-path $SCRATCH, debug) =="
  swift build --scratch-path "$SCRATCH" >/dev/null 2>&1 || { echo "FAIL BUILD — swift build --scratch-path $SCRATCH failed"; exit 1; }
fi
[ -x "$BIN" ] || { echo "FAIL BUILD — $BIN missing after build"; exit 1; }
# Prove DEBUG without executing app logic (audit M1): LIDVERO_DEFAULTS_SUITE is
# compiled out of release builds; a release binary here would hit REAL state.
if ! strings "$BIN" 2>/dev/null | grep -q "LIDVERO_DEFAULTS_SUITE"; then
  echo "FAIL SETUP — $BIN does not look like a DEBUG build (no LIDVERO_DEFAULTS_SUITE symbol); refusing to run against real state"; exit 1
fi
# Journal preflight (audit H2): never run chaos while a live app holds the
# pmset journal — transient controllers could clear its hold.
JOURNAL="$HOME/Library/Logs/Lidvero/sleepdisabled-owned.json"
if [ -e "$JOURNAL" ]; then
  echo "ABORT — real pmset journal exists ($JOURNAL): quit Lidvero / clear its hold before chaos runs"; exit 1
fi

real_hash() { defaults read com.lidvero.app 2>/dev/null | sort | shasum -a 256 | awk '{print $1}'; }
# Live-export hash via cfprefsd: catches suite changes the plist/`defaults
# read` hashes can miss while cfprefsd holds unflushed state.
real_suite_hash() { defaults export com.lidvero.app - 2>/dev/null | shasum -a 256 | awk '{print $1}'; }
real_events_size() { stat -f '%z' "$HOME/Library/Logs/Lidvero/events.jsonl" 2>/dev/null || echo 0; }
real_events_hash() { if [ -f "$HOME/Library/Logs/Lidvero/events.jsonl" ]; then shasum -a 256 "$HOME/Library/Logs/Lidvero/events.jsonl" | awk '{print $1}'; else echo absent; fi; }
REAL_HASH_BEFORE="$(real_hash)"
REAL_SUITE_HASH_BEFORE="$(real_suite_hash)"
REAL_EVENTS_SIZE_BEFORE="$(real_events_size)"
REAL_EVENTS_HASH_BEFORE="$(real_events_hash)"
# Real-events guard (used by FINAL): OK when unchanged, or only grown by
# appends with intact prefix and no chaos markers — the owner's own running
# Lidvero appends check events legitimately; that is not chaos damage. Shrink,
# prefix mutation, or marker appends FAIL loudly.
events_intact() {  # sets EVENTS_NOTE; 0 = intact, 1 = damaged
  local f="$HOME/Library/Logs/Lidvero/events.jsonl" sz hash
  sz="$(real_events_size)"; hash="$(real_events_hash)"
  if [ "$hash" = "$REAL_EVENTS_HASH_BEFORE" ]; then EVENTS_NOTE="real events.jsonl unchanged"; return 0; fi
  if [ "$sz" -ge "$REAL_EVENTS_SIZE_BEFORE" ] \
    && { [ "$REAL_EVENTS_SIZE_BEFORE" -eq 0 ] || [ "$(head -c "$REAL_EVENTS_SIZE_BEFORE" "$f" 2>/dev/null | shasum -a 256 | awk '{print $1}')" = "$REAL_EVENTS_HASH_BEFORE" ]; } \
    && ! tail -c "+$((REAL_EVENTS_SIZE_BEFORE + 1))" "$f" 2>/dev/null | grep -qE 'selftest|notify_queue'; then
    EVENTS_NOTE="real events.jsonl grew by $((sz - REAL_EVENTS_SIZE_BEFORE)) bytes of non-chaos appends (owner Lidvero running; prefix intact, no selftest/notify_queue markers)"
    return 0
  fi
  EVENTS_NOTE="real events.jsonl DAMAGED (size $REAL_EVENTS_SIZE_BEFORE->$sz hash $REAL_EVENTS_HASH_BEFORE->$hash)"
  return 1
}

cleanup_all() {
  chmod -R u+w "$LOGDIR" 2>/dev/null
  rm -rf "$LOGDIR"
  defaults delete "$SUITE" >/dev/null 2>&1
  # `defaults delete` leaves an empty plist behind (read then prints {}):
  # remove the chaos domain's plist so the domain is truly gone.
  rm -f "$HOME/Library/Preferences/$SUITE.plist" 2>/dev/null
  # selftest() forces suite com.lidvero.app.selftest (app wipes it on clean exit;
  # a killed selftest can leave it behind — clean it up, chaos litter only).
  defaults delete com.lidvero.app.selftest >/dev/null 2>&1
  rm -f "$HOME/Library/Preferences/com.lidvero.app.selftest.plist" 2>/dev/null
}
trap 'cleanup_all; exit 130' INT TERM

# run_lidvero <timeout-secs> <args...> → OUT, RC. RC 124 = our timeout; >=128 = signal.
run_lidvero() {
  local t="$1"; shift
  OUT=$(env LIDVERO_DEFAULTS_SUITE="$SUITE" LIDVERO_LOG_DIR="$LOGDIR" timeout "$t" "$BIN" "$@" 2>&1)
  RC=$?
}
crashed() { [ "$RC" -eq 124 ] || [ "$RC" -ge 128 ]; }
tail3() { echo "$OUT" | tail -n 3 | tr '\n' ' '; }
ensure_logfile() {
  if [ ! -f "$LOGFILE" ]; then run_lidvero "$SELFTEST_TIMEOUT" selftest; fi
}

echo "== CHAOS-CONFIG (suite=$SUITE logdir=$LOGDIR bin=$BIN) =="
echo "real com.lidvero.app hash(before): $REAL_HASH_BEFORE"
echo "real com.lidvero.app defaults-export sha256(before): $REAL_SUITE_HASH_BEFORE"

# ---------- SETUP probe: binary must honor LIDVERO_DEFAULTS_SUITE ----------
# Seed a sentinel phone into the CHAOS suite only; `status` under the chaos
# env must print it. A release binary ignores the env (DEBUG-only override)
# and prints the REAL phone instead — a setup error, not a T0 failure.
cleanup_all
SENTINEL="DE:AD:BE:EF:00:01"
defaults write "$SUITE" phoneAddress "$SENTINEL" >/dev/null 2>&1
run_lidvero "$STATUS_TIMEOUT" status
SETUP_OK=1; SETUP_WHY=""
echo "$OUT" | grep -q "$SENTINEL" || { SETUP_OK=0; SETUP_WHY="chaos-env status did not print seeded sentinel $SENTINEL (first line: $(echo "$OUT" | head -n1))"; }
[ "$(real_suite_hash)" = "$REAL_SUITE_HASH_BEFORE" ] || { SETUP_OK=0; SETUP_WHY="$SETUP_WHY real suite export hash changed during probe"; }
[ "$(real_hash)" = "$REAL_HASH_BEFORE" ] || { SETUP_OK=0; SETUP_WHY="$SETUP_WHY real suite changed during probe"; }
cleanup_all
if [ "$SETUP_OK" -eq 1 ]; then
  echo "SETUP OK — $BIN honors LIDVERO_DEFAULTS_SUITE (sentinel probe), real suite hashes unchanged"
else
  note_fail "SETUP" "$SETUP_WHY — binary ignores LIDVERO_DEFAULTS_SUITE (likely a RELEASE build; override is DEBUG-only in Settings.swift) or LIDVERO_BIN is mispointed. Rebuild debug: swift build --scratch-path $SCRATCH (or unset LIDVERO_BIN). Refusing to run corrupting tests"
fi

# ---------- T0: isolation gate ----------
T0_OK=0
if [ "$SETUP_OK" -eq 1 ]; then
cleanup_all
run_lidvero "$STATUS_TIMEOUT" status
T0_OK=1; T0_WHY=""
[ "$RC" -eq 0 ] || { T0_OK=0; T0_WHY="status rc=$RC"; }
echo "$OUT" | grep -q '(not enrolled)' || { T0_OK=0; T0_WHY="$T0_WHY status not empty: $(echo "$OUT" | head -n1)"; }
[ "$(real_hash)" = "$REAL_HASH_BEFORE" ] || { T0_OK=0; T0_WHY="$T0_WHY real suite changed during T0"; }
[ "$(real_suite_hash)" = "$REAL_SUITE_HASH_BEFORE" ] || { T0_OK=0; T0_WHY="$T0_WHY real suite export hash changed during T0"; }
if [ "$T0_OK" -eq 1 ]; then
  note_pass "T0" "isolation gate: chaos2 status not-enrolled, real suite hash + defaults-export sha256 unchanged"
else
  note_fail "T0" "isolation gate FAILED ($T0_WHY) — refusing to run corrupting tests against possibly-real data"
  for t in T1 T2 T3 T4 T5 T6 T7; do note_skip "$t" "blocked by T0 gate"; done
fi
else
  note_skip "T0" "blocked by SETUP probe (binary ignores LIDVERO_DEFAULTS_SUITE)"
  for t in T1 T2 T3 T4 T5 T6 T7; do note_skip "$t" "blocked by SETUP probe"; done
fi

if [ "$T0_OK" -eq 1 ]; then

# ---------- T1: corrupt pendingNotify in chaos suite is inert ----------
# selftest() forces its own hermetic suite (com.lidvero.app.selftest, wiped
# before/after — main.swift) and NO CLI command reads the suite queue
# (quarantine-on-read happens only on GUI Engine flush), so a corrupt
# chaos2 queue can neither crash/hang selftest nor be mutated by it:
# seeded bytes must survive byte-identical, with no quarantine key.
HEX=$(printf 'Lidvero-CHAOS-NOT-JSON\x00\xff\xfe\x01\x02 garbage {broken' | xxd -p | tr -d '\n')
defaults write "$SUITE" pendingNotify -data "$HEX" >/dev/null 2>&1
T1_SEED_BEFORE="$(defaults read "$SUITE" pendingNotify 2>/dev/null)"
run_lidvero "$SELFTEST_TIMEOUT" selftest
if [ "$RC" -eq 0 ] && ! crashed \
  && [ "$T1_SEED_BEFORE" = "$(defaults read "$SUITE" pendingNotify 2>/dev/null)" ] \
  && ! defaults read "$SUITE" pendingNotifyCorrupt >/dev/null 2>&1; then
  note_pass "T1" "corrupt pendingNotify inert: selftest rc=0 no crash, seeded bytes untouched in chaos2 (selftest forced domain never reads suite queue), no quarantine key"
else
  note_fail "T1" "rc=$RC seedIntact=$([ "$T1_SEED_BEFORE" = "$(defaults read "$SUITE" pendingNotify 2>/dev/null)" ] && echo yes || echo no) corruptKey=$(defaults read "$SUITE" pendingNotifyCorrupt >/dev/null 2>&1 && echo yes || echo no) tail: $(tail3)"
fi

# ---------- T2: corrupt events.jsonl + 6MB junk tail, rotation ----------
ensure_logfile
printf 'this is not json\n{"broken":\n\x00\xff garbage line\n' >> "$LOGFILE"
head -c 6291456 /dev/zero | tr '\0' 'J' >> "$LOGFILE"
printf '\n' >> "$LOGFILE"
run_lidvero "$STATUS_TIMEOUT" status; T2_SRC=$RC; T2_SOUT="$OUT"
run_lidvero "$SELFTEST_TIMEOUT" selftest; T2_STC=$RC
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
run_lidvero "$STATUS_TIMEOUT" status; T3_SRC=$RC
run_lidvero "$SELFTEST_TIMEOUT" selftest; T3_STC=$RC
if [ "$T3_SRC" -eq 0 ] && [ "$T3_STC" -eq 0 ]; then
  note_pass "T3" "retries=999 warning=-50 alarm=99999 floor=500 smtpPort=0 idle=9999: status+selftest rc=0 (getters clamp)"
else
  note_fail "T3" "status_rc=$T3_SRC selftest_rc=$T3_STC tail: $(tail3)"
fi

# ---------- T4: invalid enum strings → defaults ----------
defaults write "$SUITE" notifyMethod "BOGUS-METHOD-XYZ" >/dev/null 2>&1
defaults write "$SUITE" alarmMode    "BOGUS-MODE-XYZ"   >/dev/null 2>&1
run_lidvero "$STATUS_TIMEOUT" status; T4_SRC=$RC; T4_SOUT="$OUT"
T4_MODE=$(echo "$T4_SOUT" | grep '^mode:' || true)
run_lidvero "$SELFTEST_TIMEOUT" selftest; T4_STC=$RC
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
  run_lidvero 10 probe "$addr"
  if crashed; then T5_OK=0; T5_DETAIL="$T5_DETAIL probe#$i TIMEOUT/CRASH rc=$RC"; fi
done
i=0
for addr in "ZZZ" "" "💥💥"; do
  i=$((i+1))
  run_lidvero 30 enroll "$addr"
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
run_lidvero "$STATUS_TIMEOUT" status; T6_SRC=$RC
run_lidvero "$SELFTEST_TIMEOUT" selftest; T6_STC=$RC
chmod 700 "$LOGDIR" 2>/dev/null
if [ "$T6_SRC" -eq 0 ] && [ "$T6_STC" -eq 0 ]; then
  note_pass "T6" "chmod 500 LIDVERO_LOG_DIR: status+selftest rc=0 (log failures swallowed); perms restored"
else
  note_fail "T6" "status_rc=$T6_SRC selftest_rc=$T6_STC tail: $(tail3)"
fi

# ---------- T7: missing log dir recreated ----------
rm -rf "$LOGDIR"
run_lidvero "$STATUS_TIMEOUT" status; T7_SRC=$RC
run_lidvero "$SELFTEST_TIMEOUT" selftest; T7_STC=$RC
if [ "$T7_SRC" -eq 0 ] && [ "$T7_STC" -eq 0 ] && [ -f "$LOGFILE" ]; then
  note_pass "T7" "rm -rf \$LIDVERO_LOG_DIR: recreated with events.jsonl on next run (selftest logging)"
else
  note_fail "T7" "status_rc=$T7_SRC selftest_rc=$T7_STC logfileExists=$([ -f "$LOGFILE" ] && echo yes || echo no) tail: $(tail3)"
fi

fi  # T0 gate

# ---------- Final gate: real suite + real log untouched, cleanup ----------
REAL_HASH_AFTER="$(real_hash)"
REAL_SUITE_HASH_AFTER="$(real_suite_hash)"
EVENTS_OK=1; events_intact || EVENTS_OK=0
cleanup_all
cleanup_note="chaos2 domain deleted (plist removed), logdir removed"
if [ "$(real_hash)" = "$REAL_HASH_BEFORE" ] && [ "$REAL_SUITE_HASH_AFTER" = "$REAL_SUITE_HASH_BEFORE" ] && [ "$EVENTS_OK" -eq 1 ]; then
  note_pass "FINAL" "real com.lidvero.app hash unchanged before=$REAL_HASH_BEFORE after=$REAL_HASH_AFTER; real suite defaults-export sha256 before=$REAL_SUITE_HASH_BEFORE after=$REAL_SUITE_HASH_AFTER; $EVENTS_NOTE; $cleanup_note"
else
  note_fail "FINAL" "REAL STATE CHANGED hashBefore=$REAL_HASH_BEFORE hashAfter=$REAL_HASH_AFTER suiteExportBefore=$REAL_SUITE_HASH_BEFORE suiteExportAfter=$REAL_SUITE_HASH_AFTER $EVENTS_NOTE"
fi

echo "== CHAOS-CONFIG SUMMARY: $PASS_N passed, $FAIL_N failed =="
[ "$FAIL_N" -eq 0 ]
