import Foundation

/// Catalogue of every user-facing string in BAT (proposed wording).
///
/// Pure catalogue: constants and simple formatting functions only — no logic,
/// no views, no behaviour. Call sites stay in UI.swift / Engine.swift /
/// Notify.swift; replace each inline literal with the matching constant here
/// (see docs/UI-COPY.md for the per-site mapping and rationale).
///
/// Voice: calm and factual. Plain words: phone, Mac, siren, alert, armed,
/// disarmed, settings, recording. Say what happened, then what to do next.
/// A missed check is "the phone didn't answer", never proof of theft.
/// No exclamation marks, no emoji.
enum UICopy {

    // MARK: - Dashboard popover

    enum Dashboard {
        static let title = "BAT"
        static let placeholderDash = "—"

        // Pill (short status badge)
        static let pillArmed = "ARMED"
        static let pillNotArmed = "NOT ARMED"
        static let pillAlarming = "ALARMING"
        static let pillWarning = "WARNING"
        static let pillSnoozed = "SNOOZED"
        static let pillSetUp = "NOT SET UP"
        static let pillNotChecked = "UNCHECKED"
        static let pillUnknown = "UNKNOWN"

        // Status line under the title
        static let statusAlarming = "Alarming. Tap Stop siren, unlock the Mac, or send /silence to your bot."
        static let statusWarningPhoneDidNotAnswer = "Warning. The phone didn't answer. Tap Cancel warning, unlock the Mac, or send /silence to your bot."
        static let statusWarningCouldNotCheck = "Warning. BAT couldn't check the phone. Tap Cancel warning, unlock the Mac, or send /silence to your bot."
        static let statusSnoozedNoTime = "Snoozed. Protection is off."
        static func statusSnoozed(until: String) -> String { "Snoozed until \(until). Protection is off." }
        static let statusNotSetUp = "Phone not set up. Open Settings and set up your phone."
        static let statusNotCheckedYet = "The phone has not been checked yet. Keep it nearby and tap Check phone."
        static let statusCouldNotCheck = "BAT couldn't check the phone. Turn Bluetooth on, pair the phone, then tap Check phone."
        static let statusScreenLockNotImmediate = "Screen lock is not immediate. Set Require password to Immediately in System Settings."
        static let statusNotArmed = "Not armed. Protection is off."
        static let holdUnverifiedCaption = "Sleep hold is unverified — the Mac may sleep when the lid closes. Open Settings → Protection to approve it."
        static func batteryCriticalCaption(_ percent: Int) -> String { "Battery critical (\(percent)%) — plug in. BAT sleeps at the floor." }
        static let sirenDegradedCaption = "Siren may not be audible — retrying."
        static let statusArmedChimeOnly = "Armed. Chime only — the siren is off."
        static let statusArmedSirenOn = "Armed. The siren is on."

        // Row keys
        static let rowState = "State"
        static let rowLid = "Lid"
        static let rowPhone = "Phone"
        static let rowLastCheck = "Last check"
        static let rowResult = "Result"
        static let rowSignal = "Signal"
        static let rowLastAlarm = "Last alarm"
        static let rowNotification = "Notification"
        static let rowMode = "Mode"

        // Row values
        static let stateWatching = "Watching"
        static let stateCheckingPhone = "Checking phone…"
        static let stateUnlockToCancel = "Unlock to cancel"
        static let stateUnlockToStop = "Unlock to stop"
        static let stateWrappingUp = "Wrapping up…"
        static let lidOpen = "open"
        static let lidClosed = "closed"
        static let phoneSetUp = "Set up"
        static let phoneNotSetUp = "not set up"
        static let lastCheckNotYet = "Not yet"
        static let lastAlarmNone = "—"
        static let notificationOff = "Off"
        static func signalValue(_ rssi: String) -> String { "\(rssi) dBm" }

        // Alarm mode display names (AlarmMode rawValues are persisted and
        // must not change; map them for display instead of showing rawValue)
        static let modeChimeOnly = "Chime only"
        static let modeSirenOn = "Siren on"

