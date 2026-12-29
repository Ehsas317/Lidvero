# Project Overview

Lidvero (formerly Sentinel) is a native Swift AppKit menu-bar app for MacBook Pro M1 Pro (macOS 27.2, CLT-only build, no Xcode/SwiftUI macros).

## Promise
When the lid closes, Lidvero locks the screen, pages the owner's paired Samsung Galaxy S24 by its fixed Bluetooth Classic address, and escalates only on confirmed absence:
- FOUND → log, release sleep-hold, sleep Mac.
- NOT_FOUND → notify phone, 10s warning chime (unlock cancels), confirm page, then siren.
- UNKNOWN (BT off/permission/controller/watchdog/wake) → chime + notify + log + sleep. **UNKNOWN is never absent.**

## Non-goals (spec §2)
No Android app, no accounts/analytics/location/camera/mic, no continuous scan, no permanent Bluetooth connection, brief lid-closed wakefulness only.

## Later: Windows
Windows detection design is future work — the valuable transferable core is the state machine, tri-state result, confirm-before-siren, queueing, and health model. Windows needs its own lid/power + Bluetooth Classic page implementation (WinRT/Bluetooth APIs differ); do not port blindly.
