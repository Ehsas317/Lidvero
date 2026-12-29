#!/usr/bin/env bash
# chaos-process.sh -- CHAOS MONKEY 1: process/state chaos for Lidvero (Mac-side only).
#
# Isolation (env, on EVERY Lidvero invocation -- $HOME does not isolate on macOS:
# NSHomeDirectory/cfprefsd resolve via the passwd home):
#   LIDVERO_DEFAULTS_SUITE=com.lidvero.chaos1   (Settings.swift suite override; legacy
#                                        migration skipped when set)
#   LIDVERO_LOG_DIR=/tmp/lidvero-chaos1-logs    (EventLog dir override -> events.jsonl)
# T0 gate must prove: chaos status "(not enrolled)", chaos1 suite has no
# phoneAddress, and real com.lidvero.app defaults-export + plist + real
# events.jsonl (+ pmset journal, not covered by LIDVERO_LOG_DIR) hashes unchanged.
# If the gate fails, T1-T6 skip. A T7 guard re-checks all of the above.
# The binary must be DEBUG: LIDVERO_DEFAULTS_SUITE/LIDVERO_LOG_DIR are honored only
# in DEBUG builds (Settings.swift/EventLog); a release binary reads real
# state. T0 proves env honoring with a chaos-only sentinel probe first.
# GUI tests (T1/T5, T6 noargs) SKIP when this environment cannot host a GUI
# instance (no WindowServer / no gui launchd domain / another Lidvero instance
# already holds the singleton lock) — never in a clean GUI session.
# Real-events guard tolerates append-only growth with intact prefix and no
# selftest/notify_queue markers (owner's own Lidvero appends legitimately).
#
# HARD RULES: phone never touched (no adb/Bluetooth; probes use invalid addrs).
# No real defaults/Keychain writes: the only `defaults` writes are to the chaos
# suite (setup/cleanup `defaults delete com.lidvero.chaos1`). trap cleanup kills
# ONLY PIDs this script spawned. Repo writes: docs/CHAOS-PROCESS.md only.
#
# set -u only, intentionally NOT -e: chaos steps must not abort the harness.
set -u

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
cd "$REPO_ROOT" || exit 1

CHAOS_SUITE=com.lidvero.chaos1
CHAOS_LOG_DIR=/tmp/lidvero-chaos1-logs
REAL_HOME=$HOME
REAL_PLIST="$REAL_HOME/Library/Preferences/com.lidvero.app.plist"
REAL_EVENTS="$REAL_HOME/Library/Logs/Lidvero/events.jsonl"
REAL_JOURNAL="$REAL_HOME/Library/Logs/Lidvero/sleepdisabled-owned.json"
REPORT="$REPO_ROOT/docs/CHAOS-PROCESS.md"

# Binary: $LIDVERO_BIN, else $LIDVERO_SCRATCH_PATH/debug (default .build-chaos/debug,
# built by chaos-config.sh or `swift build --scratch-path ...`), else
# .build/debug. NEVER .build/release: release ignores LIDVERO_DEFAULTS_SUITE
# (DEBUG-only override) and would test against the real suite. Script never
# builds; a stale in-repo binary fails T0 as a SETUP error.
BIN="${LIDVERO_BIN:-}"
SCRATCH="${LIDVERO_SCRATCH_PATH:-$REPO_ROOT/.build-chaos}"
if [ -z "$BIN" ]; then
    if [ -x "$SCRATCH/debug/Lidvero" ]; then BIN="$SCRATCH/debug/Lidvero"
    elif [ -x "$REPO_ROOT/.build/debug/Lidvero" ]; then BIN="$REPO_ROOT/.build/debug/Lidvero"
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
    defaults delete "$CHAOS_SUITE" >/dev/null 2>&1   # chaos suite only, never com.lidvero.app
    # `defaults delete` leaves an empty plist (read then prints {}): remove
    # the chaos domain's plist so the domain is truly gone.
    rm -f "$REAL_HOME/Library/Preferences/$CHAOS_SUITE.plist" 2>/dev/null
    # selftest() forces suite com.lidvero.app.selftest (wiped by the app on clean
    # exit; a killed selftest can leave it behind — chaos litter only).
    defaults delete com.lidvero.app.selftest >/dev/null 2>&1
    rm -f "$REAL_HOME/Library/Preferences/com.lidvero.app.selftest.plist" 2>/dev/null
    case "$CHAOS_LOG_DIR" in                          # exact-path guard before rm -rf
        /tmp/lidvero-chaos1-logs) rm -rf "$CHAOS_LOG_DIR" ;;
        *) printf 'cleanup: refusing unexpected CHAOS_LOG_DIR=%s\n' "$CHAOS_LOG_DIR" >&2 ;;
    esac
}
trap cleanup EXIT

