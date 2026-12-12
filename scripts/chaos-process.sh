#!/usr/bin/env bash
# chaos-process.sh -- CHAOS MONKEY 1: process/state chaos for BAT (Mac-side only).
#
# Isolation (env, on EVERY BAT invocation -- $HOME does not isolate on macOS:
# NSHomeDirectory/cfprefsd resolve via the passwd home):
#   BAT_DEFAULTS_SUITE=com.bat.chaos1   (Settings.swift suite override; legacy
#                                        migration skipped when set)
#   BAT_LOG_DIR=/tmp/bat-chaos1-logs    (EventLog dir override -> events.jsonl)
# T0 gate must prove: chaos status "(not enrolled)", chaos1 suite has no
# phoneAddress, and real com.bat.app plist + real events.jsonl (+ pmset journal,
# not covered by BAT_LOG_DIR) hashes unchanged. If the gate fails, T1-T6 skip.
# A T7 guard re-checks the real hashes after all tests.
#
# HARD RULES: phone never touched (no adb/Bluetooth; probes use invalid addrs).
# No real defaults/Keychain writes: the only `defaults` writes are to the chaos
# suite (setup/cleanup `defaults delete com.bat.chaos1`). trap cleanup kills
# ONLY PIDs this script spawned. Repo writes: docs/CHAOS-PROCESS.md only.
#
# set -u only, intentionally NOT -e: chaos steps must not abort the harness.
set -u

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
cd "$REPO_ROOT" || exit 1

CHAOS_SUITE=com.bat.chaos1
CHAOS_LOG_DIR=/tmp/bat-chaos1-logs
REAL_HOME=$HOME
REAL_PLIST="$REAL_HOME/Library/Preferences/com.bat.app.plist"
REAL_EVENTS="$REAL_HOME/Library/Logs/BAT/events.jsonl"
REAL_JOURNAL="$REAL_HOME/Library/Logs/BAT/sleepdisabled-owned.json"
REPORT="$REPO_ROOT/docs/CHAOS-PROCESS.md"

# Binary: $BAT_BIN, else debug, else release (script never builds; run `swift build`).
BIN="${BAT_BIN:-}"
if [ -z "$BIN" ]; then
    if [ -x "$REPO_ROOT/.build/debug/BAT" ]; then BIN="$REPO_ROOT/.build/debug/BAT"
    elif [ -x "$REPO_ROOT/.build/release/BAT" ]; then BIN="$REPO_ROOT/.build/release/BAT"
    fi
fi

SPAWNED=()                 # PIDs spawned by this script (trap kills only these)
RESULTS=""                 # accumulated "T#<tab>STATUS<tab>detail" lines
EVIDENCE=""                # harvested bug evidence (embedded in report pre-cleanup)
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
    defaults delete "$CHAOS_SUITE" >/dev/null 2>&1   # chaos suite only, never com.bat.app
    case "$CHAOS_LOG_DIR" in                          # exact-path guard before rm -rf
        /tmp/bat-chaos1-logs) rm -rf "$CHAOS_LOG_DIR" ;;
        *) printf 'cleanup: refusing unexpected CHAOS_LOG_DIR=%s\n' "$CHAOS_LOG_DIR" >&2 ;;
    esac
}
trap cleanup EXIT

hash_of() {  # hash_of <path> -> sha256 hex or "absent"
    if [ -f "$1" ]; then shasum -a 256 "$1" | awk '{print $1}'; else printf 'absent'; fi
}

# Fresh chaos state (exact-path guard + chaos-suite delete for idempotent runs).
case "$CHAOS_LOG_DIR" in
    /tmp/bat-chaos1-logs) rm -rf "$CHAOS_LOG_DIR" ;;
    *) echo "refusing unexpected CHAOS_LOG_DIR=$CHAOS_LOG_DIR" >&2; exit 1 ;;
esac
defaults delete "$CHAOS_SUITE" >/dev/null 2>&1 || true
mkdir -p "$CHAOS_LOG_DIR/script-logs"
LOGDIR="$CHAOS_LOG_DIR/script-logs"

bat() { BAT_DEFAULTS_SUITE="$CHAOS_SUITE" BAT_LOG_DIR="$CHAOS_LOG_DIR" "$BIN" "$@"; }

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

# Spawn GUI (no args) under chaos env. python3 exec wrapper: bash backgrounds
# jobs with SIGINT ignored, and SIG_IGN survives exec; python installs a handler
# first, so after execv BAT inherits DEFAULT SIGINT (fair T5 SIGINT test).
spawn_gui() {  # spawn_gui <logfile> ; sets GUI_PID, registers in SPAWNED
    local log=$1
    BAT_DEFAULTS_SUITE="$CHAOS_SUITE" BAT_LOG_DIR="$CHAOS_LOG_DIR" \
        python3 -c 'import os,sys; os.execv(sys.argv[1],[sys.argv[1]])' "$BIN" >"$log" 2>&1 &
    GUI_PID=$!
    SPAWNED+=("$GUI_PID")
}

