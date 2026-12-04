#!/usr/bin/env bash
# Boots an iPhone Simulator, installs the built app and screenshots the demo scenarios
# that match the mockups (Main, A-Calls, A-Persian, and the second- and third-round screens). Usage: ios-screenshots.sh <app> <out-dir>
set -euo pipefail
APP="$1"; OUT="$2"; mkdir -p "$OUT"
UDID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys, re
devs = json.load(sys.stdin)["devices"]
cands = [d for rt, ds in devs.items() if "iOS" in rt for d in ds if re.fullmatch(r"iPhone \d+( Pro)?", d["name"])]
print(sorted(cands, key=lambda d: d["name"])[-1]["udid"])')
echo "simulator $UDID"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override --time "9:41" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
xcrun simctl install "$UDID" "$APP"
shot() {
  local name="$1"; shift
  xcrun simctl terminate "$UDID" app.ibridge.ios 2>/dev/null || true
  xcrun simctl launch "$UDID" app.ibridge.ios "$@"
  sleep 6
  xcrun simctl io "$UDID" screenshot "$OUT/$name.png"
  echo "captured $name"
}
shot Main -demo messages -AppleLanguages "(en)" -AppleLocale en_US
shot A-Calls -demo calls-offline -AppleLanguages "(en)" -AppleLocale en_US
shot A-Persian -demo messages -AppleLanguages "(fa)" -AppleLocale fa_IR
shot Conversation -demo conversation -AppleLanguages "(en)" -AppleLocale en_US
shot Conversation-fa -demo conversation -AppleLanguages "(fa)" -AppleLocale fa_IR
shot Keypad -demo keypad -AppleLanguages "(en)" -AppleLocale en_US
shot Contacts -demo contacts -AppleLanguages "(en)" -AppleLocale en_US
shot Settings -demo settings -AppleLanguages "(en)" -AppleLocale en_US
shot Settings-fa -demo settings -AppleLanguages "(fa)" -AppleLocale fa_IR
shot Pairing -demo pairing -AppleLanguages "(en)" -AppleLocale en_US
shot Pairing-code -demo pairing-code -AppleLanguages "(en)" -AppleLocale en_US
for s in pairing-card pairing-linking pairing-closed pairing-notfound pairing-other; do
  shot "P5-$s" -demo "$s" -AppleLanguages "(en)" -AppleLocale en_US
  shot "P5-$s-fa" -demo "$s" -AppleLanguages "(fa)" -AppleLocale fa_IR
done
for s in pins pins-chat sync sync-paused sync-offline settings-sync contacts-page contacts-plain; do
  shot "F3-$s" -demo "$s" -AppleLanguages "(en)" -AppleLocale en_US
done
for s in call-screen call-muted call-keypad call-failed call-nophoto call-strip contacts-call; do
  shot "P4-$s" -demo "$s" -AppleLanguages "(en)" -AppleLocale en_US
done
for s in call-screen call-keypad call-strip; do
  shot "P4-$s-fa" -demo "$s" -AppleLanguages "(fa)" -AppleLocale fa_IR
done
for s in pins pins-chat sync settings-sync contacts contacts-page contacts-plain; do
  shot "F3-$s-fa" -demo "$s" -AppleLanguages "(fa)" -AppleLocale fa_IR
done
# M8-MotionTheme: dark, and still frames of the motion.
for s in messages calls-offline conversation keypad contacts contacts-page contacts-plain settings settings-sync pins pins-chat sync call-strip pairing-code pairing-linking messages-card; do
  shot "M8-dark-$s" -demo "$s" -appearance dark -AppleLanguages "(en)" -AppleLocale en_US
done
for s in messages conversation settings contacts-page calls-offline; do
  shot "M8-dark-$s-fa" -demo "$s" -appearance dark -AppleLanguages "(fa)" -AppleLocale fa_IR
done
for t in 0.1 0.6 1.15 2.12 3.1; do shot "M8-link-$t" -demo messages-link -motionAt $t -AppleLanguages "(en)" -AppleLocale en_US; done
shot M8-link-fa-3.1 -demo messages-link -motionAt 3.1 -AppleLanguages "(fa)" -AppleLocale fa_IR
for t in 0.2 0.65 1.1; do shot "M8-away-$t" -demo calls-offline -motionAt $t -AppleLanguages "(en)" -AppleLocale en_US; done
for t in 0.1 0.28 0.5 0.9; do shot "M8-done-$t" -demo pairing-done-code -motionAt $t -AppleLanguages "(en)" -AppleLocale en_US; done
shot M8-done-scan -demo pairing-done -motionAt 0.9 -AppleLanguages "(en)" -AppleLocale en_US
shot M8-done-fa -demo pairing-done-code -motionAt 0.9 -AppleLanguages "(fa)" -AppleLocale fa_IR
shot M8-card -demo messages-card -AppleLanguages "(en)" -AppleLocale en_US
shot M8-card-fa -demo messages-card -AppleLanguages "(fa)" -AppleLocale fa_IR