        // Setup hint (shown until the phone is set up and checked)
        static let setupHint = "To set up: pair your phone over Bluetooth, then open Settings and set up the phone. Follow the setup guide before turning the siren on."

        // Buttons
        static let checkPhoneButton = "Check phone"
        static let settingsButton = "Settings…"
        static let logButton = "Log…"
        static let quitButton = "Quit"
        static let turnProtectionOn = "Turn protection on"
        static let turnProtectionOff = "Turn protection off for 60 minutes"
        static let soundSirenButton = "Sound siren"
        static let stopSirenButton = "Stop siren"
        static let cancelWarningButton = "Cancel warning"
        static let panicConfirmTitle = "Sound the siren now?" 
        static let snoozeButton = "Snooze"
        static let sendTestAlertButton = "Send test alert"
        static let snoozedArmButton = "Snoozed. Tap to arm."

        // Transient result-line text
        static let checkingPhone = "Checking the phone…"
        static let sendingTestAlert = "Sending a test alert…"
    }

    // MARK: - Status item and context menu

    enum StatusMenu {
        static let itemTitle = "BAT"
        static let itemToolTip = "BAT. Click for the dashboard. Right-click for the menu."

        // Disabled status row at the top of the context menu
        static let statusPhoneNotSetUp = "Phone not set up — open Settings"
        static let statusArmedWatching = "Armed — watching for your phone"
        static let statusNotArmed = "Not armed"

        static let setUpPhoneItem = "Set up phone…"
        static let turnProtectionOnItem = "Turn protection on"
        static let turnProtectionOffItem = "Turn protection off for 60 minutes"
        static let checkPhoneItem = "Check phone"
        static let settingsItem = "Settings…"
        static let logItem = "Log…"
        static let quitItem = "Quit BAT"

        // Status-item accessibility label (VoiceOver)
        static let a11yAlarming = "BAT, alarming"
        static let a11yWarning = "BAT, warning"
        static func a11ySnoozed(until: String) -> String { "BAT, snoozed until \(until)" }
        static let a11yPhoneNotSetUp = "BAT, phone not set up"
        static let a11yNotCheckedYet = "BAT, phone not checked yet"
        static let a11yCouldNotCheckPhone = "BAT, could not check phone"
        static let a11yScreenLockNotImmediate = "BAT, screen lock is not set to immediate"
        static let a11yNotArmed = "BAT, not armed"
        static let a11yArmedWatching = "BAT, armed and watching"

        // Spoken announcements (VoiceOver announcementRequested)
        static let announcementWarning = "BAT warning. The phone didn't answer. Unlock the Mac to cancel."
        static let announcementAlarming = "BAT is alarming. Unlock the Mac to stop the siren."
        static let announcementWarningCleared = "Warning cleared."
        static func announcementSnoozed(until: String) -> String { "BAT snoozed until \(until). Protection is off." }
        static let announcementSnoozeEndedArmed = "BAT snooze ended. Protection is on."
        static let announcementSnoozeCleared = "BAT snooze cleared. Protection is off."
        static let announcementArmed = "BAT is armed and watching for your phone."
        static let announcementProtectionOff = "BAT protection is off."
    }

    // MARK: - Settings window: headers, labels, placeholders, buttons

    enum Settings {
        static let windowTitle = "BAT Settings"

        // Section headers
        static let sectionPhone = "Your phone"
        static let sectionProtection = "Protection"
        static let sectionPhoneAlerts = "Phone alerts"
        static let sectionExtraChecks = "Extra phone checks (optional)"

        // Phone section
        static let bluetoothAddressPlaceholder = "Bluetooth address, like aa-bb-cc-dd-ee-ff"
        static let setUpPhoneButton = "Set up phone"
        static let pairPhoneHint = "First pair the phone over Bluetooth. On Android: Settings, then About phone, then Status information. On iPhone: Settings, then Bluetooth."
        static let appliesOnSaveHint = "Setting up the phone applies right away. Other settings apply when you tap Save."

