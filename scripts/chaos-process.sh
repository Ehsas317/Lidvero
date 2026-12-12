#!/usr/bin/env bash
# chaos-process.sh -- CHAOS MONKEY 1: process/state chaos for BAT (Mac-side only).
#
# HARD RULES enforced by this script:
#  - Phone is never touched (no adb / Bluetooth toggles; probes use invalid addrs only).
#  - Every BAT process runs with HOME=/tmp/bat-chaos1-home (fake HOME).
#  - Isolation gate runs FIRST: `BAT status` under fake HOME must show "(not enrolled)"
#    AND the real ~/Library/Preferences/com.bat.app.plist hash must be unchanged.
#    If isolation does not hold, tests T1-T6 are SKIPPED (they would write real
#    UserDefaults + real ~/Library/Logs/BAT/events.jsonl) and the run FAILs.
#    Known macOS behavior (verified 2026-12-12): NSHomeDirectory() and the
#    cfprefsd-served suiteName defaults IGNORE $HOME, so the gate is expected
#    to FAIL until BAT gains a real isolation knob (env override / test user).
#  - trap cleanup kills ONLY PIDs this script spawned; no pkill/pgrep-kill.
#  - Repo writes: only docs/CHAOS-PROCESS.md (this run's report).
#
# set -u only, intentionally NOT -e: chaos steps must not abort the harness.
set -u

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
cd "$REPO_ROOT" || exit 1

FAKE_HOME=/tmp/bat-chaos1-home
REAL_HOME=$HOME
REAL_PLIST="$REAL_HOME/Library/Preferences/com.bat.app.plist"
REAL_EVENTS="$REAL_HOME/Library/Logs/BAT/events.jsonl"
REPORT="$REPO_ROOT/docs/CHAOS-PROCESS.md"

# Binary: $BAT_BIN, else debug, else release (script never builds; see report).
BIN="${BAT_BIN:-}"
if [ -z "$BIN" ]; then
    if [ -x "$REPO_ROOT/.build/debug/BAT" ]; then BIN="$REPO_ROOT/.build/debug/BAT"
    elif [ -x "$REPO_ROOT/.build/release/BAT" ]; then BIN="$REPO_ROOT/.build/release/BAT"
    fi
fi

SPAWNED=()                 # PIDs spawned by this script (trap kills only these)
RESULTS=""                 # accumulated "T#<tab>STATUS<tab>detail" lines
OVERALL_FAIL=0

record() {  # record <id> <PASS|FAIL|SKIP> <detail>
    printf '%s  %s  %s\n' "$2" "$1" "$3"
    RESULTS="${RESULTS}$1	$2	$3
"
    case "$2" in FAIL) OVERALL_FAIL=1 ;; esac
}

cleanup() {
    local pid
    for pid in "${SPAWNED[@]:-}"; do
        [ -n "$pid" ] && kill -TERM "$pid" 2>/dev/null
    done
    sleep 1
    for pid in "${SPAWNED[@]:-}"; do
        [ -n "$pid" ] && kill -KILL "$pid" 2>/dev/null
    done
    # Remove ONLY our fake HOME (exact-path guard; never a broader rm).
    case "$FAKE_HOME" in
        /tmp/bat-chaos1-home) rm -rf "$FAKE_HOME" ;;
        *) printf 'cleanup: refusing unexpected FAKE_HOME=%s\n' "$FAKE_HOME" >&2 ;;
    esac
}
trap cleanup EXIT

hash_of() {  # hash_of <path> -> sha256 hex or "absent"
    if [ -f "$1" ]; then shasum -a 256 "$1" | awk '{print $1}'; else printf 'absent'; fi
}

# Fresh fake HOME (exact-path guard before rm -rf).
case "$FAKE_HOME" in
    /tmp/bat-chaos1-home) rm -rf "$FAKE_HOME" ;;
    *) echo "refusing unexpected FAKE_HOME=$FAKE_HOME" >&2; exit 1 ;;
