# Call helper on HyperOS (Redmi Note 13), 2026-12-02

Phone: Redmi Note 13 (23129RAA4G, SM6225), HyperOS OS2.0 (`ro.miui.ui.version.name` V816), Android 15, adb serial 6905ce0c.
Before this work the call helper never started by itself there (`audio: off`, "Calls ring on the Redmi Note 13"), and once
started over USB the iPhone's voice never reached the caller. Four separate causes, each seen on the phone.

## 1. No mDNS record of the phone's own Wireless debugging
- adbd logs, right after Wireless debugging turns on: `Registering mDNS service adb-6905ce0c-… via native UDS client` then
  `Could not register mDNS service _adb-tls-connect._tcp, error (-65563)` (kDNSServiceErr_ServiceNotRunning). HyperOS
  starts `mdnsd` on demand (`init.svc.mdnsd` empty before, `running` after); adbd's first registration comes too early and
  adbd does not retry while Wireless debugging stays on. Seen after each of 3 restarts.
- Its port is listening (`*:38625`, `adbwifi started on port …`), but `discoverAll("_adb-tls-connect._tcp")` only finds
  the Galaxy's record on the same Wi-Fi. When the registration does succeed (toggled again), iBridge's NSD finds and
  resolves it (both `wlan0` and `wlan1` addresses pass the own-address filter): NSD and the filter were never the problem.
- What an app may read here: `service.adb.tls.port` is empty (SELinux `adbd_prop`; even the shell is denied),
  `/proc/net/tcp*` and `ip_local_port_range` give EACCES. The shell sees the range: 37000–50000.
