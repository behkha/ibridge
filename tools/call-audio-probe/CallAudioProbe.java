package app.ibridge.probe;

import android.media.AudioAttributes;
import android.media.AudioDeviceInfo;
import android.media.AudioFormat;
import android.media.AudioRecord;
import android.media.AudioTimestamp;
import android.media.AudioTrack;
import android.os.Binder;
import android.os.Build;
import android.os.IBinder;
import android.os.SystemClock;

import java.io.FileOutputStream;
import java.io.IOException;
import java.lang.reflect.Method;
import java.util.Locale;

/**
 * Phase-2 feasibility spike, throwaway. Runs as the shell user (uid 2000, which holds
 * CALL_AUDIO_INTERCEPTION) through app_process and checks whether this phone lets the
 * shell hear a cellular call's far side (downlink) and play into it (uplink).
 *
 *   check    no call needed: is the HAL interceptable, what happens outside a call
 *   run W P  wait up to W s for a call, then four P-second phases (see PHASES)
 *   restore  unmute the mic after a killed run (a taken audio mode is tied to this
 *            process's Binder token, so AudioService drops it when the process dies)
 *   stop     kill an armed or running probe
 *   uplink W P  no file: which setting lets the injected beeps reach the far phone (2026-12-02, Redmi Note 13):
 *            J IN_CALL mic on (1 beep), K IN_CALL mic muted (2), L REDIRECT mic on (3), M REDIRECT mic muted (4).
 *   route W P  no file, mic muted: the uplink track routed explicitly to Telephony Tx (AOSP then picks the
 *            in-call-music output): N REDIRECT (1 beep), O IN_CALL (2), P IN_CALL without it (3, the control).
 *   listen W P  like run, but writes no file and asks the open questions: phases E-H (1-4 beeps on
 *            the far phone) test whether the Galaxy's earpiece goes quiet. Starts once the call is
 *            ACTIVE (precise call state), so an outgoing call's ringing is skipped.
 *
 * The AudioRecord/AudioTrack are built the way AudioManager's hidden
 * getCallDownlinkExtractionAudioRecord / getCallUplinkInjectionAudioTrack build them
 * (VOICE_DOWNLINK / USAGE_CALL_ASSISTANT + CALL_REDIRECT_PSTN), without a Context.
 * Call and microphone audio is written to /data/local/tmp/ibridge-probe on the phone only; delete it after a test.
 */
public final class CallAudioProbe {
    static final int RATE = 16_000;
    static final int FRAME = RATE / 50;              // 20 ms of samples
    static final String DIR = "/data/local/tmp/ibridge-probe";
    static final String PKG = "com.android.shell";

    static final int MODE_NORMAL = 0, MODE_IN_CALL = 2, MODE_CALL_REDIRECT = 5;
    static final int CALL_REDIRECT_PSTN = 1;
    static final int SOURCE_VOICE_UPLINK = 2, SOURCE_VOICE_DOWNLINK = 3;
    static final int USAGE_CALL_ASSISTANT = 17;

    /** A: plain IN_CALL, 1 beep. B: this phone's mic muted, 2 beeps. C: MODE_CALL_REDIRECT, 3 beeps.
     *  D: back in IN_CALL, 500 ms tone on/off, recorded from VOICE_UPLINK to prove the injection. */
    static final String PHASES = "ABCD";

    static Object audio;                             // IAudioService
    static final IBinder TOKEN = new Binder();
    static volatile int beeps = 1;                   // beeps per 2 s cycle; 0 = square 500/500
    static volatile boolean stop;                    // ends the uplink writer
    static volatile boolean micWasMuted;
    static volatile long toneStartNs;                // writer: when the last tone burst was written
    static volatile boolean modeTaken, micMuted;

    public static void main(String[] args) throws Exception {
        String cmd = args.length > 0 ? args[0] : "check";
        audio = audioService();
        log("sdk=%d %s %s build=%s", Build.VERSION.SDK_INT, Build.MANUFACTURER, Build.MODEL, Build.DISPLAY);
        log("mode=%d interceptable=%s micMuted=%s", mode(), interceptable(), call("isMicrophoneMuted"));
        switch (cmd) {
            case "check": check(); break;
            case "restore": setMicMute(false); break;
            case "mute": setMicMute(true); log("microphone muted (undo: restore)"); break;
            case "run": run(arg(args, 1, 60), arg(args, 2, 12)); break;
            case "listen": listen(arg(args, 1, 600), arg(args, 2, 15)); break;
            case "uplink": uplink(arg(args, 1, 600), arg(args, 2, 15)); break;
            case "route": route(arg(args, 1, 600), arg(args, 2, 15)); break;
            case "inject": Inject.run(arg(args, 1, 600), arg(args, 2, 12), args.length > 3 ? args[3] : "ABCDE"); break;
            case "early": Inject.early(arg(args, 1, 60), arg(args, 2, 47), arg(args, 3, 0), args.length > 4 ? args[4] : ""); break;
            case "record": Inject.record(arg(args, 1, 600), arg(args, 2, 90), false); break;
            case "tap": Inject.record(arg(args, 1, 600), arg(args, 2, 90), true); break;
            case "mic": Inject.mic(arg(args, 1, 30)); break;
            case "stop":
                Runtime.getRuntime().exec(new String[] {"pkill", "-f", "app.ibridge.probe.CallAudioProbe (run|listen|uplink|route|inject|early|record|tap|mic) "}).waitFor();
                log("armed/running probes killed"); break;
            default: log("usage: check | mute | run|listen|uplink|route <waitSec> <phaseSec> | inject <waitSec> <phaseSec> [phases] | early <waitSec> <phaseSec> <delayMs> [incall|nomode] | record|tap <waitSec> <sec> | mic <sec> | restore | stop");
        }
        System.exit(0);
    }

    // ---- no call -------------------------------------------------------------------------

    static void check() {
        try {
            AudioRecord r = downlinkRecord();
            log("downlink record outside a call: state=%d", r.getState());
            r.startRecording();
            short[] buf = new short[FRAME];
            int n = r.read(buf, 0, FRAME);
            log("  read %d samples, rms %.1f dBFS, routed %s", n, dbfs(buf, Math.max(n, 0)), dev(r.getRoutedDevice()));
            r.stop(); r.release();
        } catch (Throwable t) { log("downlink record outside a call refused: %s", cause(t)); }
        try {
            AudioTrack t = uplinkTrack();
            log("uplink track outside a call: state=%d", t.getState());
            // Opened, never played: outside a call nothing drains the call's output, so a played frame stays active there
            // after this process is gone and the phone's audio retries its failing write ~80 times a second (Galaxy,
            // 2026-12-02: `teletx_out-proxy_write_playback_buffer: failed` until the next call drained it).
            t.release();
        } catch (Throwable t) { log("uplink track outside a call refused: %s", cause(t)); }
    }

    // ---- during a call -------------------------------------------------------------------