esac
mkdir -p "$FAKE_HOME/chaos-logs"
LOGDIR="$FAKE_HOME/chaos-logs"

bat() { HOME="$FAKE_HOME" "$BIN" "$@"; }   # every BAT run goes through here

TIMED_OUT=0; EXIT_CODE=0
run_timed() {  # run_timed <secs> <outfile> <cmd...> ; sets TIMED_OUT, EXIT_CODE
    local secs=$1 out=$2; shift 2
    TIMED_OUT=0; EXIT_CODE=0
    "$@" >"$out" 2>&1 &
    local pid=$! waited=0
    while kill -0 "$pid" 2>/dev/null; do
        sleep 1; waited=$((waited + 1))
        if [ "$waited" -ge "$secs" ]; then
            TIMED_OUT=1
            kill -TERM "$pid" 2>/dev/null; sleep 1; kill -KILL "$pid" 2>/dev/null
            break
        fi
    done
    wait "$pid" 2>/dev/null; EXIT_CODE=$?
}

wait_timeout() {  # wait_timeout <pid> <secs> -> 0 exited (WAIT_EXIT set), 1 still running
    local pid=$1 secs=$2 waited=0
    WAIT_EXIT=""
    while kill -0 "$pid" 2>/dev/null; do
        sleep 1; waited=$((waited + 1))
        [ "$waited" -ge "$secs" ] && return 1
    done
    wait "$pid" 2>/dev/null; WAIT_EXIT=$?
    return 0
}

alive() { kill -0 "$1" 2>/dev/null; }

# Spawn GUI (no args). python3 exec wrapper: bash backgrounds jobs with SIGINT
# ignored, and SIG_IGN survives exec; python installs a handler first, so after
# execv the BAT process inherits DEFAULT SIGINT (needed for a fair T5 SIGINT).
spawn_gui() {  # spawn_gui <logfile> ; sets GUI_PID, registers in SPAWNED
    local log=$1
    HOME="$FAKE_HOME" python3 -c 'import os,sys; os.execv(sys.argv[1],[sys.argv[1]])' "$BIN" >"$log" 2>&1 &
    GUI_PID=$!
    SPAWNED+=("$GUI_PID")
}

status_sane() {  # 0 iff fake-HOME status exits 0 promptly and prints both headers
    run_timed 15 "$LOGDIR/status-check.txt" bat status
    [ "$TIMED_OUT" -eq 0 ] && [ "$EXIT_CODE" -eq 0 ] \
        && grep -q '^Phone added:' "$LOGDIR/status-check.txt" \
        && grep -q '^lid:' "$LOGDIR/status-check.txt"
}

