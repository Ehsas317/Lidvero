# Insomnia Study

Question: how does Insomnia (local clone `/Users/apple/Insomnia`) prevent sleep/work-stop after lid close, and what should BAT adopt?

Status: code-explorer dispatched 2026-12-12 (session ses_d953c777effeu55m1D7ubP80W0). Fill in when it returns:
- Exact mechanism(s) file:line: assertions / selector / pmset helper / other
- AC-plug + crash persistence handling
- License constraints
- Adopt/adapt/reject verdict for `LidSleep.swift`

BAT baseline to beat: selector-12 pre-arm + reset-on-launch + reapply-on-power/wake + watchdog + sleepnow.
