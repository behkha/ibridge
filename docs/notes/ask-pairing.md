# Pairing through Apple's accessory card (2026-12-01)

Why: only an app whose accessory was set up through AccessorySetupKit is relaunched after a swipe-away on iOS 26+ (docs/notes/force-quit-relaunch.md), and with its keys a scan returns only such accessories.
Mockups: design/mockups/P5-Pairing.html, https://claude.ai/artifact/F9sbJYUpf3JxGPwEyYdGcC. Approved by the user 2026-12-01, all five recommended options:

1. **Scan first**: the viewfinder as before; after the scan (or a typed code) Apple's card opens by itself with the QR's name ("Android phone" for a typed code). The QR stays the proof of who is who.
2. **Frozen viewfinder**: the picture stops and dims behind the card. Card closed: orange "X isn't connected" + Connect. Nothing found: "Can't find X" + Try again. The camera runs again; the same QR is ignored until the button or the orange card is tapped.
3. **Linked phone**: the picture, 180 × 120 pt, transparent, drawn in code.
4. **Unlink first**: a QR with another key and another name while a phone is linked: "This is Pixel 8a. Unlink Galaxy S21 Ultra first." with the button.
5. **Goodbye first**: `unpair` is sent, the phone answers NOT_PAIRED on the next try, then it leaves Apple's list (Apple asks on iOS 26+). Out of reach: it stays on the list until it was told, then leaves the next time iBridge is open. Unlink from Settings stays on Settings.

## Rules the engine follows
- No `CBCentralManager` may be alive when the card opens ("CBManager is active with global permissions", error 550): the central is dropped, and made again after. With no phone set up, none is made at launch; with one (`ask-migrated`), it is made in the launch itself, as state restoration needs.
- The card hides phones already set up, and a linked Galaxy does not advertise: pairing the same phone again never uses it.
- Peer nil and a phone still on the list (unlinked on Android, or a pairing that failed): it is tried first; silent for 15 s, refusing twice (once right after the card counts as twice), or clearly another phone (new key, and a name that is neither listed nor the last peer's): off the list, then the card. A no to Apple's question ends in "Can't find X", since the card would hide that phone.
- Wrong phone picked: its proof fails right after the card, on a QR first seen less than 270 s ago: "That isn't X. Try again.", and it leaves the list.
- While Apple asks about a removal, no link is started. One subscription and one handshake per link; answers of a link already dropped are ignored.
- The phone sends its Bluetooth name only while its code is open: without one iOS shows it on the card after 3 sightings (22 s).
- Removed in the iPhone's Settings: iBridge unlinks by itself. When iBridge was closed meanwhile, an empty list counts only with the app on screen and still empty 3 s later.
- iOS 17 has no card: pairing as before. iOS 18–25: the card, without the relaunch.

## Looked at
WWDC24 10203, iOS 27 headers, forum 811101 / 842777 / 805770, and code: Omi (picker only on screen, hides set-up devices), OpenStrap/edge (central dropped before the picker, also after unpair), MeshCoreOne (UUID-only descriptor; Apple's question on removal, userCancelled = kept), umsh (`bluetoothPairingLE` with a bonded radio).

## Done when (real phones)
Unlink → the Galaxy says unlinked, gone from Settings › Accessories; scan → card → Connect → linked, texts sync; swipe away → the Galaxy's next message relaunches iBridge (bluetoothd `Resurrecting`, SpringBoard `BG-Active`); pair again without a card.

## Seen on both phones (2026-12-01, iPhone 17 iOS 27.2.1, Galaxy S21 Ultra)
- Update over the spike build: `accessories: central now`, live 2.2 s after launch (20:02).
- Unlink (20:04 and 20:52): `unpair` → NOT_PAIRED in 3 s → Apple's question → off the list. The central then reports state 4.
- First card, 20:05: found the Galaxy, Bluetooth pairing inside the card (numeric comparison on both phones), then `badProof`: Android's log shows two PAIR_REQUESTs on one link, the first accepted ("paired"), the second refused. By the code, coming back on screen (the card closing) looked at the services again while the first look was running, so `ready()` ran twice. Now one subscription and one handshake per link; not seen again in 8 links (2 of them pairings through the card). The same race probably is the `badPacket` after a reopen (no reopen on this build yet; a background relaunch never had it).
- Fixed build, 20:34: card → Connect → paired 1.5 s after the card, live 0.2 s later, texts sync. Scan to linked with the Galaxy's name in its advertisement (20:53): 10 s with the user's taps.
- The card showed the Galaxy after 22 s: deviceaccessd `no advertised name yet (sighting 1/3), deferring report`, one sighting per 10 s scan. With the name in the scan response: 0.1 s.
- Swiped away (20:44:44): session `will be persisted`, then `Resurrecting`, `BG-Active`, live at 20:44:50.2, no `badPacket`.
- Galaxy unlinks (20:58:10): the iPhone's message, then QR → linked without the card in 1.6 s.
- Galaxy restarts, 3 times: back in 2–6 s (before 4ff549e). Right after installing the APK once: 30 s (connected, then nothing until the link dropped); not repeated.
- Redmi Note 13 (HyperOS 2), iPhone build installed 21:27 (which one is not known; iBridge had lost its data, so it was a fresh pairing): card 21:35:32 → paired 21:35:50, 18 s with the user's taps. Redmi unlinked, scan again 21:37:52 → live 21:37:54.9 without the card. Reopened 21:37:10: live 0.55 s, no `badPacket`.
- 4ff549e, installed 21:39:38: launched 21:39:44, restored, live 0.6 s later, no `badPacket`. Unlink and pairing through the card again on it: the user says it linked; the phones were unplugged, log not read. Not run on it: text sync, background relaunch.

Not verified by eye: the dimmed camera behind Apple's card, and the drawn picture on the card and in Settings › Accessories.
Not tried: a typed code through the card, the card closed or finding nothing, another phone scanned while linked, removal in Settings › Accessories, unlink out of reach, iOS 17–25, Apple's question answered with no.

Logs without a long stream: `idevicesyslog archive <file.tar> --start-time <unix time>`, untar into `x.logarchive`, then `/usr/bin/log show x.logarchive --info --predicate 'subsystem == "app.ibridge"'` (15 s, does not lag the iPhone). Card: `subsystem == "com.apple.AccessorySetupUI"` and `process == "deviceaccessd"`.
