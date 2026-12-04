---
name: verify
description: Build and run iBridge to check a change for real - protocol interop (Kotlin vs Swift), the Android app on the user's phone over adb, and the iOS Simulator build + screenshots on GitHub Actions. Use before reporting any change to android/, ios/, or docs/PROTOCOL.md as done.
---

# Verify iBridge

Env for every Android/JVM step:
```bash
export JAVA_HOME=$(/usr/libexec/java_home -v 21)   # Temurin 21 in ~/Library/Java
A=~/Library/Android/sdk/platform-tools/adb
```

## 1. Protocol interop (any change to core/ on either side, or PROTOCOL.md)
```bash
cd tools/interop
swiftc -O -o build/ios-side ../../ios/iBridge/Core/*.swift main.swift
../../android/gradlew -p . installDist -q
./run.py          # 7 scenarios must print PASS; add -v for both sides' logs
```
Runs the app's real Kotlin `LinkEngine` (JVM, software key) against the real Swift `Handshake` over pipes at a 23-byte MTU.

## 2. Android on the phone
```bash
cd android && ./gradlew assembleRelease -q        # the Galaxy runs the release-signed build (key: ~/.ibridge, backup ~/Documents/iBridge-signing-backup)
$A devices -l                                  # user's phone: Galaxy S21 Ultra (SM-G998B), Android 15, USB
$A install -r app/build/outputs/apk/release/app-release.apk   # a debug APK won't install over it (other key)
$A shell am start -n app.ibridge.android/app.ibridge.MainActivity
$A shell uiautomator dump /sdcard/ui.xml && $A shell cat /sdcard/ui.xml | grep -oE 'text="[^"]+"'   # read the screen as text
$A exec-out screencap -p > design/evidence/<name>.png
$A shell dumpsys activity services app.ibridge.android | grep isForeground   # service up, types=0x10
$A shell dumpsys bluetooth_manager | grep -A1 mAdvertisingServiceUuids          # advertising
```
- Permission prompts are the user's to tap; ask them, never `pm grant`.
- `NoSuchFileException …/scratchpad/gradle-…` = a Gradle daemon left by another session: `pkill -f GradleDaemon`, then build again.
- Away card (W1): ask the user to switch the iPhone's Bluetooth off in Settings; expect `Waiting for … / Away since HH:mm.`
- Decode the pairing QR from a screenshot: `../../android/gradlew -p tools/interop decodeQr -q --args=$PWD/design/evidence/android-pairing.png`, then `tools/interop/build/ios-side parse "<uri>"` must exit 0.
- Compare screenshots with design/mockups/*.dc.html in a sub-agent (image analysis never runs in the lead).

## 2b. Reconnect test (locked iPhone)
- iPhone log over USB: `idevicesyslog -p iBridge` (libimobiledevice). Link lines: discovered / connected / live / link lost.
- Lock the iPhone at least 1 minute first (iBridge suspended).
- Restart Android's side: `$A shell am force-stop app.ibridge.android`, then `$A shell am start -n app.ibridge.android/app.ibridge.MainActivity` and `$A shell input keyevent KEYCODE_HOME` (the service is not exported, so `start-foreground-service` fails). Check `logcat` shows iBridge lines, or the test measured nothing.
- Expect `leftover link: held, now released`, then `← hello` within ~10 s; the iPhone shows `link lost; app state background` then `live`. Android only releases the link of the iPhone saved in `shared_prefs/gatt.xml` (set when a session goes live): a fresh install has none until the first link.
- Text back: call the Android SIM, press and hold the alert on the iPhone, Text back; Android logs `← call.decline`, `← send`, `→ sent`.
- Wait for `← hello` in `$A logcat -s iBridge`; message types are logged as → / ←.
- Logic checks (PROTOCOL §6 "While the link is down"): with the iPhone's Bluetooth off, Android logs `(not sent: no live link)` and the home card reads `Away since HH:mm. N text(s) will follow…`; on relink expect `← hello`, `→ status`, then the held `sms.read` / `sms.gone` / `contacts.changed`, then `page`s, then the iPhone's queued `← send` / `← read`. iPhone reads need `appops set app.ibridge.android WRITE_SMS allow` (user OK given for the Galaxy) to log `marked N of N texts read`. Google Messages deletes go to its bin first; `sms.gone` comes when the bin is emptied.
- Who is scanning on the iPhone: `idevicesyslog | grep ScanParams` lists scan agents.

## 2c. Calls with audio (phase 2)
- Helper state: `$A logcat -s iBridge | grep -E "audio|adb:|helper|relay|call"`. Expect `audio: helper proof accepted in N ms` (the helper proves it is the shell by a DUMP-only broadcast; without it iBridge refuses the peer), then `audio: … → ready` and `call paths outside a call: {… "record":true,"track":true}`.
- Restart test: `$A shell "pkill -f '^ibridge_call'"` (the process shows as `main`; `pkill -x` doesn't match it). Expect `audio: starting the helper (helper gone)` → `ready` within ~10 s, and `settings get global adb_wifi_enabled` back to `0`. Stale mDNS ports log `adb: port N refused` and are skipped.
- Start the helper over USB instead: `$A shell am broadcast -a app.ibridge.HELPER_COMMAND -n app.ibridge.android/app.ibridge.service.HelperCommandReceiver` prints the command line (it carries the helper secret: don't paste it anywhere). Opus check: `-a app.ibridge.OPUS_CHECK`.
- The helper grants iBridge `WRITE_SECURE_SETTINGS` itself (by design, so iBridge can switch Wireless debugging); test steps still never `pm grant` runtime permissions.
- Sound that flows but is silent: the helper's per-second line ends with `level down rms/peak up rms/peak` (dBFS; `zero` = digital silence). Ringing should show `down` around -20. The iPhone's own levels: `idevicesyslog archive` + `/usr/bin/log show` (audiomxd `RTAID`, node `dlout` = earpiece, -120 = silent). `teletx_out-proxy_write_playback_buffer: failed` in `logcat` must not repeat outside a call; if it does, or `down` stays `zero` while it rings, the Galaxy's audio needs a restart (2026-12-01).
- A real call: the user places it; check by ear (Galaxy earpiece near-silent, both sides hear). Android logs `← call.answer`, `relay <id>: sent ~50 received ~50` per second, `← call.hangup`; iPhone (`idevicesyslog -p iBridge`) logs `audio: in 50 out 50 depth 1/2.5/4 …`. After the call `$A shell dumpsys audio | grep -m3 -i "mode\|mic"` is back to normal.
- Latency per stage: Android's per-second `relay …` line has `interval` (expect 15.0 during a call), `lag encode/queue/sent/decode` (avg/max ms), `upQueue` and `track` (min/avg/max; track ~72 ms); the iPhone's `audio: in …` line has `depth` (frames left, min/avg/max), `concealed`, `trimmed`, `gap` (longest wait between two frames) and `lag mic/send/decode`. Healthy: `dropped 0 late 0`, `underruns 0`, a few `concealed`/`silent` per minute at most.
- Uplink timing (iPhone → caller): the helper line also has `upGap` (ms between arriving frames) and `upWait` (ms each played frame waited in the queue; ~40–55 calm), the app line `up gap link … decoded … decoder holds N` (N stays 0). Mouth → helper per frame: `AUDIO_TUNE --ei trace <seconds>` (the helper logs arrival times and 5 ms levels, no sound), play the clip with `tools/call-audio-probe/build/macplay clip.wav A what >> DIR/inject.log` (`swiftc -O -o build/macplay macplay.swift`), save the host's `logcat -d -s iBridge` as DIR/host.log and `host offset` (clockoff.py) in DIR/offsets.txt, then `trace.py DIR speech.pcm`; numbers in the HyperOS note §6. Never run a probe `check` built before 2026-12-02 on the Galaxy (it played a frame outside a call: `teletx_out-proxy_write_playback_buffer: failed` until the next call).
- Live tuning for latency tests (DUMP-only): `$A shell am broadcast -a app.ibridge.AUDIO_TUNE -n app.ibridge.android/app.ibridge.service.HelperCommandReceiver --ei trackFrames 320 --ei upPrime 2 --ei upSpare 1 --ei upSettle 0 --ez link true --ei jitterStart 2 --ei jitterSpare 1 --ei ioMs 5` (any subset; helper values last until it restarts, the iPhone's until the app restarts). trackFrames 160 starves the call (underruns every write). `upSettle 250` is the call-start trade of the HyperOS note §6 (off by default). `--ei vp 0|2|1` switches the iPhone's voice processing off, to bypassed, and back on (off: no echo cancelling; measuring only, lasts until iBridge restarts there); the iPhone's line has `lag capture` (a mic buffer's age on arrival, ~10.5 ms with voice processing, 7.1 without).
- Mid-call helper death: `$A shell 'kill -9 $(pgrep -f "^ibridge_call")'` (without `-9` the helper says goodbye and the call ends; `pkill -f` inside a longer `adb shell` line also kills that shell, so loop on the Mac), or unplug USB (adbd restarts ~3 s later; a replug does not). Expect `audio helper gone; waiting up to 20 s`, `starting the helper (helper gone)`, `new audio helper; resuming the relay (true)`, `audio flowing again`, and the Galaxy's mic and volume as before once the call ends. After replugging, read the log with `logcat -d`. Never tap "Revoke USB debugging authorizations": it unpairs iBridge's Wireless debugging too.
- Call sound without an iPhone or anyone talking (HyperOS note §7): `adb push speech.pcm /data/local/tmp/ibridge-probe/`, on the phone under test `CallAudioProbe early 60 47 0 [nomode|incall]` (it acts as the helper does, except for the voice volume: mic muted, REDIRECT unless `nomode`, downlink record, uplink track playing the clip; it answers a ringing call itself), `record` on the other phone, dial over adb (`am start -a android.intent.action.CALL -d tel:…`; the Galaxy answers with `input keyevent KEYCODE_CALL`, the Redmi only through the probe), then `speech.py DIR speech.pcm`: one row per play of the clip. Healthy: a steady level and 6–9 % lost. Keep the far microphone open (`mute` / `restore` switch it): the Redmi's fault only showed with sound coming back.
- Redmi Note 13 (HyperOS 2, serial 6905ce0c; docs/notes/hyperos-call-helper.md): its relays must log `mode left to the call` (after the first relay of a helper, which logs `REDIRECT given back`); in REDIRECT the caller loses the iPhone's voice whenever their own side makes sound. after a restart expect `adb: no mDNS record of this phone; adbd found on [N] by its loopback ports in … ms` (adbd's mDNS registration fails there), then `→ ready`. `audio: HyperOS; autostart …, can switch Wireless debugging …` must say true/true, else the home screen shows "Calls stop after a restart". Each per-second helper line starts `relay route N`: 18 (Telephony Tx) is right; on the Redmi the first relay of a helper logs `uplink was on device 2, not the call; opened again routed to Telephony Tx`. A call there must be checked by the far phone with the Redmi out of earshot (its earpiece leaks sound through the air). Probe modes `uplink` and `route` (tools/call-audio-probe) test where injected beeps go. Sound quality and mouth-to-ear delay: probe `record` on the far phone (keep its USB in: an unplug kills it), `inject` (speech from DIR/speech.pcm; tones fool the call codec) or `mic` on the near one, method and numbers in the note's §5; delete the recordings after.
- Bench: hold the Settings phone card on the iPhone for 2 s (or launch with `-bench YES`); iPhone logs `bench A→I: 500/500 records in … ms`, Android logs the reverse.
- Interop (§1) includes a bench scenario with AUDIO records both ways, one that compares a packed page with the plain one, and one for the stage-2 fields and `ring` → `ringing`: 7 scenarios must PASS.
- CI screenshots now also include `P2-calls` and `P2-keypad-text`. CI runs on any branch push, not only `main`.

## 2d. History sync speed
- Android logs one line per page: `page sms: 147 items, 39978 B, read 110 count 2 pack 4 ms, 9333 B sent in 95 ms` (JSON size, then the bytes on the link); the iPhone logs `stored N pages of texts in … ms` about once a second. `link: MTU 517` must come before `central claimed the link`: at MTU 23 everything goes in 20-byte chunks, at 12 KB/s instead of 90.
- Again without pairing again: `$A shell am broadcast -a app.ibridge.SYNC_AGAIN -n app.ibridge.android/app.ibridge.service.HelperCommandReceiver --el from 0` makes the iPhone fetch the texts after that sms id again (0: all). Only while no sync runs. The iPhone must be live, with iBridge on screen for a fair number.

## 2e. Phone status, contact dates and notes, find my phone (DUMP-only, no iPhone needed)
- `$A shell am broadcast -a app.ibridge.STATUS_CHECK -n app.ibridge.android/app.ibridge.service.HelperCommandReceiver` prints the `status` the phone would send (`storage`, `net`, `dnd`). `logcat -s iBridge` logs `status: net wifi, dnd false (was …)` whenever either moves, and `status sent: …` per `status` on a live link. Toggle with `svc wifi disable|enable` and `cmd notification set_dnd on|off`, then put both back.
- `-a app.ibridge.CONTACTS_CHECK` prints counts of contacts with dates and notes, the largest item and the signature (never their content).
- `-a app.ibridge.RING --ez on true|false` plays or stops the find-my-phone sound as an iPhone `ring` would. Logs `ring: playing, alarm volume A → MAX` and `ring: stopped, alarm volume back to A`; check with `dumpsys audio | grep -A4 STREAM_ALARM`. Stop it within seconds: it is loud.

## 3. iOS (no Xcode here)
Push to `main` of the public repo behkha/ibridge; `.github/workflows/build.yml` builds the Simulator app with XcodeGen and runs `scripts/ios-screenshots.sh` (Main, A-Calls, A-Persian, Conversation(-fa), Keypad, Contacts, Settings(-fa), Pairing(-code) via `-demo`). Runner macos-26 (Xcode 26, system Liquid Glass bars); compiler errors print in the Build step.
```bash
gh run watch <id> --exit-status
gh run download <id> -n ios-screenshots -D design/evidence/ios
```
Whole app, locally, before a push (Mac Catalyst against the CLT 26.5 SDK; catches what `-typecheck` misses, not iOS-only APIs or the string catalog):
```bash
SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
swiftc -emit-sil -wmo -module-name iBridge -o /tmp/ib.sil -target arm64-apple-ios17.0-macabi -sdk $SDK -F $SDK/System/iOSSupport/System/Library/Frameworks -I $SDK/System/iOSSupport/usr/include -swift-version 5 $(find ios/iBridge ios/Shared -name '*.swift')
```
The widget extension (stage 4) compiles on its own from `ios/Widget`, `ios/Shared` and `ios/iBridge/UI/Theme.swift` (same flags plus `-parse-as-library -module-name iBridgeWidget`); the app's command must add `ios/Shared`. That the widget compiles alone shows it links no Bluetooth or call code. Its looks: `-demo widget-small` / `widget-medium` (CI `F4-widget-*`). CI's step "Bundles and entitlements in the ipas" prints what AltServer will read (codesign and `ldid -e` per binary, `PlugIns/`, NSExtension); `ios-ipa-unsigned` carries the widget, `ios-ipa-unsigned-nowidget` is the app without it and without a signature.
Stage 3 checks (also run in CI): `tools/spam-check/run.sh` (spam scorer over sample texts; exits 1 when an invariant breaks) and `tools/app-icons/run.sh [catalog]` (renders and checks the 49 icon sets; the PNGs are not committed). CI's last iOS step prints the alternate icons found in both apps' Info.plist and Assets.car.
Core Swift files can be type-checked locally: `swiftc -typecheck ios/iBridge/Core/*.swift ios/iBridge/Model/*.swift ios/iBridge/Link/*.swift` (UI files need the iOS SDK).