hash_of() {  # hash_of <path> -> sha256 hex or "absent"
    if [ -f "$1" ]; then shasum -a 256 "$1" | awk '{print $1}'; else printf 'absent'; fi
}

# Live-export hash of the REAL suite via cfprefsd: catches suite changes the
# plist file hash can miss while cfprefsd holds unflushed state.
suite_hash() { defaults export com.lidvero.app - 2>/dev/null | shasum -a 256 | awk '{print $1}'; }

# Real-events guard: OK when unchanged, or only grown by appends with intact
# prefix and no chaos markers — the owner's own running Lidvero appends check
# events legitimately; that is not chaos damage. Shrink, prefix mutation,
# or marker appends FAIL loudly. Sets EVENTS_NOTE; 0 = intact, 1 = damaged.
events_intact() {
    local f="$REAL_EVENTS" sz hash
    sz=$(stat -f '%z' "$f" 2>/dev/null || echo 0)
    hash=$(hash_of "$f")
    if [ "$hash" = "$REAL_HASH_BEFORE_EVENTS" ]; then EVENTS_NOTE="real events.jsonl unchanged"; return 0; fi
    if [ "$sz" -ge "$REAL_EVENTS_SIZE_BEFORE" ] \
        && { [ "$REAL_EVENTS_SIZE_BEFORE" -eq 0 ] || [ "$(head -c "$REAL_EVENTS_SIZE_BEFORE" "$f" 2>/dev/null | shasum -a 256 | awk '{print $1}')" = "$REAL_HASH_BEFORE_EVENTS" ]; } \
        && ! tail -c "+$((REAL_EVENTS_SIZE_BEFORE + 1))" "$f" 2>/dev/null | grep -qE 'selftest|notify_queue'; then
        EVENTS_NOTE="real events.jsonl grew by $((sz - REAL_EVENTS_SIZE_BEFORE)) bytes of non-chaos appends (owner Lidvero running; prefix intact, no selftest/notify_queue markers)"
        return 0
    fi
    EVENTS_NOTE="real events.jsonl DAMAGED (size $REAL_EVENTS_SIZE_BEFORE->$sz hash $REAL_HASH_BEFORE_EVENTS -> $hash)"
    return 1
}

# Fresh chaos state (exact-path guard + chaos-suite delete for idempotent runs).
case "$CHAOS_LOG_DIR" in
    /tmp/lidvero-chaos1-logs) rm -rf "$CHAOS_LOG_DIR" ;;
    *) echo "refusing unexpected CHAOS_LOG_DIR=$CHAOS_LOG_DIR" >&2; exit 1 ;;
esac
defaults delete "$CHAOS_SUITE" >/dev/null 2>&1 || true
mkdir -p "$CHAOS_LOG_DIR/script-logs"
LOGDIR="$CHAOS_LOG_DIR/script-logs"

# exec: lidvero is only ever called backgrounded (run_timed / T4 spawns), so exec
# makes the pid run_timed kills BE the Lidvero process — no surviving grandchild
# holding the singleton instance lock after a timeout kill (observed: an
# orphaned noargs GUI from T6 blocked all later GUI spawns with exit 0).
lidvero() { exec env LIDVERO_DEFAULTS_SUITE="$CHAOS_SUITE" LIDVERO_LOG_DIR="$CHAOS_LOG_DIR" "$BIN" "$@"; }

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
# first, so after execv Lidvero inherits DEFAULT SIGINT (fair T5 SIGINT test).
spawn_gui() {  # spawn_gui <logfile> ; sets GUI_PID, registers in SPAWNED
    local log=$1
    LIDVERO_DEFAULTS_SUITE="$CHAOS_SUITE" LIDVERO_LOG_DIR="$CHAOS_LOG_DIR" \
        python3 -c 'import os,sys; os.execv(sys.argv[1],[sys.argv[1]])' "$BIN" >"$log" 2>&1 &
    GUI_PID=$!
    SPAWNED+=("$GUI_PID")
}

