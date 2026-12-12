// Sentinel feasibility probe. Run from Terminal on the Mac:
//   swift probe.swift aa-bb-cc-dd-ee-ff          Gate A: 20 page attempts
//   swift probe.swift aa-bb-cc-dd-ee-ff name     Gate A using remote name request
//   swift probe.swift aa-bb-cc-dd-ee-ff lid      Gate B: close the lid and see if it stays awake
// Allow Terminal under System Settings > Privacy & Security > Bluetooth.
// If the lid test is force-killed, reboot to restore normal lid sleep.

import Foundation
import IOBluetooth
import IOKit
import IOKit.pwr_mgt

setbuf(stdout, nil)
let arguments = CommandLine.arguments
guard arguments.count > 1, let phone = IOBluetoothDevice(addressString: arguments[1]) else {
    print("usage: swift probe.swift <phone-bluetooth-address> [name|lid]")
    exit(1)
}
let mode = arguments.count > 2 ? arguments[2] : "page"

func log(_ message: String) { print(ISO8601DateFormatter().string(from: Date()), message) }

func run(_ path: String, _ args: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    try? process.run()
}

@discardableResult
func check() -> Bool {
    if phone.isConnected() {
        log("FOUND (already connected; disconnect it for a fair test)")
        return true
    }
    let start = Date()
    // Page timeout is in 0.625 ms slots: 8000 = 5 s
    let result = mode == "name"
        ? phone.remoteNameRequest(nil, withPageTimeout: 8000)
        : phone.openConnection(nil, withPageTimeout: 8000, authenticationRequired: false)
    let found = result == kIOReturnSuccess
    var rssi = "-"
    if found && phone.isConnected() {
        rssi = "\(phone.rawRSSI())"
        phone.closeConnection()
    }
    let seconds = String(format: "%.2f", Date().timeIntervalSince(start))
    log("\(found ? "FOUND" : "NO ANSWER")  time=\(seconds)s  rssi=\(rssi)  code=\(result)")
    return found
}

if mode != "lid" {
    var hits = 0
    for _ in 1...20 {
        if check() { hits += 1 }
        Thread.sleep(forTimeInterval: 3)
    }
    log("RESULT: \(hits)/20 found")
    exit(0)
}

// Gate B
let powerManagement = IOPMFindPowerManagement(kIOMainPortDefault)
let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))

// Undocumented selector 12: disables (1) or restores (0) lid-close sleep only
func setLidSleep(disabled: Bool) -> kern_return_t {
    var value: UInt64 = disabled ? 1 : 0
    return IOConnectCallScalarMethod(powerManagement, 12, &value, 1, nil, nil)
}

func lidClosed() -> Bool {
    let property = IORegistryEntryCreateCFProperty(rootDomain, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
    return property?.takeRetainedValue() as? Bool == true
}

// Restore lid sleep if the script is interrupted
let signalSources = [SIGINT, SIGTERM, SIGHUP].map { number -> DispatchSourceSignal in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    source.setEventHandler {
        _ = setLidSleep(disabled: false)
        exit(1)
    }
    source.resume()
    return source
}

let status = setLidSleep(disabled: true)
guard status == KERN_SUCCESS else {
    log("Could not set the flag (code \(status)). Selector 12 failed.")
    exit(1)
}
log("Flag set. Unplug power and displays, then close the lid.")
while !lidClosed() { Thread.sleep(forTimeInterval: 0.2) }

log("LID CLOSED")
run("/usr/bin/pmset", ["displaysleepnow"])
for attempt in 1...3 {
    log("attempt \(attempt)")
    if check() { break }
}
for second in 1...60 {
    log("awake \(second)s  lidClosed=\(lidClosed())")
    if second % 5 == 1 { run("/usr/bin/afplay", ["/System/Library/Sounds/Sosumi.aiff"]) }
    Thread.sleep(forTimeInterval: 1)
}

_ = setLidSleep(disabled: false)
log("Done. Lid sleep restored. PASS = no time gaps above and you heard the sounds.")
if lidClosed() { run("/usr/bin/pmset", ["sleepnow"]) }