status_sane() {  # 0 iff chaos-env status exits 0 promptly and prints both headers
    run_timed 15 "$LOGDIR/status-check.txt" bat status
    [ "$TIMED_OUT" -eq 0 ] && [ "$EXIT_CODE" -eq 0 ] \
        && grep -q '^Phone added:' "$LOGDIR/status-check.txt" \
        && grep -q '^lid:' "$LOGDIR/status-check.txt"
}

# ----------------------------------------------------------------report writer
write_report() {
    local after_plist after_events after_journal mutated="no"
    after_plist=$(hash_of "$REAL_PLIST"); after_events=$(hash_of "$REAL_EVENTS")
    after_journal=$(hash_of "$REAL_JOURNAL")
    { [ "$after_plist" != "$REAL_HASH_BEFORE" ] || [ "$after_events" != "$REAL_HASH_BEFORE_EVENTS" ] \
        || [ "$after_journal" != "$REAL_JOURNAL_BEFORE" ]; } \
        && mutated="YES - real UserDefaults/events/journal changed during run (see T7)"
    {
        printf '# CHAOS-PROCESS -- Chaos Monkey 1 (process/state chaos, Mac-side)\n\n'
        printf -- '- Date (UTC): %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf -- '- Binary: `%s`\n' "${BIN:-<none found>}"
        printf -- '- Isolation: `BAT_DEFAULTS_SUITE=%s BAT_LOG_DIR=%s` on every BAT invocation\n' "$CHAOS_SUITE" "$CHAOS_LOG_DIR"
        printf -- '- Pre-existing BAT processes at start: %s (`pgrep -x BAT`)\n' "$PRE_BAT"
        printf -- '- Real state mutated during run: %s\n' "$mutated"
        printf -- '- Real plist sha256 before/after: `%s` / `%s`\n' "$REAL_HASH_BEFORE" "$after_plist"
        printf -- '- Real events sha256 before/after: `%s` / `%s`\n' "$REAL_HASH_BEFORE_EVENTS" "$after_events"
        printf -- '- Real pmset journal before/after: `%s` / `%s`\n' "$REAL_JOURNAL_BEFORE" "$after_journal"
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
        printf '## How to run\n\n`swift build` once, then `scripts/chaos-process.sh` (optional override: `BAT_BIN=<path>`). '
        printf 'Trap cleanup kills only spawned PIDs, `defaults delete %s`, and removes `%s`.\n' "$CHAOS_SUITE" "$CHAOS_LOG_DIR"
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
REAL_JOURNAL_BEFORE=$(hash_of "$REAL_JOURNAL")
PRE_BAT=$(pgrep -x BAT 2>/dev/null | wc -l | tr -d ' ')
printf 'CHAOS MONKEY 1 -- binary: %s (pre-existing BAT pids: %s)\n' "${BIN:-<none>}" "$PRE_BAT"

GATE_DETAIL="not run"; BUG_DETAIL="none recorded"; GATE_OK=0

if [ -z "$BIN" ] || [ ! -x "$BIN" ]; then
    record T0 FAIL "no BAT binary found (looked in \$BAT_BIN, .build/debug/BAT, .build/release/BAT); run 'swift build' first"
    GATE_DETAIL="FAIL: binary missing."
    BUG_DETAIL="Repro: missing binary, run scripts/chaos-process.sh -> T0 FAIL as designed. Not a BAT bug."
else
    # ---- T0 isolation gate ----------------------------------------------------
    run_timed 15 "$LOGDIR/gate-status.txt" bat status
    gate_out=$(cat "$LOGDIR/gate-status.txt" 2>/dev/null | tr '\n' ';')
    gate_problems=""
    [ "$TIMED_OUT" -eq 1 ] && gate_problems="${gate_problems}status timed out; "
    [ "$EXIT_CODE" -ne 0 ] && gate_problems="${gate_problems}status exit=$EXIT_CODE; "
    grep -q '(not enrolled)' "$LOGDIR/gate-status.txt" 2>/dev/null \
        || gate_problems="${gate_problems}chaos status did NOT show '(not enrolled)'; "
    chaos_phone=$(defaults read "$CHAOS_SUITE" phoneAddress 2>/dev/null || true)
    [ -n "$chaos_phone" ] \
        && gate_problems="${gate_problems}chaos1 suite already has phoneAddress='$chaos_phone' (not fresh/separate); "
    [ "$(hash_of "$REAL_PLIST")" != "$REAL_HASH_BEFORE" ] \
        && gate_problems="${gate_problems}real com.bat.app.plist hash changed during chaos status; "
    [ "$(hash_of "$REAL_EVENTS")" != "$REAL_HASH_BEFORE_EVENTS" ] \
        && gate_problems="${gate_problems}real events.jsonl hash changed during chaos status; "
    [ "$(hash_of "$REAL_JOURNAL")" != "$REAL_JOURNAL_BEFORE" ] \
        && gate_problems="${gate_problems}real pmset journal changed during chaos status; "
    if [ -z "$gate_problems" ]; then
        GATE_OK=1
        record T0 PASS "env isolation holds: chaos status (not enrolled), chaos1 suite separate (no phoneAddress), real plist/events/journal hashes unchanged"
        GATE_DETAIL="PASS. Chaos-env \`status\` output: \`$gate_out\` Real plist/events/journal sha256 unchanged across the gate; \`defaults read $CHAOS_SUITE phoneAddress\` empty (suite separate from real \`com.bat.app\`)."
    else
        record T0 FAIL "ENV ISOLATION DOES NOT HOLD -> T1-T6 skipped. Problems: $gate_problems"
        GATE_DETAIL="FAIL: $gate_problems Chaos status output was: \`$gate_out\`"
        BUG_DETAIL="BUG (isolation): with BAT_DEFAULTS_SUITE=$CHAOS_SUITE BAT_LOG_DIR=$CHAOS_LOG_DIR, BAT status must show (not enrolled) and leave real files untouched. Repro: BAT_DEFAULTS_SUITE=$CHAOS_SUITE BAT_LOG_DIR=$CHAOS_LOG_DIR .build/debug/BAT status. Check Settings.swift suiteName/store + EventLog.fileURL overrides are in the built binary (swift build)."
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
    [ -n "$survivor" ] && kill -KILL "$survivor" 2>/dev/null
    if [ -n "$survivor" ]; then wait "$survivor" 2>/dev/null; fi
    sleep 1
    spawn_gui "$LOGDIR/t1-relaunch.log"; relaunch_pid=$GUI_PID
    sleep 2; alive "$relaunch_pid" || t1_ok=0
    status_sane || t1_ok=0
    pgrep_now=$(pgrep -x BAT 2>/dev/null | wc -l | tr -d ' ')
    if [ "$t1_ok" -eq 1 ]; then
        record T1 PASS "3 rapid GUI spawns -> 1 survivor (kill-9'd), losers exited:$loser_exits ; relaunch alive, status sane; pgrep BAT=$pgrep_now"
    else
        case "$loser_exits" in *":133"*)
            EVIDENCE="${EVIDENCE}BUG (GUI launch crash, deterministic): bare-binary GUI launch (BAT with no args; debug and release) exits 133 (SIGTRAP) within ~1s with empty stderr, every launch (T1: 0 of 3 spawns survive -- flock losers exit 0 'already running', spawn exits:$loser_exits; T5 GUI-not-alive; T6 noargs exit=133). Crash report ~/Library/Logs/DiagnosticReports/BAT-*.ips: EXC_BREAKPOINT/SIGTRAP, faulting frame swift_unknownObjectRelease in Engine.isOnACPower() (Engine.swift:742; suspected over-release: takeRetainedValue() on IOPSGetPowerSourceDescription result, which is borrowed/unowned unlike the two Copy-rule calls) via Engine.start() Engine.swift:71 <- AppDelegate.applicationDidFinishLaunching main.swift:274. Repro: BAT_DEFAULTS_SUITE=com.bat.chaos1 BAT_LOG_DIR=/tmp/bat-chaos1-logs timeout 5 .build/debug/BAT; echo \$? -> 133. CLI paths unaffected (selftest uses dryRun engines, skips Engine.start).
" ;;
        esac
        record T1 FAIL "survivors=$survivors (want 1), loser exits:$loser_exits, relaunch/status check failed; pgrep BAT=$pgrep_now logs=$LOGDIR/t1-gui*.log"
    fi
    kill -KILL "$relaunch_pid" 2>/dev/null; wait "$relaunch_pid" 2>/dev/null

    # T2: kill -9 during probe of a valid-format but nonexistent address
    BAT_DEFAULTS_SUITE="$CHAOS_SUITE" BAT_LOG_DIR="$CHAOS_LOG_DIR" \
        "$BIN" probe 00:11:22:33:44:55 >"$LOGDIR/t2-probe.log" 2>&1 &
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

    # T4: concurrent selftest x5 (3 rounds; corruption is intermittent)
    #     + JSONL validity of chaos events.jsonl
    t4_exits=""; t4_ok=1; round=1
    while [ $round -le 3 ]; do
        t4_pids=""; i=1
        while [ $i -le 5 ]; do
            bat selftest >"$LOGDIR/t4-r${round}-selftest-$i.txt" 2>&1 &
            t4_pids="$t4_pids $!"; i=$((i + 1))
        done
        for pid in $t4_pids; do
            if wait_timeout "$pid" 60; then t4_exits="$t4_exits r${round}/$pid:$WAIT_EXIT"; [ "$WAIT_EXIT" -eq 0 ] || t4_ok=0
            else t4_ok=0; t4_exits="$t4_exits r${round}/$pid:TIMEOUT"; kill -KILL "$pid" 2>/dev/null; fi
        done
        round=$((round + 1))
    done
    EVENTS="$CHAOS_LOG_DIR/events.jsonl"
    json_report="events.jsonl missing at $EVENTS"
    if [ -f "$EVENTS" ]; then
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
        BADLINE=$(EVENTS="$EVENTS" python3 -c '
import json,os
for line in open(os.environ["EVENTS"],encoding="utf-8",errors="replace"):
    s=line.strip()
    if not s: continue
    try: json.loads(s)
    except Exception: print(s[:240]); break' 2>/dev/null)
        if [ -n "$BADLINE" ]; then
            EVIDENCE="${EVIDENCE}BUG (concurrent events.jsonl corruption, intermittent): parallel selftests (3 rounds x 5) exit 0 but chaos events.jsonl has invalid JSON line(s): $json_report; first invalid line: \\\`$BADLINE\\\`. Cause: EventLog.log uses a per-process NSLock + FileHandle seekToEnd/write (not O_APPEND), so concurrent processes overwrite each other's line heads (splice). Repro: repeated rounds of 5x parallel BAT selftest under BAT_LOG_DIR, then python3 json.loads per line. Fix direction: O_APPEND single-write per line and/or inter-process flock.
"
        fi
    else t4_ok=0; fi
    if [ "$t4_ok" -eq 1 ]; then record T4 PASS "3 rounds x 5 parallel selftests done (exits:$t4_exits); chaos events.jsonl JSONL valid this run: $json_report (corruption is intermittent -- see Bugs if present)"
    else record T4 FAIL "parallel selftest (3 rounds x 5) exits:$t4_exits; $json_report; logs=$LOGDIR/t4-r*-selftest-*.txt"; fi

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
    record T1 SKIP "not run: isolation gate T0 failed"
    record T2 SKIP "not run: isolation gate T0 failed"
    record T3 SKIP "not run: isolation gate T0 failed"
    record T4 SKIP "not run: isolation gate T0 failed"
    record T5 SKIP "not run: isolation gate T0 failed"
    record T6 SKIP "not run: isolation gate T0 failed"
fi

# ---- T7: real-state guard (real files must be untouched by the whole run) ------
if [ "$(hash_of "$REAL_PLIST")" = "$REAL_HASH_BEFORE" ] \
    && [ "$(hash_of "$REAL_EVENTS")" = "$REAL_HASH_BEFORE_EVENTS" ] \
    && [ "$(hash_of "$REAL_JOURNAL")" = "$REAL_JOURNAL_BEFORE" ]; then
    record T7 PASS "real com.bat.app plist + real events.jsonl + pmset journal hashes unchanged across entire run"
else
    record T7 FAIL "REAL STATE MUTATED despite env isolation: plist $(hash_of "$REAL_PLIST") (was $REAL_HASH_BEFORE); events $(hash_of "$REAL_EVENTS") (was $REAL_HASH_BEFORE_EVENTS); journal $(hash_of "$REAL_JOURNAL") (was $REAL_JOURNAL_BEFORE)"
    [ "$BUG_DETAIL" = "none recorded" ] && BUG_DETAIL="BUG (isolation leak): real state changed during chaos run (see T7 hashes above). Repro: scripts/chaos-process.sh; compare sha256 of ~/Library/Preferences/com.bat.app.plist and ~/Library/Logs/BAT/events.jsonl before/after."
fi

if [ -n "$EVIDENCE" ]; then
    if [ "$BUG_DETAIL" = "none recorded" ]; then BUG_DETAIL="$EVIDENCE"; else BUG_DETAIL="${BUG_DETAIL}
${EVIDENCE}"; fi
fi

write_report
printf 'snapshot hashes: real plist %s -> %s ; real events %s -> %s ; journal %s -> %s\n' \
    "$REAL_HASH_BEFORE" "$(hash_of "$REAL_PLIST")" \
    "$REAL_HASH_BEFORE_EVENTS" "$(hash_of "$REAL_EVENTS")" \
    "$REAL_JOURNAL_BEFORE" "$(hash_of "$REAL_JOURNAL")"
exit "$OVERALL_FAIL"