        // Protection section
        static let alarmModeLabel = "Alarm mode"
        static let sirenSoundLabel = "Siren sound:"
        static let builtInSiren = "Built-in two-tone"
        static let chooseSirenButton = "Choose…"
        static let useBuiltInSirenButton = "Use built-in"
        static let sirenOnCouldNotCheckToggle = "Also sound the siren if the phone can't be checked (default: chime only)"
        static let checkOnLidOpenToggle = "Also check the phone when the lid opens"
        static let launchAtLoginToggle = "Launch at login"
        static let confirmBeforeSirenToggle = "Check the phone again before the siren"
        static let checkOnUnplugToggle = "Check the phone when power is unplugged"

        // Numeric fields
        static let triesPerCheckLabel = "Tries per check (1–5)"
        static let waitPerTryLabel = "Wait per try, seconds"
        static let warningChimeLabel = "Warning chime before siren, seconds"
        static let stopSirenBelowBatteryLabel = "Stop the siren below this battery, %"
        static let idleCheckLabel = "Check after idle, minutes (0 = off)"

        // Recording
        static let recordingToggle = "Record sound while protection is on (sent by Telegram after an incident)"
        static let keepLastLabel = "Keep the last:"
        static let keepOneMinute = "1 minute"
        static func keepMinutes(_ minutes: Int) -> String { "\(minutes) minutes" }
        static let allowMicrophoneButton = "Allow microphone access"
        static let microphoneGranted = "Microphone access: allowed"
        static let microphoneNotAskedYet = "Microphone access: not asked yet. Recording stays off until you allow it."
        static let microphoneDenied = "Microphone access: not allowed. Recording stays off. To allow it, open System Settings, then Privacy and Security, then Microphone."
        static let recordingPrivacy = "BAT keeps the last few minutes of microphone sound on this Mac only. If the phone doesn't answer or can't be checked, BAT sends that recording to your Telegram chat. Recording is off unless you turn it on. macOS shows an orange dot while recording."

        // Phone alerts section
        static let alertMeByLabel = "Alert my phone by"
        static let requiredCaption = "Required for protection: a set-up phone and Siren enabled mode. Alerts and recording are optional."
        static let holdApproveCaption = "Sleep hold (lid-closed protection):"
        static let holdApproveButton = "Approve lid hold…"
        static let ntfyCheckbox = "ntfy"
        static let emailCheckbox = "Email"
        static let telegramCheckbox = "Telegram"
        static let generateTopicButton = "Generate"
        static let generateTopicAccessibility = "Generate a random ntfy topic"

        static let ntfyServerPlaceholder = "ntfy server, like https://ntfy.sh"
        static let ntfyTopicPlaceholder = "A long random topic (32 or more characters)"
        static let ntfyTopicSavedPlaceholder = "ntfy topic saved — leave blank to keep it"
        static let ntfyTopicAccessibility = "ntfy topic"

        static let smtpUserPlaceholder = "Your Gmail address (the sender)"
        static let smtpRecipientPlaceholder = "Email to alert"
        static let smtpHostPlaceholder = "Mail server (smtp.gmail.com)"
        static let smtpPortPlaceholder = "465"
        static let smtpPortAccessibility = "Mail server port"
        static let appPasswordPlaceholder = "Gmail app password"
        static let appPasswordSavedPlaceholder = "App password saved — leave blank to keep it"
        static let appPasswordAccessibility = "App password"

        static let telegramTokenLabel = "Telegram bot token"
        static let telegramTokenPlaceholder = "Bot token from @BotFather"
        static let telegramTokenSavedPlaceholder = "Telegram bot token saved — leave blank to keep it"
        static let telegramChatIDLabel = "Telegram chat ID"
        static let telegramChatIDPlaceholder = "Chat ID, like 123456789"
        static let saveFirstToTest = "Save first, then test." 