# ----------------------------------------------------------------report writer
write_report() {
    local after_plist after_events mutated="no"
    after_plist=$(hash_of "$REAL_PLIST"); after_events=$(hash_of "$REAL_EVENTS")
    { [ "$after_plist" != "$REAL_HASH_BEFORE" ] || [ "$after_events" != "$REAL_HASH_BEFORE_EVENTS" ]; } \
        && mutated="YES - real UserDefaults/events.jsonl changed during run (see hashes below)"
    {
        printf '# CHAOS-PROCESS -- Chaos Monkey 1 (process/state chaos, Mac-side)\n\n'
        printf -- '- Date (UTC): %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf -- '- Binary: `%s`\n' "${BIN:-<none found>}"
        printf -- '- Fake HOME: `%s` (created fresh, removed by trap on exit)\n' "$FAKE_HOME"
        printf -- '- Pre-existing BAT processes at start: %s (`pgrep -x BAT`)\n' "$PRE_BAT"
        printf -- '- Real state mutated during run: %s\n' "$mutated"
        printf -- '- Real plist sha256 before/after: `%s` / `%s`\n' "$REAL_HASH_BEFORE" "$after_plist"
        printf -- '- Real events sha256 before/after: `%s` / `%s`\n' "$REAL_HASH_BEFORE_EVENTS" "$after_events"
        printf -- '- Phone touched: **no** (no adb/Bluetooth; probes used invalid addresses only)\n\n'
        printf '## Isolation gate\n\n%s\n\n' "$GATE_DETAIL"
        printf '## Results\n\n| Test | Verdict | Detail |\n|---|---|---|\n'
        local id st det
        while IFS="$(printf '\t')" read -r id st det; do
            [ -n "$id" ] && printf '| %s | %s | %s |\n' "$id" "$st" "$det"
        done <<EOF2
$RESULTS
EOF2
        printf '\n## Bugs / repro\n\n%s\n\n' "$BUG_DETAIL"
        printf '## How to run\n\n`scripts/chaos-process.sh` (optional override: `BAT_BIN=<path>`). '
        printf 'Script spawns nothing unless the isolation gate passes; trap cleanup kills only its own PIDs and removes the fake HOME.\n'
    } > "$REPORT"
    printf '\n=== results table (also in docs/CHAOS-PROCESS.md) ===\n'
    printf '| Test | Verdict | Detail |\n|---|---|---|\n'
    local id st det
    while IFS="$(printf '\t')" read -r id st det; do
        [ -n "$id" ] && printf '| %s | %s | %s |\n' "$id" "$st" "$det"
    done <<EOF3
$RESULTS
EOF3
}

# ---------------------------------------------------------------------- preflight
REAL_HASH_BEFORE=$(hash_of "$REAL_PLIST")
REAL_HASH_BEFORE_EVENTS=$(hash_of "$REAL_EVENTS")
PRE_BAT=$(pgrep -x BAT 2>/dev/null | wc -l | tr -d ' ')
printf 'CHAOS MONKEY 1 -- binary: %s (pre-existing BAT pids: %s)\n' "${BIN:-<none>}" "$PRE_BAT"

GATE_DETAIL="not run"; BUG_DETAIL="none recorded"; GATE_OK=0

if [ -z "$BIN" ] || [ ! -x "$BIN" ]; then
    record T0 FAIL "no BAT binary found (looked in \$BAT_BIN, .build/debug/BAT, .build/release/BAT); run 'swift build' first"
    record T1-SKIP SKIP "binary missing"
    GATE_DETAIL="FAIL: binary missing."
    BUG_DETAIL="Repro: remove/rename .build/{debug,release}/BAT, run scripts/chaos-process.sh -> T0 FAIL as designed. Not a BAT bug."