- Fix (`Adb.scanLoopback`): when mDNS has no new port of this phone, connect to every loopback port in 37000–50000 (then
  the rest of 32768–60999) and keep those whose listener answers an ADB `CNXN` with `STLS` (only adbd's TLS server does).
  32 threads, 300 ms connect timeout: 3.1 s, 7.7 s and 14.4 s on the phone (only adbd's port answered). The connection is
  still TLS with iBridge's paired key, to 127.0.0.1 only, and the helper still has to prove it runs as the shell (DUMP
  broadcast), so a local app posing as adbd gets no further than it could with a fake mDNS record.
- Prior art compared first: Shizuku and libadb-android (mDNS only, `isPortAvailable` bind check), ShizukuPlus (resolve
  timeouts, loopback probes of known ports), KidGuard (same Redmi model: the HyperOS security switch), VibeTTY/ConnectBot
  `AdbPortScanner` (loopback scan with a CNXN handshake), power-warden (`/proc/net/tcp`: unreadable here).

## 2. iBridge may not switch Wireless debugging (no WRITE_SECURE_SETTINGS)
- After a restart `adb_wifi_enabled` is 0. The helper's `pm grant … WRITE_SECURE_SETTINGS` fails with
  `grantRuntimePermission: Neither user 2000 nor current process has android.permission.GRANT_RUNTIME_PERMISSIONS`
  (the shell package holds it; HyperOS refuses it) until Developer options › "USB debugging (Security settings)" is on
  (`persist.security.adbinput` 1, readable by the shell only) **and the phone has restarted**: with the switch on and no
  restart, the grant still failed over Wireless debugging and over USB; after the restart it went through.
- The user turns that switch on (HyperOS may ask for a Mi account); iBridge never does.

## 3. HyperOS stops iBridge
- Background autostart was off for iBridge (`MIUIOP(10008): ignore`): its process was found gone mid-test, and switching
  Autostart off kills it at once. With it on, the service started 2 min after boot by itself.
- iBridge reads it through AppOpsManager op 10008 (`Adb.autostart`), logged as `audio: HyperOS; autostart …`.

## 4. The iPhone's voice played on the Redmi instead of into the call
- The helper's uplink track (`USAGE_CALL_ASSISTANT` + `CALL_REDIRECT_PSTN`) goes to stream MUSIC on this phone and is
  routed like media: to the speaker (device 2) under MODE_CALL_REDIRECT, to the earpiece (device 1) under IN_CALL. On the
  Galaxy it goes to Telephony Tx (device 18). The relay looked healthy (50 frames/s, speech levels) while the caller heard
  nothing; the user heard the iPhone's voice from the Redmi.
- Probe (`tools/call-audio-probe`, mode `route`, mic muted, Redmi away from the listener): with the track's preferred
  device set to the Telephony Tx output (type 18, listed by `AudioManager.getDevicesStatic`) the beeps reached the caller
  in REDIRECT (N) and IN_CALL (O); without it they played on the Redmi (P). Android's audio policy gives an explicitly
  Telephony-Tx-routed MUSIC track the `incall_music_uplink` output (`Telephony Tx` sink, mixed with `voice_tx`).
  Earlier mode `uplink`: J/K (IN_CALL) were heard only through the air, L/M (REDIRECT) not at all.
- Fix (`CallHelper.Relay.checkRoute`): one second into a relay, an uplink track that is not on Telephony Tx is opened
  again with Telephony Tx as its preferred device (the downlink goes on), and every later track is opened that way for
  the helper's life. Since 2026-12-03 the helper also gives REDIRECT back at that moment (§7), so the Redmi's earpiece
  is only held down by the minimum voice volume. The Galaxy reports device 18 and is untouched.
- Real calls after the fix (placed from the iPhone, 2026-12-02 13:25 and 13:28): `relay route 18`, 50–51 frames/s each way,
  0 underruns, track 73 ms; the caller heard the voice and the keypad tones. Not checked by ear: how loud the Redmi's own
  earpiece is (then REDIRECT + minimum volume, as on the Galaxy; since §7 minimum volume only).

## Setup on HyperOS (approved "Steps first", design/mockups/P2-HyperOS.html)
The "Talk on your iPhone" sheet shows, on HyperOS only and only when left: Allow Autostart for iBridge (ticks from op
10008), Turn on "USB debugging (Security settings)", then restart (ticks once the boot count rose after the sheet first
asked; orange "HyperOS didn't allow it yet" when the helper ran and still may not switch), then the usual Wireless
debugging, pairing and code steps. The home screen shows "Calls stop after a restart" (Fix opens the sheet) while either is
missing.

## Evidence of done
- Restart with the cable out, Wi-Fi on, nobody touching it: `Could not register mDNS service` → `adb: no mDNS record of
  this phone; adbd found on [43341] by its loopback ports in 7733 ms` → `helper started over Wireless debugging` →
  `audio: off → ready` (20 s after the service started), `adb_wifi_enabled` back to 0.

## Fresh-eyes review (2026-12-02), fixed
- The home warning stayed after Autostart was fixed (also seen by the user): warnings are worked out again when the app
  comes to the front and when the sheet sees a switch change.
- A phone paired before the HyperOS steps saw every step ticked after its restart while no helper could start: Wireless
  debugging stays a step until a helper runs, and turning it on starts the helper at once (not at the next retry).
- The secure step turned orange before the user was ever asked: only after a restart now. Route checked once per relay,
  not every second. A replaced uplink track can no longer end the relay through a late failure. The Wi-Fi warning wins
  over the HyperOS one. Autostart that HyperOS doesn't report is not asked for.

## Not verified
- The whole "Steps first" sheet from scratch (needs unpairing and taking back the permission); seen: the Autostart step
  and the home warning, with Autostart switched off and on by the user.
- The Galaxy's restart test (its Wi-Fi had to stay off) and a Galaxy call on this build (the iPhone is linked to the
  Redmi). On the Galaxy this build was installed and reached `ready` with a helper started over USB, without HyperOS lines.

## Left (rated, not done)
- A hostile local app answering STLS on a lower port than adbd's gets tried first and its TLS failure stops the start;
  twice in a row makes iBridge forget its pairing (as a fake mDNS record could before; 1×6).