    static void run(int waitSec, int phaseSec) throws Exception {
        Runtime.getRuntime().addShutdownHook(new Thread(CallAudioProbe::restore));
        // app_process dies on an uncaught exception in any thread without running hooks: restore first.
        Thread.setDefaultUncaughtExceptionHandler((th, e) -> { log("crash in %s: %s", th.getName(), e); restore(); System.exit(1); });
        long deadline = SystemClock.elapsedRealtime() + waitSec * 1000L;
        log("waiting up to %d s for a call (mode %d = IN_CALL)", waitSec, MODE_IN_CALL);
        int last = -2;
        long beat = 0;
        while (mode() != MODE_IN_CALL) {
            int m = mode();
            if (m != last) { log("mode %d", m); last = m; }
            if (SystemClock.elapsedRealtime() - beat > 15_000) { beat = SystemClock.elapsedRealtime(); log("still waiting"); }
            if (SystemClock.elapsedRealtime() > deadline) { log("no call came; stopping"); return; }
            SystemClock.sleep(100);
        }
        long callAt = SystemClock.elapsedRealtime();
        micWasMuted = Boolean.TRUE.equals(call("isMicrophoneMuted"));
        log("call is up (mode %d); interceptable=%s", mode(), interceptable());
        SystemClock.sleep(1000);

        AudioTrack track = timed("uplink track", CallAudioProbe::uplinkTrack);
        AudioRecord record = timed("downlink record", CallAudioProbe::downlinkRecord);
        if (track == null && record == null) return;

        Down down = record != null ? new Down(record) : null;
        Thread up = track != null ? new Thread(() -> writer(track), "uplink") : null;
        if (down != null) down.start();
        if (up != null) up.start();
        log("open + started %d ms after the call came up (incl. a 1 s settle)", SystemClock.elapsedRealtime() - callAt);

        try {
            for (char p : PHASES.toCharArray()) {
                if (mode() == MODE_NORMAL && !modeTaken) { log("call ended"); break; }
                switch (p) {
                    case 'A': beeps = 1; break;
                    case 'B': beeps = 2; setMicMute(true); break;
                    case 'C': beeps = 3; setMicMute(micWasMuted); takeMode(MODE_CALL_REDIRECT); break;
                    case 'D':
                        giveBackMode();
                        if (down != null) { down.finish(); down = null; }
                        beeps = 0;
                        Up upRec = new Up();
                        if (upRec.record != null) upRec.start();
                        phase(p, phaseSec, null, track, upRec);
                        if (upRec.record != null) upRec.finish();
                        continue;
                }
                phase(p, phaseSec, down, track, null);
            }
        } finally {
            stop = true;
            restore();
            if (up != null) up.join(500);
            if (down != null) down.finish();
            if (track != null) { try { track.stop(); } catch (Throwable ignored) { } track.release(); }
        }
        log("done; far-side audio is in %s/downlink.pcm (16 kHz mono s16le, stays on the phone)", DIR);
    }

    static void phase(char p, int sec, Down down, AudioTrack track, Up upRec) {
        log("---- phase %c: mode=%d micMuted=%s beeps=%s", p, mode(), call("isMicrophoneMuted"),
                beeps == 0 ? "square" : String.valueOf(beeps));
        AudioTimestamp ts = new AudioTimestamp();
        for (int s = 0; s < sec; s++) {
            SystemClock.sleep(1000);
            StringBuilder line = new StringBuilder(String.format(Locale.US, "%c t=%2d mode=%d", p, s + 1, mode()));
            if (down != null) line.append(" | ").append(down.second());
            line.append(" micMuted=").append(call("isMicrophoneMuted"));
            if (upRec != null) line.append(" | ").append(upRec.second());
            if (track != null) {
                long lat = -1;
                if (track.getTimestamp(ts)) {
                    long written = Up.written;
                    double aheadMs = (written - ts.framePosition) * 1000.0 / RATE;
                    lat = Math.round(aheadMs - (System.nanoTime() - ts.nanoTime) / 1e6);   // written but not yet played
                    if (lat < 0) lat = 0;
                }
                line.append(String.format(Locale.US, " | up queued=%sms halLat=%s underruns=%d routed=%s",
                        lat < 0 ? "?" : lat, hiddenLatency(track), track.getUnderrunCount(), dev(track.getRoutedDevice())));
            }
            log("%s", line);
        }
    }


    // ---- listen: does the Galaxy's earpiece go quiet? (no file written) ------------------

    static final int STREAM_VOICE_CALL = 0;
    static volatile int volWas = -1;

    static void listen(int waitSec, int phaseSec) throws Exception {
        Runtime.getRuntime().addShutdownHook(new Thread(CallAudioProbe::restore));
        Thread.setDefaultUncaughtExceptionHandler((th, e) -> { log("crash in %s: %s", th.getName(), e); restore(); System.exit(1); });
        long deadline = SystemClock.elapsedRealtime() + waitSec * 1000L;
        log("waiting up to %d s for an ACTIVE call (incoming answered, or outgoing picked up)", waitSec);
        String last = "";
        while (true) {
            String st = preciseState();
            if (!st.equals(last)) { log("call state: %s (mode %d)", st, mode()); last = st; }
            if (st.contains("Foreground call state: 1,")) break;
            if (SystemClock.elapsedRealtime() > deadline) { log("no call came; stopping"); return; }
            SystemClock.sleep(200);
        }
        long callAt = SystemClock.elapsedRealtime();
        micWasMuted = Boolean.TRUE.equals(call("isMicrophoneMuted"));
        log("call ACTIVE (mode %d); voice volume %s, min %s, max %s", mode(),
                callInt("getStreamVolume", STREAM_VOICE_CALL), callInt("getStreamMinVolume", STREAM_VOICE_CALL),
                callInt("getStreamMaxVolume", STREAM_VOICE_CALL));
        AudioTrack track = timed("uplink track", CallAudioProbe::uplinkTrack);
        AudioRecord record = timed("downlink record", CallAudioProbe::downlinkRecord);
        Down down = record != null ? new Down(record, false) : null;
        Thread up = track != null ? new Thread(() -> writer(track), "uplink") : null;
        if (down != null) down.start();
        if (up != null) up.start();
        setMicMute(true);
        log("open + started %d ms after ACTIVE; Galaxy mic muted for the whole test", SystemClock.elapsedRealtime() - callAt);
        try {
            for (char p : "EFGH".toCharArray()) {
                if (mode() == MODE_NORMAL && !modeTaken) { log("call ended"); break; }
                switch (p) {
                    case 'E': beeps = 1; log(">>> E: plain IN_CALL. Galaxy earpiece should carry the far side"); break;
                    case 'F': beeps = 2; takeMode(MODE_CALL_REDIRECT); log(">>> F: MODE_CALL_REDIRECT. Is the earpiece quiet?"); break;
                    case 'G': beeps = 3; giveBackMode(); setVoiceVolume(true); log(">>> G: IN_CALL, voice volume at minimum. Is the earpiece quiet?"); break;
                    case 'H': beeps = 4; takeMode(MODE_CALL_REDIRECT); log(">>> H: REDIRECT + volume minimum"); break;
                }
                phase(p, phaseSec, down, track, null);
            }
        } finally {
            stop = true;
            restore();
            if (up != null) up.join(500);
            if (down != null) down.finish();
            if (track != null) { try { track.stop(); } catch (Throwable ignored) { } track.release(); }
        }
        log("listen done (nothing was written to a file)");
    }