else
    # ---- T0 isolation gate ----------------------------------------------------
    run_timed 15 "$LOGDIR/gate-status.txt" bat status
    gate_hash_after=$(hash_of "$REAL_PLIST")
    gate_out=$(cat "$LOGDIR/gate-status.txt" 2>/dev/null | tr '\n' ';')
    gate_problems=""
    [ "$TIMED_OUT" -eq 1 ] && gate_problems="${gate_problems}status timed out; "
    [ "$EXIT_CODE" -ne 0 ] && gate_problems="${gate_problems}status exit=$EXIT_CODE; "
    grep -q '(not enrolled)' "$LOGDIR/gate-status.txt" 2>/dev/null \
        || gate_problems="${gate_problems}fake-HOME status did NOT show '(not enrolled)' (real suite leaked through cfprefsd); "
    [ "$gate_hash_after" != "$REAL_HASH_BEFORE" ] \
        && gate_problems="${gate_problems}real com.bat.app.plist hash changed during fake-HOME status; "
    if [ -z "$gate_problems" ]; then
        GATE_OK=1
        record T0 PASS "isolation holds: fake-HOME status shows (not enrolled), real plist unchanged"
        GATE_DETAIL="PASS. Fake-HOME \`status\` showed \`(not enrolled)\`; real plist sha256 unchanged (\`$REAL_HASH_BEFORE\`)."
    else
        record T0 FAIL "ISOLATION DOES NOT HOLD -> T1-T6 skipped (running them would write real settings/logs). Problems: $gate_problems"
        GATE_DETAIL="FAIL: $gate_problems"
        GATE_DETAIL="${GATE_DETAIL}Fake-HOME status output was: \`$gate_out\` Root cause on this macOS: \`NSHomeDirectory()\` and cfprefsd suite defaults resolve via the passwd home, ignoring \$HOME (verified: HOME=/tmp/bat-chaos1-home swift -e prints NSHomeDirectory=/Users/apple and reads the real suite). EventLog path (\$HOME/Library/Logs/BAT via FileManager libraryDirectory) likewise resolves to the real home. No passwordless sudo for a test-user workaround."
        BUG_DETAIL="BUG (isolation, blocks chaos suite): with \`HOME=/tmp/bat-chaos1-home\`, \`BAT status\` prints the REAL enrolled phone from suite \`com.bat.app\` instead of \`(not enrolled)\`, and the fake HOME stays empty. Repro: (1) enrol/selftest once under real HOME so suite \`com.bat.app\` holds phoneAddress (selftest writes AA:BB:CC:DD:EE:FF, WARNING=1 etc.); (2) \`mkdir -p /tmp/bat-chaos1-home && HOME=/tmp/bat-chaos1-home .build/release/BAT status\` -> expected \`(not enrolled)\`, actual \`Phone added: AA:BB:CC:DD:EE:FF\`. Consequence: \`selftest\`/GUI under fake HOME would mutate the REAL suite and append to REAL ~/Library/Logs/BAT/events.jsonl. Fix direction (not applied, Sources untouched): honor an explicit env override (e.g. BAT_HOME / BAT_SUITE) for UserDefaults suite + EventLog dir, or document running under a dedicated macOS test user. Tests T1-T6 below are implemented but gated off until then."
    fi
fi

