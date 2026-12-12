#!/usr/bin/env bash
# gate-run.sh -- automated Gate A evidence harness for BAT (owner-run, M1 Pro + Galaxy S24)
#
# Full Gate A/B protocol: docs/MANUAL-QA.md (section 1 = Gate A, section 2 = Gate B).
# Read that first; this script only automates the probe run + evidence file + summary.
#
# GATE A (detection) -- pass bars, owner judges from the summary + evidence file:
#   beside     phone locked, <=0.5 m from Mac        PASS: >=19/20 FOUND, median time= <5s
#   idle30     locked, untouched 30+ min beside Mac  PASS: >=19/20 FOUND, median time= <5s
#   pocket     locked in zipped pocket/bag, <=1 m    PASS: >=19/20 FOUND, median time= <5s
#   nextroom   locked in next room (note m + walls)  RECORD ONLY: no pass/fail, count is evidence
#   outofrange phone Bluetooth ON, >=30 m away       PASS: 0/20 FOUND (exactly)
#   btoff      phone beside Mac, phone Bluetooth OFF PASS: 0/20 FOUND (exactly)
# GATE B (lid-close sleep hold) -- NOT run by this script; summary only (MANUAL-QA section 2):
#   "$BAT_BIN" probe <addr> lid, on battery, no external display, lid closed 60 s logging
#   every second with sound. PASS: all 60 lines, max timestamp gap <=2 s, beeps audible
#   throughout; repeat plugging/unplugging power mid-run. If Gate A or Gate B fails,
#   stop, record why, and do not enable the siren.
#
# Before every set: phone paired but NOT "Connected" to the Mac in the Mac Bluetooth
# list (an already-connected phone answers instantly and invalidates Gate A -- this
# script warns if it sees that line), Mac Bluetooth on, phone Bluetooth on (except
# btoff), phone locked at least 10 s before starting, do not touch the phone during
# the set. Terminal needs Bluetooth permission (MANUAL-QA section 0.2).
#
# Usage: scripts/gate-run.sh <bt-address> <condition> [trials] [delaySec]
#   <bt-address>  S24 Bluetooth address (Settings > About phone > Status > Bluetooth address)
#   <condition>   beside | idle30 | pocket | nextroom | outofrange | btoff
#   [trials]      expected trial count, recorded in the evidence file (default 20).
#                 The BAT probe itself always pages 20 times (~3 s apart); the summary
#                 always counts the lines actually in the evidence file, so a non-20
#                 value changes nothing in the run -- it is recorded for the logbook.
#   [delaySec]    seconds to wait before the first page, e.g. to carry the phone into
#                 the next room. Defaults per condition: nextroom 45, outofrange 120,
#                 all others 0. Pass 0 to start immediately.
#
# Binary detection, in order:
#   1. $BAT_BIN environment variable (if set)
#   2. ./.build/release/BAT
#   3. ./.build/release/Sentinel
#   4. /Applications/BAT.app/Contents/MacOS/BAT
# Stage-2 rename: the binary is being renamed Sentinel -> BAT, so pre-rename builds
# are still picked up at ./.build/release/Sentinel (checked after BAT, before /Applications).
#
# Output: probe output streamed (each line prefixed with a local timestamp) via tee to
#   ~/gateA-<condition>-<YYYYMMDD-HHMMSS>.txt
# After the run a summary is printed: FOUND / NO ANSWER counts, median of the FOUND
# time= values, the probe's own RESULT line, and an already-connected warning if seen.
# Exit code: 0 for every evidence run, even if the probe fails or the binary is missing
# (this is an evidence tool; the owner judges pass/fail -- never a killed run). Exit 2
# only for usage errors (missing/invalid argument). There is deliberately no errexit
# mode, so a probe failure can never kill the run before the summary.
#
# Example:
#   scripts/gate-run.sh aa-bb-cc-dd-ee-ff beside
#   scripts/gate-run.sh aa-bb-cc-dd-ee-ff nextroom 20 45

usage() {
    printf 'usage: %s <bt-address> <condition> [trials] [delaySec]\n' "$0" >&2
    printf '  <condition> one of: beside idle30 pocket nextroom outofrange btoff\n' >&2
    printf '  [trials]    expected trials recorded in evidence file (default 20; probe pages 20)\n' >&2
    printf '  [delaySec]  wait before first page (default: nextroom 45, outofrange 120, else 0)\n' >&2
    printf '  BAT_BIN env var overrides binary detection; see docs/MANUAL-QA.md section 1.\n' >&2
}

if [ "$#" -lt 2 ] || [ "$#" -gt 4 ]; then
    usage
    exit 2
fi

addr=$1
condition=$2
trials=${3:-20}
delay_sec=${4:-}

case "$condition" in
    beside|idle30|pocket|nextroom|outofrange|btoff) ;;
    *)
        printf 'gate-run: unknown condition: %s\n' "$condition" >&2
        usage
        exit 2
        ;;
esac

if ! [[ $trials =~ ^[0-9]+$ ]] || [ "$trials" -lt 1 ]; then
    printf 'gate-run: trials must be a positive integer, got: %s\n' "$trials" >&2
    usage
    exit 2
fi

# Default delay per condition (MANUAL-QA A4/A5 travel time); explicit arg overrides.
if [ -z "$delay_sec" ]; then
    case "$condition" in
        nextroom)   delay_sec=45 ;;
        outofrange) delay_sec=120 ;;
        *)          delay_sec=0 ;;
    esac
fi