- An app update can stay on the old helper until it dies when the update lands before Wi-Fi is reported (seen twice
  while installing builds; users rarely update; 2×2).
- The first call after each helper start loses about a second of the iPhone's voice while the track is reopened (3×1).

## 5. "Unclear and lagging" at the far side (2026-12-02, measured)
Callers said Behzad's voice (iPhone → Redmi → caller) was unclear and late; the relay counters were healthy. Method: the
Galaxy (adb, USB kept in: an unplug kills shell processes there) answers and records its downlink (`tools/call-audio-probe`
`record`), the Redmi dials it; wall clocks of Mac and phones are aligned over adb to <1 ms. Signal: a 13.8 s TTS clip,
either injected by the probe (`inject`, playing DIR/speech.pcm) or played by the Mac's speaker into a phone's mic;
`tools/call-audio-probe/speech.py` aligns the far copy by cross-correlation and compares 20 ms frames (lost = 15 dB under).
- **Tones are no test of clarity.** A steady 600 Hz tone came back in 40 ms bursts every ~160–200 ms: the call codec
  takes a stationary tone for background noise and sends comfort noise (SID updates). The same setup lost 23 % of the
  tone in one call and 60 % in the next, and in that next call every setup lost ~60 %. Tone onsets are still fine for delay.
- **The Redmi's injection path is not the cause.** Same clip injected: Redmi as iBridge does it (call assistant 16 kHz,
  1-frame buffer, Telephony Tx, REDIRECT) lost 5–6 % of frames, log-spectral distance 8 dB; the Galaxy's own path (Galaxy
  injecting, Redmi recording) lost 4–5 %, 9 dB. A 5-frame buffer and the phone in IN_CALL instead of REDIRECT (the
  track still asking for call redirection) were not measurably different on speech; 3 frames, 48 kHz stereo and 8 kHz
  were only played as tones, so they say nothing about clarity. During a live call the in-call-music output keeps real time (50.3 writes/s, no throttling); the
  `throttle`/`localSR 76700` seen in idle dumps come from tracks played outside calls.
- **HyperOS's HAL treats REDIRECT as call screening** (`AudioVoice: SetMode: call screen device switch called: 4`): the
  call's own uplink/downlink move to the RT proxy (`PAL_DEVICE_IN/OUT_PROXY`), and the plain `voice_tx` output feeds it.
  That path (USAGE_ASSISTANT to Telephony Tx) ran at only 72 % of real time (35.8 writes/s): unusable. In-call music
  (stream type 7) is mixed on top and works. A `VOICE_UPLINK` capture reads digital silence in this mode.
- **The calls are narrowband.** Far side: 4–7 kHz at −53 dB against −21 dB in the source, both directions. The Redmi
  logs `isVoiceOverCellularImsEnabled=false`: its calls go over the circuit-switched network (AMR-NB), not VoLTE.
- **Delay, mouth to far ear** (Mac speaker → phone mic measured at 240 ms by the Redmi's own mic, then subtracted):
  plain Redmi call ≈ 245 ms; through iBridge ≈ 570 ms (two calls, 0.78–0.85 s from the Mac against 0.47–0.50 s plain).
  iBridge adds ≈ 325 ms:

| Stage (iPhone → caller, on the Redmi) | ms |
| --- | --- |
| iPhone input + voice processing, 20 ms frame, mic ring 7, resample, Opus, send ~3 | ~110 (logged ~30) |
| BLE (15 ms interval) | ~8 |
| Android decode | 6 |
| helper jitter queue: 4–5 frames for 10 s after every link stall, else 2 | 40–100, ~65 avg |
| track (one frame) + HAL in-call-music mixing, beyond the mic path | ~140 (track 74) |
| network + far phone (same as a plain call) | ~245 |
  The helper → far ear part (~385 ms) is the probe's steady-state injection (311 ms after the track's own 74). Error
  ±40 ms per stage. The iPhone reports I/O 7.5 ms and input latency 0.9 ms (`audio started`), so the unlogged ~80 ms on
  its side is voice processing, resampling, Opus and BLE that no log separates.
