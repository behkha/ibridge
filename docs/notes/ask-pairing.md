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
- Peer nil and a phone still on the list (unlinked on Android, or a pairing that failed): it is tried first; silent for 15 s, refusing twice, or clearly another phone (key and name differ): off the list, then the card.
- Wrong phone picked: its proof fails right after the card: "That isn't X. Try again.", and it leaves the list.
- Removed in the iPhone's Settings: iBridge unlinks by itself. When iBridge was closed meanwhile, an empty list counts only with the app on screen and still empty 3 s later.
- iOS 17 has no card: pairing as before. iOS 18–25: the card, without the relaunch.

## Looked at
WWDC24 10203, iOS 27 headers, forum 811101 / 842777 / 805770, and code: Omi (picker only on screen, hides set-up devices), OpenStrap/edge (central dropped before the picker, also after unpair), MeshCoreOne (UUID-only descriptor; Apple's question on removal, userCancelled = kept), umsh (`bluetoothPairingLE` with a bonded radio).

## Done when (real phones)
Unlink → the Galaxy says unlinked, gone from Settings › Accessories; scan → card → Connect → linked, texts sync; swipe away → the Galaxy's next message relaunches iBridge (bluetoothd `Resurrecting`, SpringBoard `BG-Active`); pair again without a card.
