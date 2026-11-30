# Pins, posters, photos, sync progress: build contract (approved 2026-11-30)

Design: `design/mockups/F3-Features.html` (https://claude.ai/artifact/Y8BEqkpikQZg2fy1qDZ4Wx). Chosen: **Bar and rows**, **Phone-app posters**, **Same as Android**, **Fading poster**, **Filling pill**. Everything below is the design unless real code or a device proves it wrong; then change it and say so.

## 1. Pins (iPhone only, no protocol)
- A pinned chat is stored by address (matched with `Store.sameNumber`, never by Android's thread id) with its date. Pinned rows come first in Messages, oldest pin first, tinted `#F1F5FE`, pin glyph beside the time. Swipe or hold to pin and unpin: the list becomes a `List`, as in Contacts.
- A pinned text is stored by sms id with its date; at most 5 per chat, newest first, a sixth drops the oldest (as Signal does). `sms.gone` removes the pin (Android reuses the highest id). `out-…` texts can't be pinned. Hold a bubble: Copy, Pin / Unpin.
- The bar under the title: segments (one per pin), one line, pin glyph. A tap scrolls to that text and moves on to the next pin. Hold the bar: Unpin. Small pin beside the bubble's time.
- Pins live in `Saved` as optional fields, outside `Contact` and `SMS` (a sync replaces those). `adopt()` of another phone clears them; `unpair()` keeps them, like the texts.

## 2. Favorites (same as Android)
- `contacts` items gain `star` (bool). `contactsSignature()` includes star and photo key.
- I → A `star` {`id`,`on`}; A writes only `STARRED` on that contact and answers `starred` {`id`,`on`,`ok`}. Pending stars live in `Saved`, shown at once, sent again at every live link until answered, dropped only when the answer's `on` equals the pending one; `ok:false` reverts and alerts.
- Manifest adds WRITE_CONTACTS; request it together with READ_CONTACTS, and silently when READ is already granted (same permission group; confirm that no dialog appears). `status.perms` gains `star`. READ stays enough for everything else.
- The strip replaces the recents row in Contacts: 80x120 posters, name below, four across, horizontal scroll, absent without favorites or while searching. A tap opens the contact page.

## 3. Photos
- `contacts` items gain `photo`: `f<PHOTO_FILE_ID>`, or `t<PHOTO_ID>.<DATA_VERSION>` when there is no display photo; absent without a photo.
- I → A `photo` {`id`,`key`,`size`: `s`|`l`}; A → I `photo` {`id`,`key`,`size`,`part`,`parts`,`data` (base64)} or `none: true`. `s`: 160 px square JPEG. `l`: up to 720 px JPEG. At most 30 KB of raw bytes per record.
- A reads and encodes off the GATT thread and only pushes on it. Photos wait while a call rings or is relayed, as `sync` does.
- I asks for one photo at a time, only while no sync runs: the open page's `l`, favorites' `l`, then `s` for everyone, recent chats first. A 20 s timeout moves on. Tell from `bench` what the link really carries before fixing sizes.
- I keeps files, never `store.json` (rewritten on every message): `Application Support/photos`, `completeUntilFirstUserAuthentication`, out of backups, names built only from validated id and key (they come from the peer). Prune what contacts no longer name; clear on `adopt()` of another phone.
- `Avatar` shows the photo in Messages, Contacts and the conversation title (38 pt over the name). Calls rows have no avatar and stay so. Look up contacts by an index on the last 9 digits, not a scan per row.
- Upgrade: an iPhone that synced contacts before these fields needs one full contacts sync (a version in `Saved`); an Android that updates first changes its signature by itself.

## 4. Contact page
- Opens from a poster, the photo in a row, and a conversation's title. A row's tap still opens the conversation. No contact, no page.
- Photo to the top edge, fading into white; name below, centered; Call (`canCall` only), Text, Favorite; then the numbers (tap: conversation). Several numbers: the picker Contacts already uses. Same layout without a photo: the contact's tint and large pale initials. Persian RTL.

## 5. Sync progress
- `page` gains `left`: rows still to come after this page (A counts with `Cursor.getCount` on an `_id` projection; the call-log provider refuses `count(*)`).
- I keeps per kind {done, left} for the current run, in `Saved`, so a relink goes on where it was; a `null` cursor starts a run over. The fraction is over all kinds, never goes down within a run, at most 99% until the end. Shown only when some kind's first page had `more`. An Android without `left` shows no bar.
- Pill, all five tabs: "Syncing 66%"; "Paused 66%" while a call rings or is relayed; out of reach keeps the grey pill with a grey fill; then the normal pill. A tap goes to Settings, whose phone card shows Texts, Calls, Contacts with counts and bars while a run lasts. The fill mirrors in Persian.

## Constraints
- No unit tests; never run or extend test suites. All new strings in English and Persian (`Localizable.xcstrings`). No helper text or captions on screens.
- The same files are touched by all five parts: build in this order 5, 1, 2, 3, 4, one commit each, no parallel writers.
- iPhone code compiles only on GitHub Actions. The user allowed commits and a pushed branch `feat/pins-posters-sync` (2026-11-30: "Yes, feature branch"); main is untouched, merging is the user's call.
- The Galaxy is connected "later" (user). Until then use an emulator for Android; the two emulators that were running on 2026-11-30 may belong to another session: start or check before using. Never `pm grant`; permission taps are the user's. On the Galaxy, first count (counts only, no names) contacts with a phone, starred, and with photos: `adb -s <serial> shell content query --uri content://com.android.contacts/contacts --projection _id:starred:photo_id:photo_file_id:has_phone_number`.
- iPhone install and re-sign are user steps; the signature ends about 2026-12-02.

## Done when
1. Interop scenarios pass; both apps build (CI green); PROTOCOL.md describes `left`, `star`, `starred`, `photo`, `perms.star`.
2. Simulator screenshots (new demo scenarios, en and fa, portraits drawn in code, no real faces) match the mockup for: pinned rows, chat bar, posters with and without a photo, contact page with and without, pill running / paused / out of reach, Settings details. Image comparison in a sub-agent.
3. On the emulator: a contact with a photo and a star gives the right `contacts` item; `star` from a real Swift/Kotlin run or a debug hook flips STARRED; a photo arrives in parts byte-identical; photos wait during a call.
4. On both phones, when connected: star both ways (also while away), a photo changed on the Galaxy shows on the iPhone, first full sync shows the bar without going back, and call sound during a photo transfer has no dropped frames.
5. One fresh-eyes review, findings confirmed and fixed. Evidence reported; what was not run is named.