        // Extra phone checks section
        static let presenceChecksWarning = "These checks can hide a real problem. If someone took the Mac and your phone is on the same Wi-Fi, or plugged into the Mac, BAT may stay quiet. Leave these off unless Bluetooth checks often fail."
        static let lanCheckToggle = "Also check the phone over Wi-Fi"
        static let phoneIPLabel = "Phone IP address(es)"
        static let phoneIPPlaceholder = "192.168.1.42"
        static let usbCheckToggle = "Also check the phone over USB (plugged in)"
        static let lanIPHintError = "Use IP addresses only, like 192.168.1.42. Separate several with commas."

        // Window buttons
        static let cancelButton = "Cancel"
        static let saveButton = "Save"

        // Siren file picker (NSOpenPanel shows its own system copy)
        static let sirenFilePrompt = "Choose a sound file for the siren."
    }

    // MARK: - Settings guidance (phone-alert setup help)

    enum Guidance {
        static let ntfy = "In the ntfy app or at https://ntfy.sh/<topic> on your phone, tap Subscribe. Anyone who knows the topic can read alerts, so keep it secret. BAT saves it in your Keychain and does not show it again."
        static let email = "Use a separate sender address and a Gmail app password (Google Account, then Security, then App passwords). Email to yourself may arrive without a phone alert."
        static let telegram = "Create a bot with @BotFather (/newbot). Paste its token above. Then send your bot /start once, and put your chat ID in the field below. Find the chat ID at https://api.telegram.org/bot<TOKEN>/getUpdates in a browser."
        static let noPhoneAlerts = "No phone alerts. The chime or siren still sounds on this Mac."
        static func activeMethods(_ names: String) -> String {
            "Sending alerts by: \(names). If every method fails, BAT saves the alert and tries again after the Mac wakes."
        }
    }

    // MARK: - Errors and inline validation (each names the next action)

    enum Errors {
        // Numeric fields (names match the Settings labels above)
        static let fieldTriesPerCheck = "Tries per check"
        static let fieldWaitPerTry = "Wait per try"
        static let fieldWarningChime = "Warning chime seconds"
        static let fieldBatteryPercent = "Battery percent"
        static let fieldIdleMinutes = "Idle minutes"
        static let fieldMailPort = "Mail server port"
        static func wholeNumber(_ name: String, _ min: Int, _ max: Int) -> String {
            "Enter a whole number for \(name), from \(min) to \(max)."
        }

        static let bluetoothAddress = "Enter the phone's Bluetooth address like aa-bb-cc-dd-ee-ff, or leave the field blank."
        static let addressNotVerified = "That phone address has not passed Set up phone yet. Tap Set up phone first, or clear the field to remove the phone."
        static let ntfyTopicCharacters = "Use only letters, numbers, - and _ in the ntfy topic, up to 64 characters."
        static let ntfyTopicTooShort = "That ntfy topic is too short. Use at least 16 characters. Tap Generate for a safe 32-character topic."
        static let ntfyTopicWeakWarning = "That topic is short and easy to guess. Replace it with a generated 32-character topic soon."
        static let lanIPSavedWarning = "BAT saved the IP addresses as typed, but only IPv4 addresses work, like 192.168.1.42. Separate several with commas."
        static let sirenNoExtension = "That sound file has no file extension. Choose an mp3, m4a, wav, aiff or aac file."
        static let sirenCopyFailed = "BAT could not copy that sound file. Choose the file again."
        static let generateTopicFailed = "BAT could not generate a random topic. Tap Generate again."
        static let launchNeedsApproval = "Opening at login needs approval. Open System Settings, then General, then Login Items, and allow BAT."
        static let launchFailed = "BAT could not turn on opening at login. Move BAT to the Applications folder, then try again. You can also allow BAT in System Settings, then General, then Login Items."
        static let passwordSaveFailed = "BAT saved your settings, but could not save the Gmail app password. Unlock your keychain, then save again."
        static let telegramTokenSaveFailed = "BAT saved your settings, but could not save the Telegram bot token. Unlock your keychain, then save again."
        static let ntfyTopicSaveFailed = "BAT saved your settings, but could not save the ntfy topic. Unlock your keychain, then save again."
        static let settingsSavedPrefix = "Settings saved. "
        static let recordingNeedsMicrophone = "Recording is on, but microphone access is not allowed. Tap Allow microphone access above, or turn recording off." 