# ---------------------------------------------------------------------- T1..T6
if [ "$GATE_OK" -eq 1 ]; then

    # T1: 3 rapid GUI spawns -> exactly one survivor (flock /tmp/com.bat.app.lock)
    t1_pids=""; i=1
    while [ $i -le 3 ]; do spawn_gui "$LOGDIR/t1-gui$i.log"; t1_pids="$t1_pids $GUI_PID"; i=$((i + 1)); done
    sleep 3
    survivors=0; survivor=""; loser_exits=""
    for pid in $t1_pids; do
        if alive "$pid"; then survivors=$((survivors + 1)); survivor=$pid
        else wait "$pid" 2>/dev/null; loser_exits="$loser_exits $pid:$?"; fi
    done
    t1_ok=1
    [ "$survivors" -eq 1 ] || t1_ok=0
    # kill -9 survivor, relaunch, status sane
    [ -n "$survivor" ] && kill -KILL "$survivor" 2>/dev/null
    if [ -n "$survivor" ]; then wait "$survivor" 2>/dev/null; fi
    sleep 1
    spawn_gui "$LOGDIR/t1-relaunch.log"; relaunch_pid=$GUI_PID
    sleep 2; alive "$relaunch_pid" || t1_ok=0
    status_sane || t1_ok=0
    pgrep_now=$(pgrep -x BAT 2>/dev/null | wc -l | tr -d ' ')
    if [ $t1_ok -eq 1 ]; then
        record T1 PASS "3 rapid GUI spawns -> 1 survivor (kill-9'd), losers exited:$loser_exits ; relaunch alive, status sane; pgrep BAT=$pgrep_now"
    else
        record T1 FAIL "survivors=$survivors (want 1), loser exits:$loser_exits, relaunch/status check failed; pgrep BAT=$pgrep_now logs=$LOGDIR/t1-gui*.log"
    fi
    kill -KILL "$relaunch_pid" 2>/dev/null

    # T2: kill -9 during probe of a valid-format but nonexistent address
    HOME="$FAKE_HOME" "$BIN" probe 00:11:22:33:44:55 >"$LOGDIR/t2-probe.log" 2>&1 &
    t2_pid=$!; SPAWNED+=("$t2_pid")
    sleep 2; kill -KILL "$t2_pid" 2>/dev/null; wait "$t2_pid" 2>/dev/null; t2_exit=$?
    sleep 1
    if ! alive "$t2_pid" && status_sane; then
        record T2 PASS "kill -9 mid-probe (00:11:22:33:44:55) -> exit=$t2_exit, process gone (no orphan), next status sane"
    else
        record T2 FAIL "after kill -9: alive=$(alive "$t2_pid" && echo yes || echo no) exit=$t2_exit status_sane failed; log=$LOGDIR/t2-probe.log"
    fi

    # T3: rapid selftest x20 (30s timeout each, all must exit 0)
    t3_fail=0; t3_detail=""
    i=1
    while [ $i -le 20 ]; do
        run_timed 30 "$LOGDIR/t3-selftest-$i.txt" bat selftest
        if [ "$TIMED_OUT" -eq 1 ] || [ "$EXIT_CODE" -ne 0 ]; then
            t3_fail=$((t3_fail + 1)); t3_detail="$t3_detail #$i:exit=$EXIT_CODE timeout=$TIMED_OUT;"
        fi
        i=$((i + 1))
    done
    if [ "$t3_fail" -eq 0 ]; then record T3 PASS "selftest x20 rapid sequential: all exit 0 within 30s each"
    else record T3 FAIL "selftest x20: $t3_fail failures:$t3_detail"; fi

    # T4: concurrent selftest x5 + JSONL validity of fake-HOME events.jsonl
    t4_pids=""; t4_logs=""
    i=1
    while [ $i -le 5 ]; do
        bat selftest >"$LOGDIR/t4-selftest-$i.txt" 2>&1 &
        t4_pids="$t4_pids $!"; i=$((i + 1))
    done
    t4_exits=""; t4_ok=1
    for pid in $t4_pids; do
        if wait_timeout "$pid" 60; then t4_exits="$t4_exits $pid:$WAIT_EXIT"; [ "$WAIT_EXIT" -eq 0 ] || t4_ok=0
        else t4_ok=0; t4_exits="$t4_exits $pid:TIMEOUT"; kill -KILL "$pid" 2>/dev/null; fi
    done
    EVENTS=$(find "$FAKE_HOME" -name events.jsonl -type f 2>/dev/null | head -n 1)
    json_report="events.jsonl not found under fake HOME"
    if [ -n "$EVENTS" ]; then
        json_report=$(EVENTS="$EVENTS" python3 -c '
import json,os,sys
bad=total=0
for line in open(os.environ["EVENTS"],encoding="utf-8",errors="replace"):
    line=line.strip()
    if not line: continue
    total+=1
    try: json.loads(line)
    except Exception: bad+=1
print(f"{total} lines, {bad} invalid")
sys.exit(0 if bad==0 else 1)')
        [ $? -eq 0 ] || t4_ok=0
    else t4_ok=0; fi
    if [ "$t4_ok" -eq 1 ]; then record T4 PASS "5 parallel selftests done (exits:$t4_exits); events.jsonl JSONL valid: $json_report"
    else record T4 FAIL "parallel selftest exits:$t4_exits; $json_report (events under fake HOME: ${EVENTS:-none})"; fi

    # T5: SIGTERM then SIGINT to GUI -> prompt exit, lock freed, relaunch ok
    t5_detail=""; t5_ok=1
    for sig in TERM INT; do
        spawn_gui "$LOGDIR/t5-gui-$sig.log"; gpid=$GUI_PID
        sleep 2; alive "$gpid" || { t5_ok=0; t5_detail="$t5_detail $sig:GUI-not-alive-at-start;"; continue; }
        kill -"$sig" "$gpid" 2>/dev/null
        if wait_timeout "$gpid" 10; then t5_detail="$t5_detail $sig:exit=$WAIT_EXIT;"
        else t5_ok=0; t5_detail="$t5_detail $sig:HUNG>10s;"; kill -KILL "$gpid" 2>/dev/null; fi
        sleep 1
        spawn_gui "$LOGDIR/t5-relaunch-$sig.log"; rpid=$GUI_PID
        sleep 2
        if alive "$rpid"; then t5_detail="$t5_detail relaunch-after-$sig:alive;"
        else wait "$rpid" 2>/dev/null; t5_ok=0; t5_detail="$t5_detail relaunch-after-$sig:DEAD(exit=$?);"; fi
        kill -KILL "$rpid" 2>/dev/null; wait "$rpid" 2>/dev/null
    done
    if [ "$t5_ok" -eq 1 ]; then record T5 PASS "SIGTERM/SIGINT to GUI exit promptly, lock freed (relaunch alive each time);$t5_detail"
    else record T5 FAIL "GUI signal handling problem;$t5_detail logs=$LOGDIR/t5-gui-*.log"; fi

    # T6: CLI fuzz -- no crash = prompt exit (any code <128) or, for no-args GUI, still-running at timeout
    BIG=$(python3 -c 'print("A"*10000)')
    t6_ok=1; t6_detail=""
    fuzz() {  # fuzz <label> <expect-running 0|1> <args...>
        local label=$1 exprun=$2; shift 2
        run_timed 15 "$LOGDIR/t6-$label.txt" bat "$@"
        if [ "$exprun" -eq 1 ]; then
            if [ "$TIMED_OUT" -eq 1 ]; then t6_detail="$t6_detail $label:still-running(GUI,no-crash);"
            else t6_ok=0; t6_detail="$t6_detail $label:exit=$EXIT_CODE(want still-running);"; fi
        else
            if [ "$TIMED_OUT" -eq 1 ]; then t6_ok=0; t6_detail="$t6_detail $label:HANG;"
            elif [ "$EXIT_CODE" -ge 128 ]; then t6_ok=0; t6_detail="$t6_detail $label:SIGNAL-DEATH(exit=$EXIT_CODE);"
            else t6_detail="$t6_detail $label:exit=$EXIT_CODE;"; fi
        fi
    }
    fuzz noargs 1
    fuzz status-extra 0 status extra args here
    fuzz help-extra 0 --help garbage
    fuzz ssid-10k 0 ssid "$BIG"
    fuzz unknown-10k 0 "$BIG"
    fuzz unknown 0 definitely-not-a-command
    fuzz probe-empty 0 probe ""
    fuzz probe-noaddr 0 probe
    fuzz ssid 0 ssid
    fuzz status 0 status
    if [ "$t6_ok" -eq 1 ]; then record T6 PASS "fuzz args: no signal deaths, no hangs;$t6_detail"
    else record T6 FAIL "fuzz failures:$t6_detail logs=$LOGDIR/t6-*.txt"; fi

else
    record T1 SKIP "not run: isolation gate T0 failed (would touch real settings)"
    record T2 SKIP "not run: isolation gate T0 failed"
    record T3 SKIP "not run: isolation gate T0 failed (selftest writes real suite/logs under fake HOME)"
    record T4 SKIP "not run: isolation gate T0 failed (fake-HOME events.jsonl would be the real log)"
    record T5 SKIP "not run: isolation gate T0 failed (GUI Engine writes real suite/logs)"
    record T6 SKIP "not run: isolation gate T0 failed (status/ssid under fake HOME still read real suite; no-args case spawns GUI)"
fi

write_report
printf 'snapshot hashes: real plist %s -> %s ; real events %s -> %s\n' \
    "$REAL_HASH_BEFORE" "$(hash_of "$REAL_PLIST")" \
    "$REAL_HASH_BEFORE_EVENTS" "$(hash_of "$REAL_EVENTS")"
exit "$OVERALL_FAIL"