if ! [[ $delay_sec =~ ^[0-9]+([.][0-9]+)?$ ]]; then
    printf 'gate-run: delaySec must be a non-negative number, got: %s\n' "$delay_sec" >&2
    usage
    exit 2
fi

# Binary detection: $BAT_BIN, else ./.build/release/BAT, else
# ./.build/release/Sentinel (stage-2 rename fallback), else the installed app.
bat_bin=""
if [ -n "${BAT_BIN:-}" ]; then
    bat_bin=$BAT_BIN
elif [ -x "./.build/release/BAT" ]; then
    bat_bin="./.build/release/BAT"
elif [ -x "./.build/release/Sentinel" ]; then
    bat_bin="./.build/release/Sentinel"
elif [ -x "/Applications/BAT.app/Contents/MacOS/BAT" ]; then
    bat_bin="/Applications/BAT.app/Contents/MacOS/BAT"
fi

stamp=$(date '+%Y%m%d-%H%M%S')
log_file="$HOME/gateA-${condition}-${stamp}.txt"

{
    printf 'gate-run.sh -- Gate A evidence run (docs/MANUAL-QA.md section 1)\n'
    printf 'started:    %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')"
    printf 'condition:  %s\n' "$condition"
    printf 'bt-address: %s\n' "$addr"
    printf 'trials:     %s requested (probe pages 20; summary counts actual lines)\n' "$trials"
    printf 'delaySec:   %s\n' "$delay_sec"
    printf 'binary:     %s\n' "${bat_bin:-(none found)}"
    printf 'evidence:   %s\n' "$log_file"
    printf 'pass bar:   beside/idle30/pocket answered >=19/20 median <5s; outofrange/btoff 0/20; nextroom record only (owner judges)\n'
} | tee "$log_file"

if [ -z "$bat_bin" ]; then
    printf 'ERROR: BAT binary not found. Searched: $BAT_BIN (unset), ./.build/release/BAT, ./.build/release/Sentinel, /Applications/BAT.app/Contents/MacOS/BAT. Set BAT_BIN or build/install BAT, then re-run.\n' \
        | tee -a "$log_file"
else
    if [ "$delay_sec" != "0" ]; then
        printf 'gate-run: waiting %ss before first page (move the phone now; Ctrl-C aborts)...\n' "$delay_sec" \
            | tee -a "$log_file"
        sleep "$delay_sec"
    fi
    printf '%s\n' '--- probe output (each line prefixed with local timestamp) ---' | tee -a "$log_file"
    "$bat_bin" probe "$addr" 2>&1 \
        | while IFS= read -r line || [ -n "$line" ]; do
              printf '[%s] %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$line"
          done \
        | tee -a "$log_file"
    probe_statuses=("${PIPESTATUS[@]}")
    if [ "${probe_statuses[0]:-0}" != "0" ]; then
        printf 'gate-run: WARNING probe exited with status %s (evidence above is preserved; owner judges)\n' "${probe_statuses[0]}" \
            | tee -a "$log_file"
    fi
fi

# Summary: counts + median parsed from the evidence file. Probe trial lines carry no
# other FOUND/NO ANSWER tokens, and header/summary text avoids those words, so plain
# line counts on the evidence file are exact. (FOUND pattern excludes NOT_FOUND.)
found_count=$(awk '/(^|[^A-Za-z_])FOUND([^A-Za-z_]|$)/ {c++} END {print c+0}' "$log_file")
no_answer_count=$(awk '/NO ANSWER/ {c++} END {print c+0}' "$log_file")
already_connected_count=$(grep -ci 'already connected' "$log_file" || true)
median=$(awk '/(^|[^A-Za-z_])FOUND([^A-Za-z_]|$)/ {
                  for (i = 1; i <= NF; i++)
                      if ($i ~ /^time=/) { v = $i; sub(/^time=/, "", v); sub(/s$/, "", v); print v }
              }' "$log_file" \
         | sort -n \
         | awk '{ a[NR] = $1 } END {
                    if (NR == 0) print "n/a"
                    else if (NR % 2 == 1) printf "%.2fs\n", a[(NR + 1) / 2]
                    else printf "%.2fs\n", (a[NR / 2] + a[NR / 2 + 1]) / 2
                }')
result_line=$(grep 'RESULT:' "$log_file" | tail -n 1 || true)

printf '\n=== Gate A summary: %s (evidence: %s) ===\n' "$condition" "$log_file"
printf 'FOUND lines:     %s\n' "$found_count"
printf 'NO ANSWER lines: %s\n' "$no_answer_count"
printf 'median time=:    %s (FOUND lines with a time= value)\n' "$median"
printf 'trials:          %s requested; %s trial lines in evidence file\n' "$trials" "$((found_count + no_answer_count))"
if [ -n "$result_line" ]; then
    printf 'probe line:      %s\n' "$result_line"
fi
case "$condition" in
    beside|idle30|pocket)
        printf 'pass bar:        >=19/20 FOUND and median time= <5s -- owner judges\n' ;;
    outofrange|btoff)
        printf 'pass bar:        0/20 FOUND -- owner judges\n' ;;
    nextroom)
        printf 'pass bar:        none (record only) -- owner judges\n' ;;
esac
if [ "$already_connected_count" -gt 0 ]; then
    printf 'WARNING: %s already-connected line(s) in evidence -- the phone was Connected to this Mac, which invalidates Gate A. Disconnect it in System Settings > Bluetooth and re-run; those trials do not count as evidence.\n' "$already_connected_count"
fi

exit 0