        // Phone enrolment result (Engine.enroll)
        static let enrollChecking = "Checking the phone 5 times…"
        static func enrollAccepted(_ found: Int) -> String {
            "Phone set up. BAT reached the phone \(found) of 5 times."
        }
        static func enrollRejected(_ found: Int) -> String {
            "BAT reached the phone only \(found) of 5 times. Keep the phone nearby, check it is paired over Bluetooth, then tap Set up phone again."
        }

        // Channel failures (shown in the dashboard result line / notification row)
        static let ntfyTopicMissing = "ntfy: no topic is set. Open Settings, add a topic or tap Generate, then save."
        static let ntfyBadServerAddress = "ntfy: the server address looks wrong. Use an https address like https://ntfy.sh, then save."
        static let ntfyHTTPSRequired = "ntfy: the server must use https. Change the server address in Settings, then save."
        static let ntfyBadTopic = "ntfy: the topic has characters that cannot be sent. Use letters, numbers, - and _, then save."
        static func ntfyNetworkError(_ code: Int) -> String {
            "ntfy: could not reach the server (error \(code)). Check the connection and try a test alert."
        }
        static func ntfyHTTPError(_ code: Int) -> String {
            "ntfy: the server returned \(code). Check the server address and topic in Settings, then try a test alert."
        }
        static let telegramTokenInvalid = "Telegram: the bot token is missing or wrong. Paste the token from @BotFather in Settings, then save."
        static let telegramChatIDInvalid = "Telegram: the chat ID is missing or wrong. Send your bot /start, copy the chat ID into Settings, then save."
        static func telegramNetworkError(_ code: Int) -> String {
            "Telegram: could not reach Telegram (error \(code)). Check the connection and try a test alert."
        }
        static func telegramHTTPError(_ code: Int) -> String {
            "Telegram: Telegram returned \(code). Check the bot token in Settings, then try a test alert."
        }
        static let telegramUnexpectedResponse = "Telegram: unexpected reply. Try a test alert again."
        static func telegramAPIFailed(_ description: String) -> String { "Telegram: \(description)" }
        static let telegramBadRequest = "Telegram: the alert could not be prepared. Try a test alert again."
        static let recordingUnreadable = "The recording could not be read, so it was not sent."
        static let recordingTooLarge = "The recording is too large to send (over 20 MB). Shorten the recording time in Settings."
        static let emailOnlyGmail = "Email: BAT only sends through smtp.gmail.com on port 465. Fix the mail server in Settings, then save."
        static let emailAddressInvalid = "Email: the sender or recipient address looks wrong. Check both addresses in Settings, then save."
        static let emailPasswordMissing = "Email: no app password is saved. Add a Gmail app password in Settings, then save."
        static func emailConnectError(_ code: Int) -> String {
            "Email: could not connect to Gmail (error \(code)). Check the connection, then try a test alert."
        }
        static let emailTimeout = "Email: Gmail did not answer in time. Try a test alert again."
        static func emailSendError(_ code: Int) -> String {
            "Email: the message could not be sent (error \(code)). Check the addresses and app password in Settings."
        }
        static func emailReplyError(_ code: Int) -> String {
            "Email: Gmail replied unexpectedly (\(code)). Try a test alert again."
        }
        static let emailConnectionClosed = "Email: Gmail closed the connection. Try a test alert again."
        static let channelNoOutcome = "That alert method gave no result. Try a test alert again."
        static let testNotConfigured = "No alert method is set up. Open Settings, choose a method, then tap Send test alert again."
    }

    // MARK: - Empty states

    enum EmptyStates {
        static let noChecksYet = "No checks yet"
        static let lastCheckNotYet = "Not yet"
        static let noEventsYet = "(no events yet)"
        static let notConfiguredShort = "Not set up"
        static let noSavedAlerts = "No saved alerts"
        static func recentSummary(found: Int, didNotAnswer: Int, couldNotCheck: Int, total: Int) -> String {
            "Last \(total) checks: \(found) found, \(didNotAnswer) didn't answer, \(couldNotCheck) couldn't check."
        }
    }

