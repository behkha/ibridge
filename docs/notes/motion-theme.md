# Motion and theme on the iPhone (2026-12-01)

Mockup: design/mockups/M8-MotionTheme.html, https://claude.ai/artifact/LvLje7svTm1Rp6CemiJw6K. Approved by the user 2026-12-01, every recommended option; iPhone only now.

| Decision | Approved | Reference |
|---|---|---|
| Dark palette | Black; light contrast fixed | — |
| Theme control | Three segments | T1 pinterest.com/pin/719027896793747014 |
| Theme change | Radial wipe | T1 |
| Pairing done | Code to tick | L1 pin/1110770695653884117 |
| Link | Dots to name | P2 pin/68747768930 |
| Disconnect | Dots fall, once | D1 pin/1110770695660969987 |
| Unlink | Keep the question, then ring falls, card closes | D1, M2 |
| Pill tap | Drop-down card | M2 pin/1110770695655493119 |
| Row to page | Row to thread, forward only | M3 pin/963488914053352833 |
| Lists, counts, texts | Push and roll | R1 (M3's pin), R3 pin/1110770695659777245, R4 pin/914864111794765870 |
| Call strip | System zoom (iOS 18+) | none |
| Small | Sync tick, Copy letters, Digit pop | P1 pin/6262886976623125, P2, P3 pin/1110770695654247307 |

The measured tables live in `ios/iBridge/UI/Motion.swift` (`Table`), as sampled from the pins; `.table(…)` plays them, never a fitted curve.

## Timings (ms from the trigger)
- **L1** solid at 0; width to a dot 0–233; hold to 317; grows to 52/48 by 533, holds to 667, settles 783; tick 320–720; words 283–950; heading gone by 170. Screen closes at 1250 (was at once).
- **P2** letters drop 20 apart, gone by 230; width to 79% in 333; dots in 270–500; wave 470 each, 100 apart, from 1000, again every 770 while waiting; hop 1770–2033; width out 267 with 17% overshoot; letters in from +750. Never shorter than the pin: the link shows green 2033 after it started.
- **D1** rise 0–600, hold, collapse 770–1400, rest to 2800. Once when the link drops or iBridge opens. Phone back: the ring forms (600), then the strip leaves.
- **M2** width 200, height 215, dim 76% in 183, rows from 100 every 42. Closes in 167.
- **M3** 500; list gone 50–400; composer 100–500.
- **R1** 400; new row seen from 0, 40% at 100, 100% at 300, its content 27 pt from 100. **R3** 500. **R4** 470, 233 apart, 12 pt.
- **P1** line 0–367, tick 334–600, title on its table 33–530. **P3** 150 and 200, by eye.
- **T1** thumb 233; old screen to grey 0–80; disc 67–150. To light: twice as long.

## Rules
- Reduce Motion: a 200 ms crossfade; nothing repeats.
- In the background nothing runs; a change there shows its end state on return.
- While a relayed call runs nothing repeats and no dots fall; one-time moves only.
- Persian mirrors sideways moves; joined letters move a word at a time.
- Theme: `appearance` in UserDefaults (light, dark, system), applied to every window (`overrideUserInterfaceStyle`), so sheets and dialogs follow. `preferredColorScheme(nil)` is not used: it does not go back to the system.

## Differences from the references
See each option's "Differences" in the mockup. Also: the status bar hides while the drop-down card is open (dark digits on the dim would not read).

## Done when
1. Settings: each segment changes every screen, sheet and dialog; kept after relaunch; System follows iOS while open.
2. Galaxy Bluetooth off: strip comes in with the dots, pill says Out of reach. On: ring forms, strip leaves, pill plays dots to name.
3. Pair by QR and by code: tick, then Messages. 4. Unlink: ring falls, card closes.
5. Pill: card opens and closes, text in it readable, tabs under it untouched. 6. Row and photo open with the flight; swipe back works.
7. New text: push, badge rolls; in the chat the bubble rises. 8. Strip ↔ call screen; sound untouched. 9. Sync end, Copy, keypad.
10. Light, dark, English, Persian, Reduce Motion, background.

## Runs
- CI 46709652487, 46734753755 (37d0bb6) green; 86 screenshots read against the mockup in light and dark, English and Persian; still frames of link, dots and tick match.
- iPhone 17, iOS 27.2.1, 2026-12-02, by the user's eye: flows 1, 2, 5, 6, 7, 8, 9 good. Not recorded; not tried: 3, 4, Persian and Reduce Motion (10).