- **Same rig with the Galaxy hosting** (iPhone linked to the Galaxy, calling the Redmi): 0.77–0.80 s from the Mac
  against 0.54–0.55 s in a plain Galaxy call, so iBridge adds ≈ 240 ms there against ≈ 325 ms on the Redmi. Its queue
  was no shallower (avg 3.6 frames); the Galaxy's injection costs ~80 ms over its mic path, the Redmi's in-call music
  ~140. So the Redmi-specific part is ≈ 60–90 ms, in HyperOS's in-call-music mixing, which no track setting changed.
  The November "~150 ms" for the Galaxy was a sum of logged stages, not mouth-to-ear.
- **Tried and dropped:** trimming the helper's queue 1 s after a stall instead of 10 s on the Redmi (queue 3.1 → 2.4
  frames, ~14 ms, no measurable change mouth to ear, twice the silent and dropped frames); a 5 ms iPhone I/O buffer
  (already 7.5 ms, iOS kept it). The silence while the far phone still rings (in-call music runs ~2× fast until the
  call connects, `silent≈45` per second) is unheard and not a fault.
- **Not causes:** clipping (real-voice peaks at the helper −6 to −14 dBFS; tones went in at −12 and arrived at −13), mic
  mute (the voice is mixed after it), AudioFlinger underruns (0).
- Prior art compared: nectarlink (same track, 80 ms buffer, non-blocking writes), Mika (24 kHz, start threshold 20 ms,
  rebuilds a stalled track), AgentCall (48 kHz stereo into `incall_music_uplink` on Qualcomm), gsm2sip#32 (a Redmi's
  `voice_tx` path opens AFE proxy playback that goes nowhere). None reports a quality fix for this path.
- **What would help, outside this path:** VoLTE on the Redmi's SIM (wideband voice, a shorter network leg; the user's
  setting, operator support unknown). Of what iBridge adds (≈240 ms on the Galaxy, ≈325 on the Redmi), the stages both
  phones share, the iPhone side (~110) and the helper's queue (~60), are common code: cutting them changes the
  Galaxy's path too.

## 6. Where the iPhone → caller delay sits, and what could be cut (2026-12-02, both phones)
**Result: nothing was cut in steady state.** The stages both phones share are measured per stage; the two on Android
(queue, track) have no slack that costs nothing, and the largest unexplained part lies on the iPhone's side of the link.

Method: the Mac plays an 11.3 s TTS clip at an exact time (`tools/call-audio-probe/macplay.swift`) into the iPhone's mic;
the helper logs when each uplink frame arrives and its four 5 ms levels (`AUDIO_TUNE --ei trace <s>`: levels, no sound),
and `trace.py` matches the clip's levels against them: mouth → helper per frame, to a few ms. The far phone records as in
§5 (`speech.py`). New once-a-second fields: helper `upGap` (ms between arrivals) and `upWait` (ms each frame waited in
the queue), app `up gap link … decoded …` and `decoder holds`. Six calls answered on the iPhone (four with the Galaxy
hosting, two with the Redmi), three phone-to-phone probe calls.

| Stage (medians) | Galaxy hosts | Redmi hosts |
| --- | --- | --- |
| mouth → helper, to a frame's first sample (≤10 ms of it is the Mac's speaker) | 134–142 | 139–146 |
| helper queue (`upWait`) | 40–55 calm, 75–100 for 10 s after a gap | 45–65 |
| track | 72 | 73 |
| after the track: HAL mixing, network, far phone (what is left of the total) | ≈ 345 | ≈ 370 |
| **mouth → far ear** | **≈ 570–620** | **≈ 630–670** |