    // MARK: - Test results (phone check wording shown on the dashboard)

    enum TestResults {
        static let phoneFound = "Phone found"
        static let phoneDidNotAnswer = "Phone didn't answer"
        static let couldNotCheck = "Couldn't check"

        // Detector detail lines (currently shown verbatim after the result)
        static let detailBadAddress = "That Bluetooth address doesn't look right. Check it in Settings."
        static let detailBluetoothOff = "Bluetooth is off on this Mac. Turn it on, then try again."
        static let detailAlreadyConnected = "The phone is already connected."
        static let detailPhoneAnswered = "The phone answered."
        static func detailDidNotAnswer(code: Int) -> String {
            "The phone didn't answer. (Bluetooth error \(code))"
        }
        static let detailNoAttempts = "No check ran."
        static let suffixStopped = " (stopped)"
        static let suffixTimedOut = " (timed out)"
        static func corroboratedSuffix(lan: Bool, usb: Bool) -> String {
            var parts: [String] = []
            if lan { parts.append("also found on Wi-Fi") }
            if usb { parts.append("also plugged in over USB") }
            return parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"
        }
    }

    // MARK: - Notifications (email / ntfy / Telegram bodies and status)

    enum Notifications {
        // Incident alert (phone didn't answer, or couldn't check)
        static let alertTitle = "BAT: the Mac may be unattended"
        static func alertBodyPhoneDidNotAnswer(time: String, sirenWillSound: Bool, recent: String) -> String {
            "BAT checked the phone at \(time) and it didn't answer. The siren \(sirenWillSound ? "is expected to sound after the warning period, unless the phone answers the check before the siren" : "is off (chime only)"). If this is you, unlock the Mac to cancel.\(recent)"
        }
        static func alertBodyCouldNotCheck(time: String, sirenWillSound: Bool) -> String {
            "BAT couldn't check the phone at \(time). Bluetooth may be off, or the phone may be out of range. This does not mean the phone is away. The siren \(sirenWillSound ? "is expected to sound after the warning period, unless the phone answers the check before the siren" : "is off (chime only)"). If this is you, unlock the Mac to cancel."
        }
        static func recentChecksSuffix(_ summary: String) -> String { " Recent checks: \(summary)." }

        // Manual siren (panic): the owner pressed the button, so no check wording
        static let panicTitle = "BAT: you sounded the siren"
        static let panicBody = "The siren was sounded."

        // Remote-control code (Telegram only, never queued)
        static let controlCodeTitle = "BAT: remote control code"
        static func controlCodeBody(code: String, validUntil: String) -> String {
            "Send one of these to your BAT bot: /silence, /siren, /disarm, /arm. No code is needed from this chat. The code \(code) works for one command, until \(validUntil)."
        }

        // Test alert
        static let testTitle = "BAT test alert"
        static func testBody(time: String) -> String { "This is a BAT test alert. Time: \(time)." }

        // Startup heartbeat
        static let startedTitle = "BAT started"
        static func startedBody(armed: Bool, battery: String, pluggedIn: Bool, phoneSetUp: Bool, alertMethods: String) -> String {
            "BAT started. Armed: \(armed ? "yes" : "no"). Battery: \(battery) (\(pluggedIn ? "plugged in" : "on battery")). Phone set up: \(phoneSetUp ? "yes" : "no"). Alerts: \(alertMethods)."
        }
        static let noAlertMethods = "none set up"
        static let batteryUnknown = "unknown"

        // Power changes
        static let unpluggedTitle = "BAT: the Mac was unplugged"
        static let pluggedInTitle = "BAT: the Mac was plugged in"
        static func unpluggedBody(battery: String) -> String {
            "The Mac was unplugged. Battery is at \(battery) on battery power."
        }
        static func pluggedInBody(battery: String) -> String {
            "The Mac was plugged in. Battery is at \(battery) on AC power."
        }

