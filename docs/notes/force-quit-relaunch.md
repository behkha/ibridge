# iBridge swiped away on the iPhone (2026-12-01)

Question: after the user swipes iBridge away (force quit), can it relink by itself? iPhone 17 (iPhone18,3), iOS 27.2.1, free Apple ID signature; Galaxy S21 Ultra. Logs: Android `logcat -s iBridge`; iPhone the whole `idevicesyslog` stream through a pty, keeping lines with `iBridge` or `app.ibridge` (`-p iBridge` does not follow a new pid, and a stream written straight to a file loses its last lines when stopped).

## Before: plain CoreBluetooth (main, 931464f)
- Swiped while linked (17:15:08): Android `central disconnected` at once; nothing in 73 s.
- Swiped while waiting to connect (Galaxy Bluetooth off 17:51:15, swipe 17:51:24, on 17:51:37): bluetoothd erased the app's session 0.2 s after the swipe. iBridge came back at 17:52:24, but from `dasd` "DAS Prewarm launch" (iOS guessing the user will open it), not Bluetooth: luck, not a mechanism.
- Matches Apple TN3115: a force-quit app is not relaunched for Bluetooth, except (iOS 26+, note 5) one set up through AccessorySetupKit.

## After: AccessorySetupKit (branch spike/ios-ask-force-quit, ed689dd)
- `Info.plist`: `NSAccessorySetupKitSupports [Bluetooth]`, `NSAccessorySetupBluetoothServices [E38D0001-…]`. `Link/Accessories.swift` migrates the bonded Galaxy (`ASMigrationDisplayItem.peripheralIdentifier` = the saved CoreBluetooth id) before the central exists; after that the central starts at once, so state restoration is unchanged.
- Migration (18:14:04): no sheet appeared (iOS 27); `migrationComplete` 1.1 s after launch, accessory id = the old peripheral id (48C25C97), live 1 s later. No re-pairing, no Bluetooth prompt.
- Swiped while linked (18:31:44): bluetoothd `Session … will be persisted, as it was performing long-term action … persistUserKilledASKApplications:1`; Android saw no disconnect.
- Galaxy's next message (`status`, 18:33:11.030): bluetoothd `Resurrecting zombie application`, launch state `BG-Active` (no touch), app `launched … state restoration … live` at 18:33:11.87; Android `← hello` 18:33:11.80. 0.8 s from message to live.
- Swiped and nothing sent for 5 min (18:26:29 → 18:31:40): link held the whole time, no relaunch needed.

## What this means
- Any message from the Galaxy (text, ring, status) wakes a swiped-away iBridge. The message that wakes it is lost with the old session, but the new session's catch-up covers it: texts come by cursor sync and notify when unread and < 10 min old (`Store.page`, codes too); a ringing call is sent again after `hello`.
- Not tried: a real incoming text or call while swiped away; the Galaxy going out of range while swiped away; an iPhone reboot; on reopening, the link dropped once and relinked within 1.3 s (18:31:41).
- Cost: with these keys, scans return only accessories set up through AccessorySetupKit, so pairing a new phone (QR or code) needs Apple's accessory picker first, and Unlink should remove the accessory. That is a design change to approve before building it. Going back to a build without the keys: not tried.