- **Mouth → helper is the same on both hosts, and half of it is not located.** What the logs and the design account
  for: one 20 ms frame, Opus look-ahead ~6.5 (assumed: libopus's figure, Apple's encoder not measured), I/O buffer and
  mic ring ~7, Bluetooth ~15 (7.5 average wait for a 15 ms connection event plus late events; the iPhone's write to
  Android's callback is not timed), Android's stack and decode ~7: ≈ 58 ms. `encoder holds 0`, `decoder holds 0`,
  `lag send 0/0`. The other ≈ 70 ms is a remainder somewhere between the iPhone's microphone and Android's link
  callback (placed the next day, below: mostly voice processing). Ruled out: Mic Mode. iOS picks Voice
  Isolation for iBridge by itself (`ideal mic mode is Voice_Isolation`); switching to Standard mid-call moved the
  median from 142 to 138 ms.
- **The helper's queue is as short as the link allows.** Frames arrive 11 ms late at the median, 21 at the 90th
  percentile, 48 at the 99th (gaps of 45 ms about once a second, when a connection event is missed; `lag send` is 0,
  so they come from the radio, not from either app). The traced arrivals of a calm call and a stormy one were replayed
  through other policies (shorter hold, a hold that covers only 1–3 extra frames, a queue that counts ms instead of
  frames, 1–20 ms margins): every one that waits less plays more silent frames, about in proportion (calm: 46 ms and 7
  silent frames today, 42 and 8 with a 1 s hold; stormy: 75 and 118 against 55 and 145). Left as it is.
- **A call's start: a trade, built but off (`upSettle` 0).** A call begins with a burst and often a gap right after it;
  that gap arms the 10 s hold with the burst still queued. With `AUDIO_TUNE --ei upSettle 250`, a dry queue in the
  uplink's first 5 s arms no hold (counted again when the track is opened again or a new helper resumes the relay).
  Seen on calls, `upWait` avg per second: Galaxy without it 122, 133, 63, then 72 until second 15; with it 66, 81,
  then 46, and in a call with a 300 ms gap at second 4 back to 35 by second 7. Redmi without it 119 for 11 s, with it
  121, 76, then 48. Calls without an early gap are the same either way (one Galaxy call without it sat at 40 ms from
  second 3). Replaying the six calls' arrivals both ways: in the two with an early gap the first 15 s wait 12–18 ms
  less on average and hold 1–1.5 more silent frames; the other four do not change. No far-ear figure stands behind
  it: the far clock was missing on two of the Galaxy's calls, and the Redmi pair (690 against 651 ms) aligned too
  poorly to trust (correlation under 0.2) and differed in the track being opened again.
- **The track cannot go lower.** Both phones refuse a low-latency track on the in-call-music output (`performance mode
  0` for 48 kHz mono, probe phases L–O); a 10 ms buffer starves it on both (50 underruns/s, as half a frame did in
  November). 72–74 ms stays.
- **MediaCodec's Opus costs ~5 ms per frame each way** (decode 4–6 ms average, 9–18 max; `OPUS_CHECK`: 980 ms for 50
  frames through both codecs). An in-process decoder would save about that. Not done: a new dependency for 5 ms.
- **Placed 2026-12-03: about 50 of the ≈ 70 ms are the iPhone's voice processing.** One call (Galaxy hosting) with the
  iPhone's `audio.tune` `vp` switched between plays, mouth → helper median (min): on 141–150 (112–128), bypassed
  102–105 (84–86), off 92 (74–76); far ear 585–615, 565–567, 550–573 ms. So Apple's voice processing costs ≈ 40 ms
  as processing and ≈ 10 more for the unit itself (off also gets a 5 ms I/O buffer instead of 7.5). iOS does not report
  it: unit and node latency read 0.0 ms, and a mic buffer's first sample is 10.5 ms old on arrival with it and 7.1
  without (`lag capture`). The far phone lost 4.6–6.3 % of the clip's frames with it on and 0–0.2 % without: it also
  eats part of a loudspeaker's speech (not tried with a real voice). ≈ 25 ms stay unplaced (Apple's encoder, the
  radio).