        // Low battery
        static let batteryLowTitle = "BAT: Mac battery is low"
        static func batteryLowBody(percent: Int) -> String {
            "The Mac battery is at \(percent)%. BAT keeps watching. Plug in soon."
        }
        static let batteryCriticalTitle = "BAT: Mac battery is critical"
        static func batteryCriticalBody(percent: Int, floorPercent: Int) -> String {
            "The Mac battery is at \(percent)%, at or below your \(floorPercent)% limit. BAT will stop and sleep at the limit. Plug in soon."
        }

        // Siren ended (reason codes are internal; map them before display)
        static let sirenEndedTitle = "BAT: siren ended"
        static let sirenEndedBatteryLimit = "The battery fell below your limit, so the siren stopped. BAT is putting the Mac to sleep."
        static let sirenEndedGeneric = "The siren stopped. BAT is putting the Mac to sleep." 

        // Incident recording caption (Telegram audio)
        static func recordingCaption(episode: String) -> String { "BAT recording — \(episode)" }
        static let recordingSent = "Recording sent by Telegram"

        // Telegram remote-command replies (Telegram chat only)
        static let remoteCommandsHelp = "BAT commands: /status, /silence, /siren, /disarm, /arm"
        static func remoteStatus(state: String, armed: Bool, battery: String, lidClosed: Bool, lastCheck: String, recording: String) -> String {
            "BAT status: \(state). Armed: \(armed ? "yes" : "no"). Battery: \(battery). Lid: \(lidClosed ? "closed" : "open"). Last check: \(lastCheck). Recording: \(recording)."
        }
        static let recordingOnBuffered = "on"
        static func recordingOnBufferedSeconds(_ seconds: Int) -> String { "on (\(seconds) \(seconds == 1 ? "second" : "seconds") saved)" }
        static let recordingOnNotRecording = "on (not recording)"
        static let recordingOff = "off"
        static let remoteInvalidCode = "BAT: that code is wrong or has expired. Send the command again without a code from this chat, or unlock the Mac."
        static let remoteSilenced = "BAT: the siren was stopped from Telegram."
        static let remoteNoSiren = "BAT: the siren is not sounding."
        static let remoteSirenStarted = "BAT: the siren started."
        static let remoteDisarmed = "BAT: protection is off."
        static let remoteArmed = "BAT: protection is on."

        // Per-channel success messages
        static let ntfySent = "ntfy sent"
        static let telegramSent = "Telegram alert sent"
        static let emailSent = "Email sent"

        // Dashboard notification status (short forms)
        static let statusNotConfigured = "Not set up"
        static let statusSent = "Alert sent"
        static func statusFailed(_ summary: String) -> String { "Alert failed: \(summary)" }
        static func statusSentOnly(_ names: String) -> String { "Sent by \(names)" }
        static func statusPartial(sent: String, failed: String) -> String { "Sent by \(sent); failed: \(failed)" }
        static func statusAllFailed(_ detail: String) -> String { "failed: \(detail)" }
        static let statusQueuedNote = " (saved to retry)"
        static let statusPartialQueuedNote = " (failed methods saved to retry)"
        static func statusQueuedFlush(_ message: String) -> String { "Saved alerts: \(message)" }
        static func statusQueuedCount(_ count: Int) -> String { "\(count) saved to retry" }

        // Saved-alert retry (flush) outcomes
        static let flushAlreadyRunning = "Already retrying saved alerts"
        static let flushQueueEmpty = "No saved alerts"
        static func flushNoMethodConfigured(_ count: Int) -> String {
            "\(count) saved alerts, but no alert method is set up"
        }
        static func flushBackoff(_ count: Int) -> String { "\(count) saved alerts waiting to retry" }
        static let flushSent = "Saved alerts sent"
        static func flushPartial(sent: Int, partial: Int, pending: Int) -> String {
            "\(sent) sent, \(partial) partly sent, \(pending) still saved to retry"
        }
    }

    // MARK: - Log window

    enum LogWindow {
        static let title = "BAT — Event Log"
        static let emptyText = "(no events yet)"
    }
}