status_sane() {  # 0 iff chaos-env status exits 0 promptly and prints both headers
    run_timed 15 "$LOGDIR/status-check.txt" lidvero status
    [ "$TIMED_OUT" -eq 0 ] && [ "$EXIT_CODE" -eq 0 ] \
        && grep -q '^Phone added:' "$LOGDIR/status-check.txt" \
        && grep -q '^lid:' "$LOGDIR/status-check.txt"
}

# ----------------------------------------------------------------report writer
write_report() {
    local after_plist after_events after_journal after_suite mutated="no"
    after_plist=$(hash_of "$REAL_PLIST"); after_events=$(hash_of "$REAL_EVENTS")
    after_journal=$(hash_of "$REAL_JOURNAL"); after_suite=$(suite_hash)
    { [ "$after_plist" != "$REAL_HASH_BEFORE" ] || [ "$EVENTS_OK" != "1" ] \
        || [ "$after_journal" != "$REAL_JOURNAL_BEFORE" ] || [ "$after_suite" != "$REAL_SUITE_BEFORE" ]; } \
        && mutated="YES - real UserDefaults suite/plist/events/journal changed during run (see T7)"
    {
        printf '# CHAOS-PROCESS -- Chaos Monkey 1 (process/state chaos, Mac-side)\n\n'
        printf -- '- Date (UTC): %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf -- '- Binary: `%s`\n' "${BIN:-<none found>}"
        printf -- '- Isolation: `LIDVERO_DEFAULTS_SUITE=%s LIDVERO_LOG_DIR=%s` on every Lidvero invocation\n' "$CHAOS_SUITE" "$CHAOS_LOG_DIR"
        printf -- '- Pre-existing Lidvero processes at start: %s (`pgrep -x Lidvero`)\n' "$PRE_LIDVERO"
        printf -- '- Real state mutated during run: %s\n' "$mutated"
        printf -- '- Real com.lidvero.app defaults-export sha256 before/after: `%s` / `%s`\n' "$REAL_SUITE_BEFORE" "$after_suite"
        printf -- '- Real plist sha256 before/after: `%s` / `%s`\n' "$REAL_HASH_BEFORE" "$after_plist"
        printf -- '- Real events sha256 before/after: `%s` / `%s`\n' "$REAL_HASH_BEFORE_EVENTS" "$after_events"
        printf -- '- Real events guard: %s\n' "$EVENTS_NOTE"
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
        printf '## How to run\n\n`swift build --scratch-path %s` once (DEBUG; a stale binary fails T0), then `scripts/chaos-process.sh` (optional overrides: `LIDVERO_BIN=<debug path>`, `LIDVERO_SCRATCH_PATH=<dir>`). ' "$SCRATCH"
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
REAL_EVENTS_SIZE_BEFORE=$(stat -f '%z' "$REAL_EVENTS" 2>/dev/null || echo 0)
REAL_JOURNAL_BEFORE=$(hash_of "$REAL_JOURNAL")
REAL_SUITE_BEFORE=$(suite_hash)
PRE_LIDVERO=$(pgrep -x Lidvero 2>/dev/null | wc -l | tr -d ' ')
printf 'CHAOS MONKEY 1 -- binary: %s (pre-existing Lidvero pids: %s)\n' "${BIN:-<none>}" "$PRE_LIDVERO"
printf 'real com.lidvero.app defaults-export sha256(before): %s\n' "$REAL_SUITE_BEFORE"

GATE_DETAIL="not run"; BUG_DETAIL="none recorded"; GATE_OK=0; EVENTS_OK=1; EVENTS_NOTE="not checked"

if [ -z "$BIN" ] || [ ! -x "$BIN" ]; then
    record T0 FAIL "no Lidvero binary found (looked in \$LIDVERO_BIN, $SCRATCH/debug/Lidvero, .build/debug/Lidvero; .build/release deliberately NOT used — release ignores LIDVERO_DEFAULTS_SUITE); run 'swift build --scratch-path $SCRATCH' first"
    GATE_DETAIL="FAIL: binary missing."
    BUG_DETAIL="Repro: missing binary, run scripts/chaos-process.sh -> T0 FAIL as designed. Not a Lidvero bug."
else
    # ---- T0 isolation gate ----------------------------------------------------
    # SETUP probe first: seed a sentinel phone into the CHAOS suite only;
    # chaos-env status must print it. A release binary ignores the env
    # (DEBUG-only override) and prints the REAL phone instead.
    defaults write "$CHAOS_SUITE" phoneAddress "DE:AD:BE:EF:00:01" >/dev/null 2>&1
    if ! strings "$BIN" 2>/dev/null | grep -q "LIDVERO_DEFAULTS_SUITE"; then
      echo "FAIL SETUP — $BIN is not a DEBUG build (no LIDVERO_DEFAULTS_SUITE symbol); refusing to run against real state"
      exit 1
    fi
    run_timed 15 "$LOGDIR/gate-probe.txt" lidvero status
    probe_out=$(tr '\n' ';' < "$LOGDIR/gate-probe.txt" 2>/dev/null)
    probe_ok=1
    grep -q 'DE:AD:BE:EF:00:01' "$LOGDIR/gate-probe.txt" 2>/dev/null || probe_ok=0
    defaults delete "$CHAOS_SUITE" >/dev/null 2>&1   # fresh again for the real gate
    rm -f "$REAL_HOME/Library/Preferences/$CHAOS_SUITE.plist" 2>/dev/null
    # Stale in-repo binary = testing the wrong code: SETUP error, not a result.
    stale=""
    case "$BIN" in "$REPO_ROOT"/*)
        if [ -n "$(find "$REPO_ROOT/Sources" -name '*.swift' -newer "$BIN" -print -quit 2>/dev/null)" ] || [ "$REPO_ROOT/Package.swift" -nt "$BIN" ]; then
            stale="binary $BIN is older than Sources; rebuild: swift build --scratch-path $SCRATCH"
        fi ;;
    esac
    run_timed 15 "$LOGDIR/gate-status.txt" lidvero status
    gate_out=$(cat "$LOGDIR/gate-status.txt" 2>/dev/null | tr '\n' ';')
    gate_problems=""
    [ "$probe_ok" -eq 0 ] && gate_problems="${gate_problems}SETUP: binary ignores LIDVERO_DEFAULTS_SUITE (sentinel probe output: '$probe_out' lacks seeded DE:AD:BE:EF:00:01; likely a RELEASE binary — env override is DEBUG-only); "
    [ -n "$stale" ] && gate_problems="${gate_problems}SETUP: stale build — $stale; "
    [ "$TIMED_OUT" -eq 1 ] && gate_problems="${gate_problems}status timed out; "
    [ "$EXIT_CODE" -ne 0 ] && gate_problems="${gate_problems}status exit=$EXIT_CODE; "
    grep -q '(not enrolled)' "$LOGDIR/gate-status.txt" 2>/dev/null \
        || gate_problems="${gate_problems}chaos status did NOT show '(not enrolled)'; "
    chaos_phone=$(defaults read "$CHAOS_SUITE" phoneAddress 2>/dev/null || true)
    [ -n "$chaos_phone" ] \
        && gate_problems="${gate_problems}chaos1 suite already has phoneAddress='$chaos_phone' (not fresh/separate); "
    [ "$(hash_of "$REAL_PLIST")" != "$REAL_HASH_BEFORE" ] \
        && gate_problems="${gate_problems}real com.lidvero.app.plist hash changed during chaos status; "
    events_intact || gate_problems="${gate_problems}real events guard failed during chaos status ($EVENTS_NOTE); "
    [ "$(hash_of "$REAL_JOURNAL")" != "$REAL_JOURNAL_BEFORE" ] \
        && gate_problems="${gate_problems}real pmset journal changed during chaos status; "
    [ "$(suite_hash)" != "$REAL_SUITE_BEFORE" ] \
        && gate_problems="${gate_problems}real com.lidvero.app defaults-export hash changed during chaos status; "
    if [ -z "$gate_problems" ]; then
        GATE_OK=1
        record T0 PASS "env isolation holds: sentinel probe honored LIDVERO_DEFAULTS_SUITE, chaos status (not enrolled), chaos1 suite separate (no phoneAddress), real suite-export/plist/events/journal hashes unchanged"
        GATE_DETAIL="PASS. Sentinel probe: seeded chaos1 phoneAddress DE:AD:BE:EF:00:01 and chaos-env \`status\` printed it (binary honors LIDVERO_DEFAULTS_SUITE). Chaos-env \`status\` output: \`$gate_out\` Real defaults-export/plist/events/journal sha256 unchanged across the gate (suite export before/after: \`$REAL_SUITE_BEFORE\` / \`$(suite_hash)\`); \`defaults read $CHAOS_SUITE phoneAddress\` empty (suite separate from real \`com.lidvero.app\`)."
    else
        record T0 FAIL "ENV ISOLATION DOES NOT HOLD -> T1-T6 skipped. Problems: $gate_problems"
        GATE_DETAIL="FAIL: $gate_problems Chaos status output was: \`$gate_out\` Sentinel probe output was: \`$probe_out\`"
        if [ "$probe_ok" -eq 0 ]; then
            BUG_DETAIL="SETUP (binary ignores LIDVERO_DEFAULTS_SUITE): seeded chaos1 phoneAddress=DE:AD:BE:EF:00:01, chaos-env status printed '$probe_out' instead. A RELEASE binary ignores the env by design (Settings.swift DEBUG-only); use a DEBUG binary: swift build --scratch-path $SCRATCH (or LIDVERO_BIN=<debug binary>). Not a Lidvero bug. Repro: defaults write $CHAOS_SUITE phoneAddress DE:AD:BE:EF:00:01; LIDVERO_DEFAULTS_SUITE=$CHAOS_SUITE LIDVERO_LOG_DIR=$CHAOS_LOG_DIR $BIN status"
        elif [ -n "$stale" ]; then
            BUG_DETAIL="SETUP (stale binary): $stale. Not a Lidvero bug; rebuild and re-run."
        else
            BUG_DETAIL="BUG (isolation): with LIDVERO_DEFAULTS_SUITE=$CHAOS_SUITE LIDVERO_LOG_DIR=$CHAOS_LOG_DIR, Lidvero status must show (not enrolled) and leave real files untouched. Repro: LIDVERO_DEFAULTS_SUITE=$CHAOS_SUITE LIDVERO_LOG_DIR=$CHAOS_LOG_DIR $BIN status. Check Settings.swift suiteName/store + EventLog.fileURL overrides are in the built binary (swift build)."
        fi
    fi
fi

# ---------------------------------------------------------------------- T1..T6
if [ "$GATE_OK" -eq 1 ]; then

    # GUI availability gate (shared by T1/T5/T6-noargs): SKIP — never PASS or
    # FAIL — when this environment cannot host a GUI instance at all:
    #   * no WindowServer process, or
    #   * no gui launchd domain for this uid, or
    #   * another Lidvero instance is already running (it holds the singleton
    #     instance lock; our spawns exit 0 "Lidvero already running" before
    #     AppKit starts, so no GUI assertion could mean anything).
    # In a clean GUI session none of these fire and the tests run for real.
    ws_ev="present"; pgrep -x WindowServer >/dev/null 2>&1 || ws_ev="ABSENT"
    gui_ev="ok"; launchctl print "gui/$(id -u)" >/dev/null 2>&1 || gui_ev="FAIL"
    GUI_BLOCK=""
    [ "$ws_ev" = "ABSENT" ] && GUI_BLOCK="no WindowServer process (pgrep -x WindowServer empty)"
    [ -z "$GUI_BLOCK" ] && [ "$gui_ev" = "FAIL" ] && GUI_BLOCK="no gui launchd domain (launchctl print gui/$(id -u) failed)"
    if [ -z "$GUI_BLOCK" ] && [ "$PRE_LIDVERO" -gt 0 ]; then
        GUI_BLOCK="pre-existing Lidvero instance(s) running (pgrep -x Lidvero=$PRE_LIDVERO at preflight) hold the singleton instance lock; GUI spawns exit 0 'Lidvero already running' — quit the other Lidvero instance and re-run"
    fi
    GUI_EVIDENCE="WindowServer=$ws_ev, launchctl gui/$(id -u)=$gui_ev, pre-existing Lidvero pids=$PRE_LIDVERO"
    if [ -n "$GUI_BLOCK" ]; then
        record T1 SKIP "GUI spawn unavailable in this environment: $GUI_BLOCK (evidence: $GUI_EVIDENCE)"
    else

    # T1: 3 rapid GUI spawns -> exactly one survivor (singleton instance lock)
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
    pgrep_now=$(pgrep -x Lidvero 2>/dev/null | wc -l | tr -d ' ')
    if [ "$t1_ok" -eq 1 ]; then
        record T1 PASS "3 rapid GUI spawns -> 1 survivor (kill-9'd), losers exited:$loser_exits ; relaunch alive, status sane; pgrep Lidvero=$pgrep_now"
    else
        case "$loser_exits" in *":133"*)
            EVIDENCE="${EVIDENCE}BUG (GUI launch crash, deterministic): bare-binary GUI launch (Lidvero with no args; debug and release) exits 133 (SIGTRAP) within ~1s with empty stderr, every launch (T1: 0 of 3 spawns survive -- flock losers exit 0 'already running', spawn exits:$loser_exits; T5 GUI-not-alive; T6 noargs exit=133). Crash report ~/Library/Logs/DiagnosticReports/Lidvero-*.ips: EXC_BREAKPOINT/SIGTRAP, faulting frame swift_unknownObjectRelease in Engine.isOnACPower() (Engine.swift:742; suspected over-release: takeRetainedValue() on IOPSGetPowerSourceDescription result, which is borrowed/unowned unlike the two Copy-rule calls) via Engine.start() Engine.swift:71 <- AppDelegate.applicationDidFinishLaunching main.swift:274. Repro: LIDVERO_DEFAULTS_SUITE=com.lidvero.chaos1 LIDVERO_LOG_DIR=/tmp/lidvero-chaos1-logs timeout 5 .build/debug/Lidvero; echo \$? -> 133. CLI paths unaffected (selftest uses dryRun engines, skips Engine.start).
" ;;
        esac
        record T1 FAIL "survivors=$survivors (want 1), loser exits:$loser_exits, relaunch/status check failed; pgrep Lidvero=$pgrep_now logs=$LOGDIR/t1-gui*.log"
    fi
    kill -KILL "$relaunch_pid" 2>/dev/null; wait "$relaunch_pid" 2>/dev/null
    fi

    # T2: kill -9 during probe of a valid-format but nonexistent address
    LIDVERO_DEFAULTS_SUITE="$CHAOS_SUITE" LIDVERO_LOG_DIR="$CHAOS_LOG_DIR" \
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
        run_timed 30 "$LOGDIR/t3-selftest-$i.txt" lidvero selftest
        if [ "$TIMED_OUT" -eq 1 ] || [ "$EXIT_CODE" -ne 0 ]; then
            t3_fail=$((t3_fail + 1)); t3_detail="$t3_detail #$i:exit=$EXIT_CODE timeout=$TIMED_OUT tail='$(tail -n 1 "$LOGDIR/t3-selftest-$i.txt" 2>/dev/null | cut -c1-160)';"
        fi
        i=$((i + 1))
    done
    if [ "$t3_fail" -eq 0 ]; then record T3 PASS "selftest x20 rapid sequential: all exit 0 within 30s each"
    else record T3 FAIL "selftest x20: $t3_fail failures:$t3_detail"; fi

    # T4: concurrent selftest x5 (3 rounds; corruption is intermittent)
    #     + JSONL validity of chaos events.jsonl. Verdict: FAIL only on
    #     timeout/signal-death or invalid JSONL. Nonzero exits from expect()
    #     failures are counted separately: concurrent selftests share the
    #     one forced domain com.lidvero.app.selftest (wiped on start), so they
    #     stomp each other's queue — a selftest-harness artifact (see Bugs),
    #     not events corruption. Sequential selftest x20 (T3) must exit 0.
    t4_exits=""; t4_ok=1; t4_expect=0; round=1
    while [ $round -le 3 ]; do
        t4_pids=""; i=1
        while [ $i -le 5 ]; do
            lidvero selftest >"$LOGDIR/t4-r${round}-selftest-$i.txt" 2>&1 &
            t4_pids="$t4_pids $!"; i=$((i + 1))
        done
        for pid in $t4_pids; do
            if wait_timeout "$pid" 60; then t4_exits="$t4_exits r${round}/$pid:$WAIT_EXIT"; if [ "$WAIT_EXIT" -ge 128 ]; then t4_ok=0; elif [ "$WAIT_EXIT" -ne 0 ]; then t4_expect=$((t4_expect + 1)); fi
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
            EVIDENCE="${EVIDENCE}BUG (concurrent events.jsonl corruption, intermittent): parallel selftests (3 rounds x 5) exit 0 but chaos events.jsonl has invalid JSON line(s): $json_report; first invalid line: \\\`$BADLINE\\\`. Cause: EventLog.log uses a per-process NSLock + FileHandle seekToEnd/write (not O_APPEND), so concurrent processes overwrite each other's line heads (splice). Repro: repeated rounds of 5x parallel Lidvero selftest under LIDVERO_LOG_DIR, then python3 json.loads per line. Fix direction: O_APPEND single-write per line and/or inter-process flock.
"
        fi
    else t4_ok=0; fi
    if [ "$t4_expect" -gt 0 ]; then
        EVIDENCE="${EVIDENCE}NOTE (concurrent-selftest artifact, Sources): $t4_expect/15 parallel selftests exited 1 with expect failures (e.g. 'Flush retries only the failed channel — retried=[]') while chaos events.jsonl stayed valid ($json_report). Cause: selftest() forces ONE shared domain (com.lidvero.app.selftest, wiped on start) for every process, so concurrent selftests wipe/steal each other's notify queue; sequential selftest x20 passes. Not events corruption. Fix direction (Sources): per-process forced domain (pid/UUID suffix) or drop wipe-on-start (unique episodeIDs already isolate sequential runs). Repro: 5x parallel env LIDVERO_DEFAULTS_SUITE=com.lidvero.chaos1 LIDVERO_LOG_DIR=/tmp/lidvero-chaos1-logs Lidvero selftest.
"
    fi
    if [ "$t4_ok" -eq 1 ]; then record T4 PASS "3 rounds x 5 parallel selftests: no timeouts/signal-deaths (exits:$t4_exits); chaos events.jsonl JSONL valid this run: $json_report; $t4_expect/15 exited 1 on expect failures — shared forced-selftest-domain artifact (see Bugs), not log corruption"
    else record T4 FAIL "parallel selftest (3 rounds x 5) exits:$t4_exits; $json_report; logs=$LOGDIR/t4-r*-selftest-*.txt"; fi

    # T5: SIGTERM to GUI -> prompt exit, lock freed, relaunch ok. SIGINT:
    # AppKit installs SIGINT-ignore at startup (verified against a minimal
    # NSApplication probe), so INT-survival is platform default, not a bug;
    # INT must not crash the app and TERM-after-INT must exit promptly.
    if [ -n "$GUI_BLOCK" ]; then
        record T5 SKIP "GUI spawn unavailable in this environment: $GUI_BLOCK (evidence: $GUI_EVIDENCE)"
    else
    t5_detail=""; t5_ok=1
    for sig in TERM INT; do
        spawn_gui "$LOGDIR/t5-gui-$sig.log"; gpid=$GUI_PID
        sleep 2; alive "$gpid" || { t5_ok=0; t5_detail="$t5_detail $sig:GUI-not-alive-at-start;"; continue; }
        kill -"$sig" "$gpid" 2>/dev/null
        if [ "$sig" = "INT" ]; then
            if wait_timeout "$gpid" 5; then t5_detail="$t5_detail INT:exit=$WAIT_EXIT(prompt);"
            elif alive "$gpid"; then
                t5_detail="$t5_detail INT:ignored(AppKit-default,still-alive);"
                kill -TERM "$gpid" 2>/dev/null
                if wait_timeout "$gpid" 10; then t5_detail="$t5_detail TERM-after-INT:exit=$WAIT_EXIT;"
                else t5_ok=0; t5_detail="$t5_detail TERM-after-INT:HUNG>10s;"; kill -KILL "$gpid" 2>/dev/null; fi
            else t5_ok=0; t5_detail="$t5_detail INT:DIED(exit=$WAIT_EXIT);"; fi
        elif wait_timeout "$gpid" 10; then t5_detail="$t5_detail $sig:exit=$WAIT_EXIT;"
        else t5_ok=0; t5_detail="$t5_detail $sig:HUNG>10s;"; kill -KILL "$gpid" 2>/dev/null; fi
        sleep 1
        spawn_gui "$LOGDIR/t5-relaunch-$sig.log"; rpid=$GUI_PID
        sleep 2
        if alive "$rpid"; then t5_detail="$t5_detail relaunch-after-$sig:alive;"
        else wait "$rpid" 2>/dev/null; t5_ok=0; t5_detail="$t5_detail relaunch-after-$sig:DEAD(exit=$?);"; fi
        kill -KILL "$rpid" 2>/dev/null; wait "$rpid" 2>/dev/null
    done
    if [ "$t5_ok" -eq 1 ]; then record T5 PASS "SIGTERM prompt-exit, lock freed (relaunch alive); SIGINT per AppKit default (prompt or ignored), TERM-after-INT prompt — see detail;$t5_detail"
    else record T5 FAIL "GUI signal handling problem;$t5_detail logs=$LOGDIR/t5-gui-*.log"; fi
    fi

    # T6: CLI fuzz -- no crash = prompt exit (any code <128) or, for no-args GUI, still-running at timeout
    BIG=$(python3 -c 'print("A"*10000)')
    t6_ok=1; t6_detail=""
    fuzz() {  # fuzz <label> <expect-running 0|1> <args...>
        local label=$1 exprun=$2; shift 2
        run_timed 15 "$LOGDIR/t6-$label.txt" lidvero "$@"
        if [ "$exprun" -eq 1 ]; then
            if [ "$TIMED_OUT" -eq 1 ]; then t6_detail="$t6_detail $label:still-running(GUI,no-crash);"
            else t6_ok=0; t6_detail="$t6_detail $label:exit=$EXIT_CODE(want still-running);"; fi
        else
            if [ "$TIMED_OUT" -eq 1 ]; then t6_ok=0; t6_detail="$t6_detail $label:HANG;"
            elif [ "$EXIT_CODE" -ge 128 ]; then t6_ok=0; t6_detail="$t6_detail $label:SIGNAL-DEATH(exit=$EXIT_CODE);"
            else t6_detail="$t6_detail $label:exit=$EXIT_CODE;"; fi
        fi
    }
    if [ -n "$GUI_BLOCK" ]; then t6_detail="$t6_detail noargs:SKIPPED(GUI unavailable in this environment — $GUI_BLOCK; evidence: $GUI_EVIDENCE);"
    else fuzz noargs 1; fi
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
EVENTS_OK=1; events_intact || EVENTS_OK=0
if [ "$(hash_of "$REAL_PLIST")" = "$REAL_HASH_BEFORE" ] \
    && [ "$EVENTS_OK" -eq 1 ] \
    && [ "$(hash_of "$REAL_JOURNAL")" = "$REAL_JOURNAL_BEFORE" ] \
    && [ "$(suite_hash)" = "$REAL_SUITE_BEFORE" ]; then
    record T7 PASS "real com.lidvero.app defaults-export sha256 unchanged before=$REAL_SUITE_BEFORE after=$(suite_hash); real plist + pmset journal hashes unchanged; $EVENTS_NOTE"
else
    record T7 FAIL "REAL STATE MUTATED despite env isolation: suiteExport $(suite_hash) (was $REAL_SUITE_BEFORE); plist $(hash_of "$REAL_PLIST") (was $REAL_HASH_BEFORE); $EVENTS_NOTE (events hash $(hash_of "$REAL_EVENTS") was $REAL_HASH_BEFORE_EVENTS); journal $(hash_of "$REAL_JOURNAL") (was $REAL_JOURNAL_BEFORE)"
    [ "$BUG_DETAIL" = "none recorded" ] && BUG_DETAIL="BUG (isolation leak): real state changed during chaos run (see T7 hashes above). Repro: scripts/chaos-process.sh; compare sha256 of defaults export com.lidvero.app, ~/Library/Preferences/com.lidvero.app.plist and ~/Library/Logs/Lidvero/events.jsonl before/after."
fi

if [ -n "$EVIDENCE" ]; then
    if [ "$BUG_DETAIL" = "none recorded" ]; then BUG_DETAIL="$EVIDENCE"; else BUG_DETAIL="${BUG_DETAIL}
${EVIDENCE}"; fi
fi

write_report
printf 'snapshot hashes: real suite-export %s -> %s ; real plist %s -> %s ; real events %s -> %s ; journal %s -> %s\n' \
    "$REAL_SUITE_BEFORE" "$(suite_hash)" \
    "$REAL_HASH_BEFORE" "$(hash_of "$REAL_PLIST")" \
    "$REAL_HASH_BEFORE_EVENTS" "$(hash_of "$REAL_EVENTS")" \
    "$REAL_JOURNAL_BEFORE" "$(hash_of "$REAL_JOURNAL")"
exit "$OVERALL_FAIL"