    static void route(int waitSec, int phaseSec) throws Exception {
        Runtime.getRuntime().addShutdownHook(new Thread(CallAudioProbe::restore));
        Thread.setDefaultUncaughtExceptionHandler((th, e) -> { log("crash in %s: %s", th.getName(), e); restore(); System.exit(1); });
        android.media.AudioDeviceInfo tx = null;
        for (android.media.AudioDeviceInfo d : (android.media.AudioDeviceInfo[]) android.media.AudioManager.class
                .getMethod("getDevicesStatic", int.class).invoke(null, android.media.AudioManager.GET_DEVICES_OUTPUTS)) {
            log("output device type %d id %d %s", d.getType(), d.getId(), d.getProductName());
            if (d.getType() == android.media.AudioDeviceInfo.TYPE_TELEPHONY) tx = d;
        }
        if (tx == null) { log("no Telephony Tx device listed"); return; }
        long deadline = SystemClock.elapsedRealtime() + waitSec * 1000L;
        log("waiting up to %d s for an ACTIVE call", waitSec);
        while (!preciseState().contains("Foreground call state: 1,")) {
            if (SystemClock.elapsedRealtime() > deadline) { log("no call came; stopping"); return; }
            SystemClock.sleep(200);
        }
        micWasMuted = Boolean.TRUE.equals(call("isMicrophoneMuted"));
        setMicMute(true);
        takeMode(MODE_CALL_REDIRECT);
        AudioTrack track = timed("uplink track", CallAudioProbe::uplinkTrack);
        if (track == null) { restore(); return; }
        log("setPreferredDevice(Telephony Tx id %d): %s", tx.getId(), track.setPreferredDevice(tx));
        AudioRecord record = timed("downlink record", CallAudioProbe::downlinkRecord);
        Down down = record != null ? new Down(record, false) : null;
        Thread up = new Thread(() -> writer(track), "uplink");
        if (down != null) down.start();
        up.start();
        try {
            for (char p : "NOP".toCharArray()) {
                if (mode() == MODE_NORMAL && !modeTaken) { log("call ended"); break; }
                switch (p) {
                    case 'N': beeps = 1; log(">>> N: REDIRECT, Telephony Tx"); break;
                    case 'O': beeps = 2; giveBackMode(); log(">>> O: IN_CALL, Telephony Tx"); break;
                    case 'P': beeps = 3; log(">>> P: IN_CALL, no preferred device: %s", track.setPreferredDevice(null)); break;
                }
                phase(p, phaseSec, down, track, null);
            }
        } finally {
            stop = true;
            restore();
            up.join(500);
            if (down != null) down.finish();
            try { track.stop(); } catch (Throwable ignored) { }
            track.release();
        }
        log("route done (nothing was written to a file)");
    }

    static void uplink(int waitSec, int phaseSec) throws Exception {
        Runtime.getRuntime().addShutdownHook(new Thread(CallAudioProbe::restore));
        Thread.setDefaultUncaughtExceptionHandler((th, e) -> { log("crash in %s: %s", th.getName(), e); restore(); System.exit(1); });
        long deadline = SystemClock.elapsedRealtime() + waitSec * 1000L;
        log("waiting up to %d s for an ACTIVE call", waitSec);
        while (!preciseState().contains("Foreground call state: 1,")) {
            if (SystemClock.elapsedRealtime() > deadline) { log("no call came; stopping"); return; }
            SystemClock.sleep(200);
        }
        micWasMuted = Boolean.TRUE.equals(call("isMicrophoneMuted"));
        log("call ACTIVE (mode %d, mic muted %s)", mode(), micWasMuted);
        AudioTrack track = timed("uplink track", CallAudioProbe::uplinkTrack);
        AudioRecord record = timed("downlink record", CallAudioProbe::downlinkRecord);
        Down down = record != null ? new Down(record, false) : null;
        Thread up = track != null ? new Thread(() -> writer(track), "uplink") : null;
        if (down != null) down.start();
        if (up != null) up.start();
        try {
            for (char p : "JKLM".toCharArray()) {
                if (mode() == MODE_NORMAL && !modeTaken) { log("call ended"); break; }
                switch (p) {
                    case 'J': beeps = 1; setMicMute(false); log(">>> J: IN_CALL, mic on"); break;
                    case 'K': beeps = 2; setMicMute(true); log(">>> K: IN_CALL, mic muted"); break;
                    case 'L': beeps = 3; setMicMute(false); takeMode(MODE_CALL_REDIRECT); log(">>> L: REDIRECT, mic on"); break;
                    case 'M': beeps = 4; setMicMute(true); log(">>> M: REDIRECT, mic muted"); break;
                }
                phase(p, phaseSec, down, track, null);
            }
        } finally {
            stop = true;
            restore();
            if (up != null) up.join(500);
            if (down != null) down.finish();
            if (track != null) { try { track.stop(); } catch (Throwable ignored) { } track.release(); }
        }
        log("uplink done (nothing was written to a file)");
    }

