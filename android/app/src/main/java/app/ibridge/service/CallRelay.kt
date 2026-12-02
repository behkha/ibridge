package app.ibridge.service

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.telecom.TelecomManager
import android.telephony.TelephonyManager
import android.util.Log
import app.ibridge.call.AudioState
import app.ibridge.call.CallAudio
import app.ibridge.call.Relay
import app.ibridge.data.Phone
import org.json.JSONObject

/**
 * Calls relayed to the iPhone (PROTOCOL.md 8): `call.answer` / `call.dial` / `call.hangup` / `call.dtmf` from the
 * iPhone, `call.state` and `call.end` back, the sound as `AUDIO` records, and the debug `bench`.
 * Everything here runs on the GATT worker ([Gatt.post]); helper events are posted onto it.
 * Only the call the iPhone took is relayed: answering or dialing while the Galaxy has another call fails, and a second
 * call taking the Galaxy, or the sound path breaking, ends the relay with the Galaxy given its call back.
 */
class CallRelay(
    private val context: Context,
    private val gatt: Gatt,
    private val phone: Phone,
    private val push: (JSONObject) -> Boolean,
    private val onAudioState: () -> Unit,
    /** No call is relayed any more. */
    private val onOver: () -> Unit,
) : CallAudio.Listener {

    private class Relayed(
        val id: String, val stream: Int, val dir: String, val addr: String, val name: String?, val sim: Int, val req: String?,
    ) {
        var state: String? = null
        /** Read on the helper's thread for each downlink frame. */
        @Volatile var relay: Relay? = null
        val since = System.currentTimeMillis()
        /** The helper died mid-call: waiting for a new one to resume the sound, from [nextSeq] on. */
        @Volatile var waiting = false
        var nextSeq = 0
        /** Bumped by every wait, so a wait's timer knows whether it is stale (a replug kills the helper a second time). */
        var waits = 0
        /** iBridge asked for its end: a helper that comes back ends it instead of resuming it. */
        var ending = false
    }

    /** Read on the helper's thread for each downlink frame. */
    @Volatile private var call: Relayed? = null
    /** The Galaxy's last precise call state from the helper (ring, foreground, background); idle without a helper. */
    private var galaxy = IDLE
    private var nextStream = 1
    /** Bumped on every link drop and relink, so a 20 s hang-up timer knows whether it is stale. */
    private var linkEpoch = 0

    /** A call is relayed: `sync` waits until it is over. */
    val active get() = call != null

    /** The Galaxy has a call besides one that only rings: dialing, active, held or waiting-over (PreciseCallState 1..6). */
    val otherCall get() = galaxy.second in 1..6 || galaxy.third in 1..6

    // ---- from the iPhone ----

    /** [ringing] is BridgeService's ringing call (event id, number) and its `call.ring`; true when this took the call. */
    fun answer(m: JSONObject, ringing: Pair<String, String>?, ring: JSONObject?): Boolean {
        val id = m.optString("call")
        when {
            ringing?.first != id || ring == null -> { push(end(id, "ended")); return false }
            CallAudio.state != AudioState.READY || call != null || otherCall -> {
                if (otherCall || call != null) Log.i(TAG, "call $id: not answered for the iPhone: the Galaxy has another call")
                push(end(id, "failed")); return false
            }
        }
        val c = Relayed(id, stream(), "in", ringing!!.second, ring!!.optString("name").ifEmpty { null }, ring.optInt("sim", 1), null)
        call = c
        // The helper arms the relay once it answered (and refuses while the Galaxy has another call).
        if (!CallAudio.command(JSONObject().put("c", "answer"))) { finish(c, "failed"); return false }
        Log.i(TAG, "call ${c.id}: answering for the iPhone (stream ${c.stream})")
        gatt.post(delayMs = 10_000) { if (call === c && c.state == null) { Log.w(TAG, "call ${c.id}: not active 10 s after answer"); finish(c, "failed") } }
        return true
    }

    fun dial(m: JSONObject) {
        val req = m.optString("req")
        val to = m.optString("to")
        val id = "c${System.currentTimeMillis()}"
        val busy = call != null || otherCall || galaxy.first in 1..6
        if (busy) Log.i(TAG, "call.dial refused: the Galaxy has a call")
        if (to.isBlank() || CallAudio.state != AudioState.READY || busy) { push(end(id, "failed", req)); return }
        val sim = m.optInt("sim", 0).takeIf { it > 0 }
        val handle = accountFor(sim)
        val slot = sim ?: phone.slotForSubscription(android.telephony.SubscriptionManager.getDefaultVoiceSubscriptionId())
        val c = Relayed(id, stream(), "out", to, phone.nameFor(to), slot, req)
        call = c
        // The helper arms the relay once it placed the call (and refuses while the Galaxy has a call).
        val sent = CallAudio.command(JSONObject().put("c", "dial").put("to", to)
            .put("comp", handle?.componentName?.flattenToString() ?: "").put("id", handle?.id ?: ""))
        Log.i(TAG, "call ${c.id}: dialing for the iPhone (stream ${c.stream}, sim ${sim ?: "default"})")
        if (!sent) { finish(c, "failed"); return }
        gatt.post(delayMs = 15_000) { if (call === c && c.state == null) { Log.w(TAG, "call ${c.id}: never started"); CallAudio.command(JSONObject().put("c", "hangup")); finish(c, "failed") } }
    }

    fun hangup(m: JSONObject) {
        val c = call
        if (c == null || c.id != m.optString("call")) { push(end(m.optString("call"), "ended")); return }
        Log.i(TAG, "call ${c.id}: hang up from the iPhone")
        endCall(c)
    }

    fun dtmf(m: JSONObject) {
        val c = call ?: return
        val d = m.optString("digit")
        if (c.id == m.optString("call") && d.length == 1 && d[0] in "0123456789*#") CallAudio.command(JSONObject().put("c", "dtmf").put("d", d))
    }

    /** `call.state` again after `hello` while a relayed call lasts. */
    fun onHello() {
        linkEpoch++
        val c = call ?: return
        if (c.state != null) push(stateMsg(c))
    }

    /** The link dropped: a relayed call nobody can hear ends after 20 s (PROTOCOL.md 8). */
    fun onLinkDown() {
        val epoch = ++linkEpoch
        val c = call ?: return
        Log.i(TAG, "call ${c.id}: link lost; ending the call in 20 s unless the iPhone is back")
        gatt.post(delayMs = 20_000) {
            if (call === c && linkEpoch == epoch && gatt.engine?.isLive != true) {
                Log.w(TAG, "call ${c.id}: iPhone still away; hanging up")
                endCall(c)
            }
        }
    }

    /**
     * Ends the relayed call; without a helper (killed, not back yet) iBridge ends it itself. The helper's idle state or
     * [onPhoneIdle] finishes it; 3 s later it is finished anyway, after one more try when the helper died meanwhile:
     * finishing gives the Galaxy its microphone back, which a call still up must not get.
     */
    private fun endCall(c: Relayed) {
        c.ending = true
        if (!CallAudio.command(JSONObject().put("c", "hangup"))) endWithoutHelper(c)
        gatt.post(delayMs = 3_000) {
            if (call !== c) return@post
            if (c.waiting) endWithoutHelper(c)
            finish(c, "ended")
        }
    }

    @SuppressLint("MissingPermission")
    private fun endWithoutHelper(c: Relayed) {
        @Suppress("DEPRECATION")
        val ended = phone.has(Manifest.permission.ANSWER_PHONE_CALLS) && context.getSystemService(TelecomManager::class.java).endCall()
        Log.i(TAG, "call ${c.id}: ended without the helper ($ended)")
    }

    /** A phone went idle: with no helper to report it, a call that waits for one is over. */
    @SuppressLint("MissingPermission")
    fun onPhoneIdle() {
        val c = call ?: return
        if (c.waiting && !context.getSystemService(TelecomManager::class.java).isInCall) finish(c, "ended")
    }

    /** Another call rings while no helper can tell the two apart: the waiting one goes back to the Galaxy, not a stranger to the iPhone. */
    fun onPhoneRinging() {
        val c = call ?: return
        if (c.waiting) { Log.i(TAG, "call ${c.id}: another call rings while waiting for a helper; relay over"); giveBack(c) }
    }

    /** The call goes back to the Galaxy; with the iPhone away too, nobody hears it, so it ends rather than open the Galaxy's microphone. */
    private fun giveBack(c: Relayed) { if (gatt.engine?.isLive == true || c.state == null) finish(c, "failed") else endCall(c) }

    /** Telecom may unmute the Galaxy's microphone, and the helper that would mute it again is gone. */
    private fun keepMuted(c: Relayed) {
        if (call !== c || !c.waiting) return
        CallAudio.muteGalaxy()
        gatt.post(delayMs = 500) { keepMuted(c) }
    }

    /** One `AUDIO` plaintext from the iPhone. */
    fun onAudio(plain: ByteArray) {
        if (plain.size < 3) return
        val stream = plain[0].toInt() and 0xFF
        if (stream == 0) { benchReceived(plain); return }
        val c = call ?: return
        if (stream != c.stream) return
        c.relay?.onUplink(plain.copyOfRange(3, plain.size))
    }

    // ---- from the helper ----

    override fun onAudioState(state: AudioState) = gatt.post {
        onAudioState()
        val c = call
        if (state == AudioState.READY && c != null && c.waiting) {
            if (c.ending) { CallAudio.command(JSONObject().put("c", "hangup")); return@post }
            // A new helper: take the Galaxy out of the call again, restoring later what it had before the first helper took it.
            val g = CallAudio.saved
            val sent = CallAudio.command(JSONObject().put("c", "resume").apply { g?.let { put("micWas", it.micMuted).put("volWas", it.volume) } })
            Log.i(TAG, "call ${c.id}: new audio helper; resuming the relay ($sent)")
        }
    }

    override fun onDownlink(pcm: ByteArray) { call?.relay?.onDownlink(pcm) }

    /**
     * The helper was killed (with adbd, on a USB change): a relayed call that had sound waits [HELPER_WAIT_MS] for a new
     * helper, with the Galaxy still muted, then resumes. Without one in time, or when none can be started
     * ([canRestart]), it ends and the Galaxy gets its microphone and volume back. (A helper that crashes or is asked to
     * quit says so first with `relay` off, which ends the call.) Called on CallAudio's thread: true when the call waits.
     */
    override fun onHelperClosed(canRestart: Boolean): Boolean {
        val c = call
        val wait = canRestart && c != null && (c.relay != null || c.waiting)
        gatt.post {
            val ringing = galaxy.first in 5..6 // another call: see onPhoneRinging
            galaxy = IDLE
            // The call ended in between, taking it for one with a helper: the Galaxy is still muted.
            if (call !== c || c == null) { if (wait) CallAudio.restoreGalaxy(); return@post }
            if (!wait) { Log.w(TAG, "call ${c.id}: audio helper gone; relay over"); giveBack(c); return@post }
            c.relay?.let { it.stop(); c.nextSeq = it.seq }
            c.relay = null
            if (c.waiting) return@post // the new helper died before it resumed: the first wait's time goes on
            c.waiting = true
            val n = ++c.waits
            Log.w(TAG, "call ${c.id}: audio helper gone; waiting up to ${HELPER_WAIT_MS / 1000} s for a new one")
            if (ringing) { onPhoneRinging(); return@post }
            keepMuted(c)
            gatt.post(delayMs = HELPER_WAIT_MS) {
                if (call !== c || !c.waiting || c.waits != n || c.ending) return@post
                Log.w(TAG, "call ${c.id}: no new helper; relay over")
                giveBack(c)
            }
        }
        return wait
    }

    override val awaitsHelper get() = call?.waiting == true

    override fun onHelperEvent(e: JSONObject) = gatt.post {
        when (e.optString("e")) {
            "state" -> onState(e.optInt("ring"), e.optInt("fg"), e.optInt("bg"))
            "relay" -> {
                val c = call
                val err = e.optString("err")
                if (e.optBoolean("on") && c != null && c.relay == null) {
                    c.relay = Relay(c.stream, c.nextSeq) { plain, queued -> gatt.post { queued(); gatt.sendAudio(plain) } }.also { it.start() }
                    gatt.setFastLink(true)
                    Log.i(TAG, "call ${c.id}: audio flowing${if (c.waiting) " again" else ""}")
                    c.waiting = false
                } else if (!e.optBoolean("on")) {
                    if (err.isNotEmpty()) Log.w(TAG, "call ${c?.id}: audio failed: $err")
                    // The helper stopped by itself and gave the Galaxy its call back: no silent call on the iPhone.
                    if (c != null && (err.isNotEmpty() || c.relay != null)) finish(c, if (err.isNotEmpty()) "failed" else "ended")
                }
            }
            "stats" -> call?.let { c ->
                val r = c.relay
                // Lags are avg/max ms per stage: encode = PCM from the helper to the link queue, queue = waiting for the
                // radio, sent = notification until the stack took it, decode = AUDIO from the iPhone to PCM at the helper.
                Log.i(TAG, "relay ${c.id}: sent ${r?.sent?.getAndSet(0)} received ${r?.received?.getAndSet(0)} " +
                    "dropped ${gatt.audioDropped - droppedBefore} late ${r?.late?.getAndSet(0)} link queue ${gatt.audioQueued} " +
                    "interval ${gatt.intervalMs} | lag encode ${r?.encodeLag?.take()} queue ${gatt.audioWait.take()} sent ${gatt.audioSent.take()} " +
                    "decode ${r?.decodeLag?.take()} | up gap link ${r?.linkGap?.take()} decoded ${r?.decodedGap?.take()} decoder holds ${r?.decoderHolds?.get()} " +
                    "helper ${e.optString("upGap")} wait ${e.optString("upWait")} | helper down ${e.optInt("down")} up ${e.optInt("up")} silent ${e.optInt("silent")} " +
                    "upQueue ${e.optString("upQueue")} upDropped ${e.optInt("upDropped")} track ${e.optString("track")} underruns ${e.optInt("underruns")}")
                droppedBefore = gatt.audioDropped
            }
            "error" -> {
                val what = e.optString("what")
                Log.w(TAG, "helper error: $what")
                // `answer failed`, `answer refused: …`, `dial failed`, `dial refused: …`: the relay never armed.
                val c = call
                if (c != null && c.relay == null && (what.startsWith("dial") || what.startsWith("answer"))) finish(c, "failed")
            }
        }
    }

    private var droppedBefore = 0L

    /**
     * Precise call states from the helper: 1 active, 2 holding, 3 dialing, 4 alerting, 5 incoming, 6 waiting.
     * The relayed call is the foreground one with nothing in the background (the helper relays on the same rule).
     */
    private fun onState(ring: Int, fg: Int, bg: Int) {
        galaxy = Triple(ring, fg, bg)
        val c = call ?: return
        val state = when (fg) { 3 -> "dialing"; 4 -> "alerting"; 1 -> "active"; else -> null }
        when {
            c.state == null && (state == null || bg in 1..6) -> return // not started yet
            bg in 1..6 -> { Log.i(TAG, "call ${c.id}: another call took the Galaxy; relay over"); finish(c, "ended") }
            state == null -> finish(c, "ended") // the relayed call is gone, even with another one still ringing
            state != c.state -> { c.state = state; push(stateMsg(c)) }
        }
    }

    private fun finish(c: Relayed, how: String) {
        if (call !== c) return
        call = null
        c.relay?.stop()
        gatt.setFastLink(false)
        if (c.waiting) CallAudio.restoreGalaxy() // no helper took the Galaxy back: it gets its microphone and volume here
        CallAudio.command(JSONObject().put("c", "relay").put("on", false))
        push(end(c.id, how, c.req))
        Log.i(TAG, "call ${c.id}: $how after ${(System.currentTimeMillis() - c.since) / 1000} s")
        onOver()
    }

    private fun stateMsg(c: Relayed) = JSONObject().put("t", "call.state").put("call", c.id).put("state", c.state)
        .put("dir", c.dir).put("addr", c.addr).putOpt("name", c.name).put("sim", c.sim).put("stream", c.stream).putOpt("req", c.req)

    private fun end(id: String, how: String, req: String? = null) =
        JSONObject().put("t", "call.end").put("call", id).put("how", how).putOpt("req", req?.ifEmpty { null })

    private fun stream(): Int = nextStream.also { nextStream = if (it >= 255) 1 else it + 1 }

    /** The phone account of SIM [slot], or null for the phone's default. */
    @SuppressLint("MissingPermission")
    private fun accountFor(slot: Int?): android.telecom.PhoneAccountHandle? {
        val sub = slot?.let { phone.subForSlot(it) } ?: return null
        return try {
            val tm = context.getSystemService(TelephonyManager::class.java)
            context.getSystemService(TelecomManager::class.java).callCapablePhoneAccounts.firstOrNull { tm.getSubscriptionId(it) == sub }
        } catch (e: Exception) { null }
    }

    // ---- bench (debug, PROTOCOL.md 6) ----

    private var benchExpect = 0
    private var benchGot = 0
    private var benchFirstAt = 0L

    fun bench(m: JSONObject) {
        if (call != null) { Log.w(TAG, "bench refused: a call is relayed"); return }
        val n = m.optInt("n").coerceIn(0, 2_000)
        val size = m.optInt("size").coerceIn(1, 400)
        benchExpect = n; benchGot = 0; benchFirstAt = 0
        var left = n
        var seq = 0
        val start = System.currentTimeMillis()
        gatt.audioSource = source@{
            if (left == 0) {
                gatt.audioSource = null
                val ms = (System.currentTimeMillis() - start).coerceAtLeast(1)
                Log.i(TAG, "bench: sent $n × $size B in $ms ms = ${n * size * 8 / ms} kbit/s (A → I, payload only)")
                return@source null
            }
            left--
            ByteArray(3 + size).also { it[0] = 0; it[1] = (seq shr 8).toByte(); it[2] = seq.toByte(); seq = (seq + 1) and 0xFFFF }
        }
        Log.i(TAG, "bench: sending $n × $size B")
        gatt.kick()
    }

    private fun benchReceived(plain: ByteArray) {
        if (benchExpect == 0) return
        val now = System.currentTimeMillis()
        if (benchGot == 0) benchFirstAt = now
        benchGot++
        if (benchGot < benchExpect) return
        val ms = now - benchFirstAt
        Log.i(TAG, "bench: received $benchGot × ${plain.size - 3} B in $ms ms = ${if (ms > 0) benchGot * (plain.size - 3) * 8 / ms else 0} kbit/s (I → A, payload only)")
        push(JSONObject().put("t", "bench.done").put("n", benchGot).put("ms", ms))
        benchExpect = 0
    }

    /** Debug (`AUDIO_TUNE`, PROTOCOL.md 6): ask for a short connection interval now, or the balanced one. */
    fun tuneLink(on: Boolean) = gatt.setFastLink(on)

    /** Debug (`AUDIO_TUNE`): the iPhone's jitter buffer and audio I/O sizes, as `audio.tune`. */
    fun tunePhone(m: JSONObject) = gatt.post { push(m) }

    init { current = this }

    companion object {
        const val TAG = "iBridge"
        val IDLE = Triple(0, 0, 0)
        /** How long a relayed call waits for a new helper after the old one died (a restart over Wireless debugging takes ~6 s). */
        const val HELPER_WAIT_MS = 20_000L
        /** For the debug `AUDIO_TUNE` broadcast. */
        @Volatile var current: CallRelay? = null
            private set
    }
}