- **What could still be cut is on the iPhone:** without voice processing there is no echo cancelling, so it cannot
  simply be switched off; it could be where no echo path exists (a headset or AirPods), about −50 ms there: a product
  decision, not made. Also 10 ms frames (−10 ms, a protocol change) and the 5 ms capture timer (−2.5).
- Rig notes: the Redmi does not answer over adb (the Galaxy does: `input keyevent KEYCODE_CALL`); its downlink record
  sometimes gives no timestamps (clock.txt then holds read-return times, and record.log says so); the network leg
  moves in 20 ms steps between plays, so compare helper-side ms, and use the far ear for the total and for lost frames.

## 7. The iPhone's voice "almost gone" or not understandable through the Redmi (2026-12-03, fixed in the helper)
The user, with one iPhone on each Android phone: calls sounded fine one way, and the Redmi side's voice came through at
"5 %" or could not be understood. Reproduced without iPhones or anyone talking: `tools/call-audio-probe` `early` makes
the Redmi behave as the helper does (mic muted, the mode, the downlink record, the uplink track playing the clip; not
the minimum voice volume, so its earpiece plays the far side at the user's volume), the
other phone records, calls placed and answered over adb.
- **Cause: MODE_CALL_REDIRECT on HyperOS.** Its HAL takes that mode for call screening. In it the injected voice reaches
  the caller only while the caller's side is quiet: with sound coming back (an open microphone at the far end is
  enough; two phones in one room, as in the user's test, is the worst case) it is turned down or cut.

| Redmi injects the clip, Galaxy records | level at the Galaxy | lost frames | correlation |
| --- | --- | --- | --- |
| REDIRECT, Galaxy's microphone muted | steady −16…−20 dBFS | 6–9 % | 0.65 |
| REDIRECT, Galaxy's microphone open (received call) | full for 4 s, −40 for 25 s, then −72 | most of the call | 0.0–0.4 |
| REDIRECT, then IN_CALL in the same call, microphone open | −25…−50, then steady −17 | 27–38 %, then 6–7.5 % | 0.1–0.2, then 0.66 |
| IN_CALL from the start, received and placed | steady −17 | 6–7.5 % | 0.67–0.83 |
| both phones injecting, Redmi in IN_CALL | steady −17 | 6–17 % | 0.3–0.66 |
| both phones injecting, Redmi in REDIRECT | −22…−41 | 26–36 % | 0.11–0.25 |

- In IN_CALL the Redmi still reads the far side (−14 dBFS while the Galaxy injected), and the Galaxy in REDIRECT is not
  turned down by the Redmi talking (the Redmi read a steady −14 dBFS): the Galaxy keeps REDIRECT.
- **Fix (`CallHelper`):** a phone whose uplink needs the explicit Telephony Tx route (`explicitTx`, found one second into
  a helper's first relay) gives REDIRECT back at that moment and never takes it in later relays; mic mute and the
  minimum voice volume stay. Not checked: how loud the Redmi's own earpiece is in IN_CALL at that volume. Left: each
  new helper's first relay still spends its first second in REDIRECT (a helper restarted mid-call included).
- **Wrong turns, kept so nobody repeats them.** (1) The iPhone test build: not it; the far side's sound reached the
  iPhone's earpiece stage at −22 dBFS, and the audio restart 0.1 s into a call happens with and without the measuring
  lines. (2) A call dialed on LTE falling back to 3G while it rings: happens on working calls too. (3) The uplink
  output opening 45 ms before the HAL's "call screen device switch": true of the one silent call, but three calls with
  the wait switched off carried sound, and the fault shows with the output opened long after the switch.
- **Confirmed by the user on real calls through the iPhones, 2026-12-03: "works great on Redmi".** Keep it as it is: an
  `explicitTx` phone never relays in MODE_CALL_REDIRECT. Anyone changing the helper's mode, mute or volume handling
  runs the probe's `early` test with the far microphone open first (verify §2c); the rule is in REVIEW.md.