    static String preciseState() {
        try {
            Process pr = Runtime.getRuntime().exec(new String[] {"dumpsys", "telephony.registry"});
            java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(pr.getInputStream()));
            String line;
            StringBuilder found = new StringBuilder();      // every SIM's state: the call may be on the second one
            while ((line = r.readLine()) != null) {
                int i = line.indexOf("mPreciseCallState=");
                if (i >= 0) found.append(found.length() == 0 ? "" : " | ").append(line, i + 18, Math.min(line.length(), i + 90));
            }
            pr.destroy();
            return found.length() == 0 ? "?" : found.toString();
        } catch (IOException e) { return "error " + e; }
    }

    static Object callInt(String name, int arg) {
        try { return audio.getClass().getMethod(name, int.class).invoke(audio, arg); }
        catch (Throwable t) { return "error " + cause(t); }
    }

    /** IAudioService.setStreamVolume(stream, index, flags, callingPackage). */
    static void setVoiceVolume(boolean toMin) {
        try {
            if (toMin && volWas < 0) volWas = (Integer) callInt("getStreamVolume", STREAM_VOICE_CALL);
            int idx = toMin ? (Integer) callInt("getStreamMinVolume", STREAM_VOICE_CALL) : volWas;
            if (idx < 0) return;
            audio.getClass().getMethod("setStreamVolume", int.class, int.class, int.class, String.class)
                    .invoke(audio, STREAM_VOICE_CALL, idx, 0, PKG);
            log("voice volume set to %d, now %s", idx, callInt("getStreamVolume", STREAM_VOICE_CALL));
            if (!toMin) volWas = -1;
        } catch (Throwable t) { log("setStreamVolume refused: %s", cause(t)); }
    }

    // ---- uplink: beeps into the call -----------------------------------------------------

    static void writer(AudioTrack track) {
        track.play();
        short[] buf = new short[FRAME];
        long n = 0;                                  // samples since start
        boolean wasOn = false;
        while (!stop) {
            boolean anyOn = false;
            for (int i = 0; i < FRAME; i++, n++) {
                boolean on = toneAt(n);
                anyOn |= on;
                buf[i] = on ? (short) (8000 * Math.sin(2 * Math.PI * 1000 * n / RATE)) : 0;
            }
            if (anyOn && !wasOn) toneStartNs = System.nanoTime();
            wasOn = anyOn;
            int w = track.write(buf, 0, FRAME);     // blocking: paces at the call's clock
            if (w < 0) { log("uplink write error %d", w); return; }
            Up.written += w;
        }
    }

    static boolean toneAt(long n) {
        int b = beeps;
        if (b == 0) return (n % RATE) < RATE / 2;   // 500 ms on, 500 ms off
        long inCycle = n % (2L * RATE);              // 2 s cycle
        long slot = inCycle / (RATE / 5);            // 200 ms slots: on, off, on, off...
        return slot % 2 == 0 && slot / 2 < b;
    }

    // ---- downlink: far side to a file, with timing ---------------------------------------

    static final class Down extends Thread {
        final AudioRecord record;
        long frames, reads, maxGapNs, lastReadNs, sumSq, count, firstSoundNs, startNs;
        volatile double lastLatMs = -1;
        volatile boolean done;
        FileOutputStream out;
        final boolean toFile;

        Down(AudioRecord r) { this(r, true); }
        Down(AudioRecord r, boolean toFile) { super("downlink"); record = r; this.toFile = toFile; }

        @Override public void run() {
            try {
                if (toFile) { new java.io.File(DIR).mkdirs(); out = new FileOutputStream(DIR + "/downlink.pcm"); }
                startNs = System.nanoTime();
                record.startRecording();
                short[] buf = new short[FRAME];
                byte[] bytes = new byte[FRAME * 2];
                AudioTimestamp ts = new AudioTimestamp();
                while (!done && !stop) {
                    int n = record.read(buf, 0, FRAME);
                    if (n < 0) { log("downlink read error %d", n); return; }
                    long now = System.nanoTime();
                    synchronized (this) {
                        if (lastReadNs != 0) maxGapNs = Math.max(maxGapNs, now - lastReadNs);
                        lastReadNs = now;
                        reads++;
                        frames += n;
                        for (int i = 0; i < n; i++) { sumSq += (long) buf[i] * buf[i]; }
                        count += n;
                        if (firstSoundNs == 0 && dbfs(buf, n) > -60) firstSoundNs = now;
                    }
                    if (record.getTimestamp(ts, AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS) {
                        // capture time of the newest sample we hold, against now
                        double newestAt = ts.nanoTime + (frames - ts.framePosition) * 1e9 / RATE;
                        lastLatMs = (now - newestAt) / 1e6;
                    }
                    if (out == null) continue;
                    for (int i = 0; i < n; i++) { bytes[2 * i] = (byte) buf[i]; bytes[2 * i + 1] = (byte) (buf[i] >> 8); }
                    out.write(bytes, 0, n * 2);
                }
            } catch (IOException e) {
                log("downlink file: %s", e);
            }
        }

        synchronized String second() {
            double rms = count == 0 ? -120 : 20 * Math.log10(Math.sqrt((double) sumSq / count) / 32768 + 1e-9);
            String s = String.format(Locale.US, "down rms=%.0fdB reads=%d maxGap=%dms readLag=%sms rate=%d routed=%s%s",
                    rms, reads, maxGapNs / 1_000_000, lastLatMs < 0 ? "?" : String.format(Locale.US, "%.0f", lastLatMs),
                    record.getSampleRate(), dev(record.getRoutedDevice()),
                    firstSoundNs == 0 ? " (no sound yet)" : "");
            sumSq = 0; count = 0; reads = 0; maxGapNs = 0;
            return s;
        }

        void finish() {
            done = true;
            try { join(500); } catch (InterruptedException ignored) { }
            if (firstSoundNs != 0) log("downlink: first sound %d ms after startRecording", (firstSoundNs - startNs) / 1_000_000);
            try { record.stop(); } catch (Throwable ignored) { }
            record.release();
            try { if (out != null) out.close(); } catch (IOException ignored) { }
        }
    }

    // ---- phase D: does the injected tone reach the uplink? -------------------------------

    static final class Up extends Thread {
        static volatile long written;                // samples written to the uplink track
        final AudioRecord record;
        int windows, toneWindows;
        long lastDetectNs, lagSumMs, lagCount;
        boolean wasTone;
        volatile boolean done;

        Up() {
            super("uplink-check");
            AudioRecord r = null;
            try {
                r = new AudioRecord.Builder().setAudioSource(SOURCE_VOICE_UPLINK).setAudioFormat(format(AudioFormat.CHANNEL_IN_MONO))
                        .setBufferSizeInBytes(FRAME * 2 * 4).build();
                if (r.getState() != AudioRecord.STATE_INITIALIZED) { r.release(); r = null; log("VOICE_UPLINK record: not initialized"); }
            } catch (Throwable t) { log("VOICE_UPLINK record refused: %s", cause(t)); }
            record = r;
        }

        @Override public void run() {
            record.startRecording();
            short[] buf = new short[FRAME];
            while (!done && !stop) {
                int n = record.read(buf, 0, FRAME);
                if (n <= 0) return;
                boolean tone = goertzelShare(buf, n, 1000) > 0.5 && dbfs(buf, n) > -45;
                long now = System.nanoTime();
                synchronized (this) {
                    windows++;
                    if (tone) toneWindows++;
                    if (tone && !wasTone && toneStartNs != 0) {
                        long lag = (now - toneStartNs) / 1_000_000;
                        if (lag > 0 && lag < 500) { lagSumMs += lag; lagCount++; }
                    }
                    wasTone = tone;
                }
            }
        }

        synchronized String second() {
            String s = String.format(Locale.US, "uplink tap: tone in %d/%d windows (expect ~half if injection works), inject->tap lag %s ms",
                    toneWindows, windows, lagCount == 0 ? "?" : String.valueOf(lagSumMs / lagCount));
            windows = 0; toneWindows = 0;
            return s;
        }

        void finish() {
            done = true;
            try { join(500); } catch (InterruptedException ignored) { }
            try { record.stop(); } catch (Throwable ignored) { }
            record.release();
        }
    }

    // ---- builders (what AudioManager's hidden methods build) -----------------------------

    static AudioRecord downlinkRecord() throws Exception {
        AudioAttributes.Builder a = new AudioAttributes.Builder();
        AudioAttributes.Builder.class.getMethod("setInternalCapturePreset", int.class).invoke(a, SOURCE_VOICE_DOWNLINK);
        AudioRecord.Builder b = new AudioRecord.Builder().setAudioFormat(format(AudioFormat.CHANNEL_IN_MONO))
                .setBufferSizeInBytes(FRAME * 2 * 4);
        AudioRecord.Builder.class.getMethod("setAudioAttributes", AudioAttributes.class).invoke(b, a.build());
        AudioRecord.Builder.class.getMethod("setCallRedirectionMode", int.class).invoke(b, CALL_REDIRECT_PSTN);
        AudioRecord r = b.build();
        if (r.getState() != AudioRecord.STATE_INITIALIZED) { r.release(); throw new IllegalStateException("record not initialized"); }
        return r;
    }

    static AudioTrack uplinkTrack() throws Exception {
        AudioAttributes.Builder a = new AudioAttributes.Builder().setContentType(AudioAttributes.CONTENT_TYPE_SPEECH);
        AudioAttributes.Builder.class.getMethod("setSystemUsage", int.class).invoke(a, USAGE_CALL_ASSISTANT);
        AudioTrack.Builder b = new AudioTrack.Builder().setAudioAttributes(a.build())
                .setAudioFormat(format(AudioFormat.CHANNEL_OUT_MONO)).setBufferSizeInBytes(FRAME * 2 * 4)
                .setTransferMode(AudioTrack.MODE_STREAM);
        AudioTrack.Builder.class.getMethod("setCallRedirectionMode", int.class).invoke(b, CALL_REDIRECT_PSTN);
        AudioTrack t = b.build();
        if (t.getState() != AudioTrack.STATE_INITIALIZED) { t.release(); throw new IllegalStateException("track not initialized"); }
        return t;
    }

    static AudioFormat format(int mask) {
        return new AudioFormat.Builder().setSampleRate(RATE).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(mask).build();
    }

    // ---- IAudioService -------------------------------------------------------------------

    static Object audioService() throws Exception {
        IBinder b = (IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "audio");
        return Class.forName("android.media.IAudioService$Stub").getMethod("asInterface", IBinder.class).invoke(null, b);
    }

    static int mode() {
        Object m = call("getMode");
        return m instanceof Integer ? (Integer) m : -1;
    }

    static Object interceptable() { return call("isPstnCallAudioInterceptable"); }

    /** Calls a no-argument IAudioService method; returns the result or the error text. */
    static Object call(String name) {
        try { return audio.getClass().getMethod(name).invoke(audio); }
        catch (Throwable t) { return "error " + cause(t); }
    }

    /** Fills an IAudioService method's parameters by type: the given int/boolean, our package, token, user 0. */
    static void invoke(String name, Object value) {
        for (Method m : audio.getClass().getMethods()) {
            if (!m.getName().equals(name)) continue;
            Class<?>[] p = m.getParameterTypes();
            Object[] args = new Object[p.length];
            boolean valueUsed = false, pkgUsed = false;
            for (int i = 0; i < p.length; i++) {
                if (!valueUsed && (p[i] == int.class || p[i] == boolean.class)) { args[i] = value; valueUsed = true; }
                else if (p[i] == int.class) args[i] = 0;                         // userId
                else if (p[i] == String.class) { args[i] = pkgUsed ? null : PKG; pkgUsed = true; } // package, then attribution tag
                else if (p[i] == IBinder.class) args[i] = TOKEN;
            }
            try { m.invoke(audio, args); log("%s(%s) ok", name, value); }
            catch (Throwable t) { log("%s(%s) refused: %s", name, value, cause(t)); }
            return;
        }
        log("%s: no such method", name);
    }

    static volatile boolean micTouched;
    static void setMicMute(boolean on) { invoke("setMicrophoneMute", on); micMuted = on; micTouched = true; }

    static void takeMode(int m) {
        invoke("setMode", m);
        modeTaken = true;
        SystemClock.sleep(300);
        log("mode is now %d", mode());
    }

    static void giveBackMode() {
        if (!modeTaken) return;
        invoke("setMode", MODE_NORMAL);              // drops this process's mode request; Telecom's IN_CALL returns
        modeTaken = false;
        SystemClock.sleep(300);
        log("mode given back, now %d", mode());
    }

    static synchronized void restore() {
        if (micTouched && micMuted != micWasMuted) setMicMute(micWasMuted);
        if (modeTaken) giveBackMode();
        if (volWas >= 0) setVoiceVolume(false);
    }

    // ---- small helpers -------------------------------------------------------------------

    interface Maker<T> { T make() throws Exception; }

    static <T> T timed(String what, Maker<T> maker) {
        long t0 = System.nanoTime();
        try {
            T v = maker.make();
            log("%s opened in %d ms", what, (System.nanoTime() - t0) / 1_000_000);
            return v;
        } catch (Throwable t) {
            log("%s refused: %s", what, cause(t));
            return null;
        }
    }

    static String hiddenLatency(AudioTrack t) {
        try { return String.valueOf(AudioTrack.class.getMethod("getLatency").invoke(t)) + "ms"; }
        catch (Throwable e) { return "?"; }
    }

    static double dbfs(short[] b, int n) {
        if (n <= 0) return -120;
        double s = 0;
        for (int i = 0; i < n; i++) s += (double) b[i] * b[i];
        return 20 * Math.log10(Math.sqrt(s / n) / 32768 + 1e-9);
    }

    /** Share of the window's energy at freq (Goertzel), 0..1. */
    static double goertzelShare(short[] b, int n, int freq) {
        double w = 2 * Math.PI * freq / RATE, c = 2 * Math.cos(w), s1 = 0, s2 = 0, total = 0;
        for (int i = 0; i < n; i++) {
            double s0 = b[i] + c * s1 - s2;
            s2 = s1; s1 = s0;
            total += (double) b[i] * b[i];
        }
        double power = s1 * s1 + s2 * s2 - c * s1 * s2;
        return total == 0 ? 0 : Math.min(1, 2 * power / (n * total));
    }

    static String dev(AudioDeviceInfo d) {
        return d == null ? "none" : d.getType() + "/" + d.getProductName();
    }

    static int arg(String[] a, int i, int def) { return a.length > i ? Integer.parseInt(a[i]) : def; }

    static String cause(Throwable t) {
        while (t.getCause() != null) t = t.getCause();
        return t.toString();
    }

    static void log(String fmt, Object... args) {
        System.out.printf(Locale.US, "%6d  %s%n", SystemClock.elapsedRealtime() % 1_000_000, String.format(Locale.US, fmt, args));
        System.out.flush();
    }

    // ---- inject / record: which uplink setup sounds right at the far phone (2026-12-02, Redmi Note 13) ----

    /**
     * inject W P [phases]  phone under test, mic muted + REDIRECT as iBridge does: each phase opens its own track and plays
     *     a 600 Hz tone, 800 ms on / 200 ms off, for P s (16 and 48 kHz phases play DIR/speech.pcm instead when it is there;
     *     48 kHz ones, C and I among them, only since 2026-12-02). Each onset is logged with the wall-clock ms it was written and
     *     when the track says it plays; AudioFlinger's Telephony Tx threads are read before and after each phase.
     *     A call assistant 16 kHz mono, 1-frame buffer, routed to Telephony Tx (iBridge on HyperOS today)
     *     B as A with a 5-frame buffer          C as A at 48 kHz stereo (the in-call-music output's own format)
     *     D USAGE_ASSISTANT routed to Telephony Tx (not a MUSIC stream)   E as A, no preferred device (the control)
     *     F as A at 8 kHz                       G as A with a 3-frame buffer
     *     H as A with the phone in IN_CALL, not REDIRECT (the track keeps CALL_REDIRECT_PSTN)   I as D at 48 kHz stereo
     *     J, K as A with a 2- and 4-frame buffer
     *     L, M as A at 48 kHz mono asking for a low-latency (fast mixer) track, 20 and 10 ms buffer; N as L, a normal
     *     track; O as A asking for low latency. Both phones refuse it (`performance mode 0`), and 10 ms starves (2026-12-02).
     * HyperOS's HAL takes REDIRECT for call screening: the call's uplink and downlink move to its proxy device, whose
     * playback side is the plain `voice_tx` output (D, I); A–C, F–H mix in through the in-call-music output.
     * early W P D [incall|nomode]  the helper's whole setup on a call this phone places or receives (see `early` below).
     * mute  this phone's microphone off (undo: restore): a far phone that sends nothing back.
     * tap W S  the call's own uplink to DIR/uplink.pcm and DIR/upclock.txt (where this phone's sound enters the call; reads
     *     silence while HyperOS takes REDIRECT for call screening). Delete the file after.
     * mic S  S s of this phone's own microphone, no call: the player's and the air's delay (room sound: delete it after).
     * record W S  far phone: S s of the call's downlink to DIR/downlink.pcm, and DIR/clock.txt (frames read, frame, wall ms).
     * The far phone's file holds only what the tested phone sent: tell the other party, delete it after.
     */
    static final class Inject {
        static final int TONE = 600;
        static final int USAGE_ASSISTANT = 16;
        static final long WALL0 = System.currentTimeMillis(), NANO0 = System.nanoTime();

        /** DIR/speech.pcm (16 kHz mono s16le) when present: 16 kHz phases play it in a loop instead of the tone, since a
         *  steady tone is taken for background noise by the call's codec (it sends comfort noise instead). */
        static final short[] SPEECH = loadSpeech();

        static short[] loadSpeech() {
            try {
                byte[] b = java.nio.file.Files.readAllBytes(java.nio.file.Paths.get(DIR + "/speech.pcm"));
                short[] v = new short[b.length / 2];
                java.nio.ByteBuffer.wrap(b).order(java.nio.ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(v);
                return v.length > RATE ? v : null;
            } catch (Throwable e) { return null; }
        }

        static double wall() { return WALL0 + (System.nanoTime() - NANO0) / 1e6; }

        static final class Spec {
            final char name; final int usage, rate, channels, frames20; final boolean tx, inCall; final String what;
            /** Ask for a low-latency (fast mixer) track, with a buffer of this many ms; 0: a normal track of frames20 frames. */
            int fastMs;
            Spec(char n, int u, int r, int c, int f, boolean t, String w) { this(n, u, r, c, f, t, false, w); }
            Spec(char n, int u, int r, int c, int f, boolean t, boolean i, String w) { name = n; usage = u; rate = r; channels = c; frames20 = f; tx = t; inCall = i; what = w; }
            Spec fast(int ms) { fastMs = ms; return this; }
        }

        static Spec spec(char p) {
            switch (p) {
                case 'A': return new Spec(p, USAGE_CALL_ASSISTANT, 16000, 1, 1, true, "call assistant 16k mono, 1 frame, Telephony Tx");
                case 'B': return new Spec(p, USAGE_CALL_ASSISTANT, 16000, 1, 5, true, "call assistant 16k mono, 5 frames, Telephony Tx");
                case 'C': return new Spec(p, USAGE_CALL_ASSISTANT, 48000, 2, 1, true, "call assistant 48k stereo, 1 frame, Telephony Tx");
                case 'D': return new Spec(p, USAGE_ASSISTANT, 16000, 1, 1, true, "assistant 16k mono, 1 frame, Telephony Tx");
                case 'E': return new Spec(p, USAGE_CALL_ASSISTANT, 16000, 1, 1, false, "call assistant 16k mono, 1 frame, no preferred device");
                case 'F': return new Spec(p, USAGE_CALL_ASSISTANT, 8000, 1, 1, true, "call assistant 8k mono, 1 frame, Telephony Tx");
                case 'G': return new Spec(p, USAGE_CALL_ASSISTANT, 16000, 1, 3, true, "call assistant 16k mono, 3 frames, Telephony Tx");
                case 'J': return new Spec(p, USAGE_CALL_ASSISTANT, 16000, 1, 2, true, "call assistant 16k mono, 2 frames, Telephony Tx");
                case 'K': return new Spec(p, USAGE_CALL_ASSISTANT, 16000, 1, 4, true, "call assistant 16k mono, 4 frames, Telephony Tx");
                case 'H': return new Spec(p, USAGE_CALL_ASSISTANT, 16000, 1, 1, true, true, "as A in mode IN_CALL (the track still asks for call redirection)");
                case 'I': return new Spec(p, USAGE_ASSISTANT, 48000, 2, 1, true, "assistant 48k stereo, 1 frame, Telephony Tx");
                case 'L': return new Spec(p, USAGE_CALL_ASSISTANT, 48000, 1, 1, true, "call assistant 48k mono, low latency, 20 ms, Telephony Tx").fast(20);
                case 'M': return new Spec(p, USAGE_CALL_ASSISTANT, 48000, 1, 1, true, "call assistant 48k mono, low latency, 10 ms, Telephony Tx").fast(10);
                case 'N': return new Spec(p, USAGE_CALL_ASSISTANT, 48000, 1, 1, true, "call assistant 48k mono, 1 frame, Telephony Tx");
                case 'O': return new Spec(p, USAGE_CALL_ASSISTANT, 16000, 1, 1, true, "call assistant 16k mono, low latency asked, 20 ms, Telephony Tx").fast(20);
                default: return null;
            }
        }

        static AudioDeviceInfo telephonyTx() throws Exception {
            for (AudioDeviceInfo d : (AudioDeviceInfo[]) android.media.AudioManager.class.getMethod("getDevicesStatic", int.class)
                    .invoke(null, android.media.AudioManager.GET_DEVICES_OUTPUTS)) {
                if (d.getType() == AudioDeviceInfo.TYPE_TELEPHONY) return d;
            }
            return null;
        }

        static AudioTrack track(Spec s, AudioDeviceInfo tx, boolean redirect) throws Exception {
            AudioAttributes.Builder a = new AudioAttributes.Builder().setContentType(AudioAttributes.CONTENT_TYPE_SPEECH);
            if (s.usage == USAGE_CALL_ASSISTANT) AudioAttributes.Builder.class.getMethod("setSystemUsage", int.class).invoke(a, s.usage);
            else a.setUsage(s.usage);
            AudioFormat f = new AudioFormat.Builder().setSampleRate(s.rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setChannelMask(s.channels == 2 ? AudioFormat.CHANNEL_OUT_STEREO : AudioFormat.CHANNEL_OUT_MONO).build();
            AudioTrack.Builder b = new AudioTrack.Builder().setAudioAttributes(a.build()).setAudioFormat(f)
                    .setBufferSizeInBytes(s.rate / 50 * 2 * s.channels * 8).setTransferMode(AudioTrack.MODE_STREAM);
            if (s.fastMs > 0) b.setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY);
            if (redirect) AudioTrack.Builder.class.getMethod("setCallRedirectionMode", int.class).invoke(b, CALL_REDIRECT_PSTN);
            AudioTrack t = b.build();
            if (t.getState() != AudioTrack.STATE_INITIALIZED) { t.release(); throw new IllegalStateException("track not initialized"); }
            if (s.tx && tx != null) log("  preferred Telephony Tx: %s", t.setPreferredDevice(tx));
            log("  buffer %d of %d frames, hidden latency %s, performance mode %d", t.setBufferSizeInFrames(s.fastMs > 0 ? s.rate / 1000 * s.fastMs : s.rate / 50 * s.frames20),
                    t.getBufferCapacityInFrames(), hiddenLatency(t), t.getPerformanceMode());
            return t;
        }

        static void run(int waitSec, int phaseSec, String phases) throws Exception {
            Runtime.getRuntime().addShutdownHook(new Thread(CallAudioProbe::restore));
            Thread.setDefaultUncaughtExceptionHandler((th, e) -> { log("crash in %s: %s", th.getName(), e); restore(); System.exit(1); });
            AudioDeviceInfo tx = telephonyTx();
            log("Telephony Tx: %s; wall clock %.0f", tx == null ? "none" : tx.getId(), wall());
            if (!waitActive(waitSec)) return;
            micWasMuted = Boolean.TRUE.equals(call("isMicrophoneMuted"));
            setMicMute(true);
            takeMode(MODE_CALL_REDIRECT);
            try {
                for (char p : phases.toCharArray()) {
                    Spec s = spec(p);
                    if (s == null) continue;
                    if (!preciseState().contains("Foreground call state: 1,")) { log("call ended"); break; }
                    if (s.inCall) giveBackMode(); else if (!modeTaken) takeMode(MODE_CALL_REDIRECT);
                    log("---- phase %c: %s (mode %d)", p, s.what, mode());
                    AudioTrack t;
                    try { t = track(s, tx, true); }
                    catch (Throwable e) {
                        log("  with call redirection refused (%s); without", cause(e));
                        try { t = track(s, tx, false); } catch (Throwable e2) { log("  refused: %s", cause(e2)); continue; }
                    }
                    java.util.Map<String, long[]> before = threads();
                    play(s, t, phaseSec);
                    java.util.Map<String, long[]> after = threads();
                    for (String k : after.keySet()) {
                        long[] a = after.get(k), b = before.get(k);
                        if (b == null) continue;
                        if (a[0] - b[0] == 0) continue;
                        log("  %c thread %s: %.1f writes/s, throttled %.0f ms/s, %.0f frames/s written", p, k,
                                (a[0] - b[0]) / (double) phaseSec, (a[1] - b[1]) / (double) phaseSec, (a[2] - b[2]) / (double) phaseSec);
                    }
                    try { t.pause(); t.flush(); } catch (Throwable ignored) { }
                    t.release();
                    SystemClock.sleep(1000);
                }
            } finally {
                restore();
            }
            log("inject done");
        }

        static boolean waitActive(int waitSec) {
            long deadline = SystemClock.elapsedRealtime() + waitSec * 1000L;
            log("waiting up to %d s for an ACTIVE call", waitSec);
            while (!preciseState().contains("Foreground call state: 1,")) {
                if (SystemClock.elapsedRealtime() > deadline) { log("no call came; stopping"); return false; }
                SystemClock.sleep(200);
            }
            log("call ACTIVE at wall %.0f", wall());
            return true;
        }

        /**
         * early W P D  a call this phone places, as iBridge's helper relays it: as soon as the call dials, mic muted, REDIRECT
         *     asked for, the downlink record running, and the uplink track (as phase A) opened D ms after the mode was
         *     asked for (D < 0: opened and playing before it). Phase E plays the clip on that track for P s, through
         *     dialing into the answered call; phase R then opens the track again and plays P s more. Every start of the
         *     clip is logged, so speech.py compares the track opened while dialing (E) with the one opened in the call (R).
         *     A call that rings instead is answered here and gets the same two phases from the moment it is active.
         *     With a fourth word `incall`, the second phase (I) first gives REDIRECT back, so the phone is in IN_CALL;
         *     with `nomode`, REDIRECT is never asked for (both phases in IN_CALL).
         */
        static void early(int waitSec, int phaseSec, int delayMs, String how) throws Exception {
            boolean inCall = how.equals("incall"), noMode = how.equals("nomode");
            Runtime.getRuntime().addShutdownHook(new Thread(CallAudioProbe::restore));
            Thread.setDefaultUncaughtExceptionHandler((th, e) -> { log("crash in %s: %s", th.getName(), e); restore(); System.exit(1); });
            AudioDeviceInfo tx = telephonyTx();
            log("Telephony Tx: %s; wall clock %.0f", tx == null ? "none" : tx.getId(), wall());
            long deadline = SystemClock.elapsedRealtime() + waitSec * 1000L;
            boolean answered = false;
            while (true) {
                String st = preciseState();
                if (st.matches("(?s).*Foreground call state: [34],.*")) break;
                if (st.contains("Ringing call state: 5,")) {
                    // A call that comes in: answered here (as the helper does for iBridge), then relayed from ACTIVE on.
                    Object telecom = Class.forName("com.android.internal.telecom.ITelecomService$Stub").getMethod("asInterface", android.os.IBinder.class)
                            .invoke(null, Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, "telecom"));
                    // The first try is sometimes ignored (seen once on the Redmi): asked again every 5 s while it still rings.
                    for (int i = 0; i < 4 && !answered; i++) {
                        telecom.getClass().getMethod("acceptRingingCall", String.class).invoke(telecom, "com.android.shell");
                        log("ringing call answered at wall %.0f", wall());
                        answered = waitActive(5);
                    }
                    if (!answered) return;
                    break;
                }
                if (SystemClock.elapsedRealtime() > deadline) { log("no call dialed or ringing; stopping"); return; }
                SystemClock.sleep(100);
            }
            log(answered ? "call answered, ACTIVE at wall %.0f" : "call DIALING at wall %.0f", wall());
            micWasMuted = Boolean.TRUE.equals(call("isMicrophoneMuted"));
            setMicMute(true);
            Spec a = spec('A');
            AudioTrack t = null;
            if (delayMs < 0) { t = track(a, tx, true); t.play(); t.write(new short[FRAME], 0, FRAME); log("track opened and playing before the mode"); }
            double asked = wall();
            if (!noMode) takeMode(MODE_CALL_REDIRECT);
            final AudioRecord r = downlinkRecord();
            Thread reader = new Thread(() -> {
                short[] b = new short[FRAME];
                double sum = 0; long n = 0;
                try {
                    r.startRecording();
                    while (!stop) {
                        int got = r.read(b, 0, FRAME);
                        if (got < 0) break;
                        for (int i = 0; i < got; i++) sum += (double) b[i] * b[i];
                        n += got;
                        if (n >= RATE * 5) { log("  downlink read here: %.0f dBFS over 5 s (mode %d)", 10 * Math.log10(sum / n / (32768.0 * 32768.0) + 1e-12), mode()); sum = 0; n = 0; }
                    }
                } catch (Throwable ignored) { }
            }, "probe-down");
            reader.start();
            if (delayMs > 0) SystemClock.sleep(delayMs);
            try {
                log("---- phase E: track opened %s, %.0f ms after the mode was asked for (mode %d)", answered ? "once answered" : "while dialing", wall() - asked, mode());
                if (t == null) t = track(a, tx, true);
                play(new Spec('E', a.usage, a.rate, a.channels, a.frames20, true, a.what), t, phaseSec);
                log("  call state after E: %s", preciseState().replaceAll("(?s).*?(Foreground call state: \\d).*", "$1"));
                try { t.pause(); t.flush(); } catch (Throwable ignored) { }
                t.release();
                if (inCall) giveBackMode();
                log(inCall ? "---- phase I: REDIRECT given back, track opened again (mode %d)" : "---- phase R: track opened again in the call (mode %d)", mode());
                AudioTrack t2 = track(a, tx, true);
                play(new Spec(inCall ? 'I' : 'R', a.usage, a.rate, a.channels, a.frames20, true, a.what), t2, phaseSec);
                try { t2.pause(); t2.flush(); } catch (Throwable ignored) { }
                t2.release();
            } finally {
                stop = true;
                try { r.stop(); } catch (Throwable ignored) { }
                r.release();
                restore();
            }
            log("early done");
        }

        static void play(Spec s, AudioTrack t, int sec) {
            int frame = s.rate / 50;
            short[] buf = new short[frame * s.channels];
            long n = 0, written = 0;
            AudioTimestamp ts = new AudioTimestamp();
            long end = SystemClock.elapsedRealtime() + sec * 1000L, nextLog = SystemClock.elapsedRealtime() + 1000;
            int writes = 0, under0 = t.getUnderrunCount();
            double wMin = 1e9, wMax = 0, wSum = 0, aMin = 1e9, aMax = -1e9, aSum = 0;
            int aN = 0;
            t.play();
            while (SystemClock.elapsedRealtime() < end && !stop) {
                int up = s.rate / RATE; // 48 kHz tracks play the clip too, each sample three times over a straight line
                boolean talk = SPEECH != null && up >= 1 && s.rate % RATE == 0;
                long clip = talk ? (long) SPEECH.length * up : s.rate;
                // samples into this block where the clip (or a tone burst) starts; the block holds it when < frame
                long at = (clip - n % clip) % clip;
                boolean onset = at < frame;
                for (int i = 0; i < frame; i++, n++) {
                    boolean on = n % s.rate < s.rate * 8L / 10;
                    short v;
                    if (talk) {
                        int j = (int) (n % clip), a = SPEECH[j / up], z = SPEECH[(j / up + 1) % SPEECH.length];
                        v = (short) (a + (z - a) * (j % up) / up);
                    } else v = on ? (short) (8000 * Math.sin(2 * Math.PI * TONE * n / s.rate)) : 0;
                    for (int c = 0; c < s.channels; c++) buf[i * s.channels + c] = v;
                }
                double now = wall();
                if (onset) {
                    double into = at * 1000.0 / s.rate, ahead = Double.NaN;
                    if (t.getTimestamp(ts)) ahead = (written - ts.framePosition) * 1000.0 / s.rate - (System.nanoTime() - ts.nanoTime) / 1e6;
                    log("  onset %c wrote %.1f plays %.1f", s.name, now + into, Double.isNaN(ahead) ? -1 : now + into + Math.max(ahead, 0));
                }
                int w = t.write(buf, 0, buf.length);
                double took = wall() - now;
                if (w < 0) { log("  write error %d", w); return; }
                written += w / s.channels;
                writes++; wSum += took; wMin = Math.min(wMin, took); wMax = Math.max(wMax, took);
                if (t.getTimestamp(ts)) {
                    double ahead = (written - ts.framePosition) * 1000.0 / s.rate - (System.nanoTime() - ts.nanoTime) / 1e6;
                    aN++; aSum += ahead; aMin = Math.min(aMin, ahead); aMax = Math.max(aMax, ahead);
                }
                if (SystemClock.elapsedRealtime() >= nextLog) {
                    nextLog += 1000;
                    int u = t.getUnderrunCount();
                    log("  %c writes %d block ms %.1f/%.1f/%.1f ahead ms %s underruns %d routed %s", s.name, writes, wMin, wSum / writes, wMax,
                            aN == 0 ? "?" : String.format(Locale.US, "%.0f/%.0f/%.0f", aMin, aSum / aN, aMax), u - under0, dev(t.getRoutedDevice()));
                    under0 = u; writes = 0; wMin = 1e9; wMax = 0; wSum = 0; aMin = 1e9; aMax = -1e9; aSum = 0; aN = 0;
                }
            }
        }

        /** AudioFlinger's Telephony Tx output threads: name/handle → total writes, throttle ms, frames written. */
        static java.util.Map<String, long[]> threads() {
            java.util.Map<String, long[]> m = new java.util.LinkedHashMap<>();
            try {
                Process pr = Runtime.getRuntime().exec(new String[] {"dumpsys", "media.audio_flinger"});
                java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(pr.getInputStream()));
                String line, name = null;
                boolean tx = false;
                long writes = 0, throttle = 0, frames = 0;
                while ((line = r.readLine()) != null) {
                    String l = line.trim();
                    if (line.startsWith("Output thread")) {
                        if (name != null && tx) m.put(name, new long[] {writes, throttle, frames});
                        int i = line.indexOf("name ");
                        name = i < 0 ? line : line.substring(i + 5, line.indexOf(',', i));
                        tx = false; writes = 0; throttle = 0; frames = 0;
                    } else if (name != null) {
                        if (l.startsWith("Output devices:") && l.contains("TELEPHONY_TX")) tx = true;
                        else if (l.startsWith("Total writes:")) writes = Long.parseLong(l.substring(13).trim());
                        else if (l.startsWith("Thread throttle time (msecs):")) throttle = Long.parseLong(l.substring(29).trim());
                        else if (l.startsWith("Frames written:")) frames = Long.parseLong(l.substring(15).trim());
                        else if (l.startsWith("AudioStreamOut:") && tx) name = name.replaceAll(" .*", "") + " " + l.replaceAll(".*\\(", "(");
                    }
                }
                if (name != null && tx) m.put(name, new long[] {writes, throttle, frames});
                pr.destroy();
            } catch (Throwable e) { log("dumpsys: %s", cause(e)); }
            return m;
        }

        /** [uplink]: the call's own uplink (what this phone sends: mic or injected sound) to uplink.pcm / upclock.txt. */
        static void record(int waitSec, int sec, boolean uplink) throws Exception {
            log("wall clock %.0f", wall());
            if (!waitActive(waitSec)) return;
            AudioRecord r = uplink ? uplinkRecord() : downlinkRecord();
            new java.io.File(DIR).mkdirs();
            FileOutputStream out = new FileOutputStream(DIR + (uplink ? "/uplink.pcm" : "/downlink.pcm"));
            java.io.PrintWriter clock = new java.io.PrintWriter(DIR + (uplink ? "/upclock.txt" : "/clock.txt"));
            short[] buf = new short[FRAME];
            byte[] bytes = new byte[FRAME * 2];
            long read = 0, nextClock = 0;
            boolean unstamped = false;
            AudioTimestamp ts = new AudioTimestamp();
            long end = SystemClock.elapsedRealtime() + sec * 1000L;
            r.startRecording();
            try {
                while (SystemClock.elapsedRealtime() < end) {
                    int n = r.read(buf, 0, FRAME);
                    if (n < 0) { log("read error %d", n); break; }
                    for (int i = 0; i < n; i++) { bytes[2 * i] = (byte) buf[i]; bytes[2 * i + 1] = (byte) (buf[i] >> 8); }
                    out.write(bytes, 0, n * 2);
                    read += n;
                    if (read >= nextClock) {
                        // Some calls the Redmi's record gives no timestamp at all: then the time the read returned stands in
                        // (later than the true time by what the read path holds, tens of ms; the log says which was used).
                        boolean stamped = r.getTimestamp(ts, AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS;
                        if (stamped) clock.printf(Locale.US, "%d %d %.1f%n", read, ts.framePosition, wall() - (System.nanoTime() - ts.nanoTime) / 1e6);
                        else clock.printf(Locale.US, "%d %d %.1f%n", read, read, wall());
                        if (!stamped && !unstamped) log("no record timestamp at %d s: clock.txt holds read-return times there", read / RATE);
                        unstamped = !stamped;
                        clock.flush(); // `stop` kills this process: what was not flushed would be lost
                        nextClock = read + RATE / 2;
                    }
                    if (read % (RATE * 5) < FRAME) {
                        log("recorded %d s, %.0f dBFS", read / RATE, dbfs(buf, n));
                        if (mode() == MODE_NORMAL) { log("call ended"); break; }
                    }
                }
            } finally {
                clock.close(); out.close();
                try { r.stop(); } catch (Throwable ignored) { }
                r.release();
            }
            log("record done: %s/%s (16 kHz mono s16le)", DIR, uplink ? "uplink.pcm, upclock.txt" : "downlink.pcm, clock.txt");
        }

        /** mic S: S s of this phone's own microphone at once (no call) to DIR/mic.pcm and DIR/micclock.txt: when a sound
         *  played near the phones arrives, to take the player's and the air's delay out of the call measurements. */
        static void mic(int sec) throws Exception {
            AudioRecord r = new AudioRecord.Builder().setAudioSource(android.media.MediaRecorder.AudioSource.UNPROCESSED)
                    .setAudioFormat(format(AudioFormat.CHANNEL_IN_MONO)).setBufferSizeInBytes(FRAME * 2 * 4).build();
            new java.io.File(DIR).mkdirs();
            FileOutputStream out = new FileOutputStream(DIR + "/mic.pcm");
            java.io.PrintWriter clock = new java.io.PrintWriter(DIR + "/micclock.txt");
            short[] buf = new short[FRAME];
            byte[] bytes = new byte[FRAME * 2];
            long read = 0, nextClock = 0;
            AudioTimestamp ts = new AudioTimestamp();
            r.startRecording();
            log("mic recording, wall %.0f", wall());
            while (read < (long) sec * RATE) {
                int n = r.read(buf, 0, FRAME);
                if (n < 0) break;
                for (int i = 0; i < n; i++) { bytes[2 * i] = (byte) buf[i]; bytes[2 * i + 1] = (byte) (buf[i] >> 8); }
                out.write(bytes, 0, n * 2);
                read += n;
                if (read >= nextClock && r.getTimestamp(ts, AudioTimestamp.TIMEBASE_MONOTONIC) == AudioRecord.SUCCESS) {
                    clock.printf(Locale.US, "%d %d %.1f%n", read, ts.framePosition, wall() - (System.nanoTime() - ts.nanoTime) / 1e6);
                    nextClock = read + RATE / 2;
                }
            }
            clock.close(); out.close(); r.stop(); r.release();
            log("mic done");
        }

        static AudioRecord uplinkRecord() throws Exception {
            AudioAttributes.Builder a = new AudioAttributes.Builder();
            AudioAttributes.Builder.class.getMethod("setInternalCapturePreset", int.class).invoke(a, SOURCE_VOICE_UPLINK);
            AudioRecord.Builder b = new AudioRecord.Builder().setAudioFormat(format(AudioFormat.CHANNEL_IN_MONO)).setBufferSizeInBytes(FRAME * 2 * 4);
            AudioRecord.Builder.class.getMethod("setAudioAttributes", AudioAttributes.class).invoke(b, a.build());
            AudioRecord rec = b.build();
            if (rec.getState() != AudioRecord.STATE_INITIALIZED) { rec.release(); throw new IllegalStateException("uplink record not initialized"); }
            return rec;
        }
    }
}
