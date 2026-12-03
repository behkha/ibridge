package app.ibridge.core

/**
 * PROTOCOL.md 6 `ring` / `ringing`: whether A plays its find-my-phone sound, apart from the sound itself.
 * One thread only (the GATT thread on the phone). [tell] sends `ringing` {`on`}.
 */
class Ring(private val sound: Sound, private val tell: (Boolean) -> Unit) {
    interface Sound {
        /** Starts the sound; false when it cannot (no playable alarm sound). */
        fun start(): Boolean
        fun stop()
    }

    var on = false
        private set

    /** A `ring` from the iPhone. [busy]: a call rings or is relayed, so a sound is refused. Always answered. */
    fun ask(want: Boolean, busy: Boolean) {
        if (want && !on && !busy) on = sound.start()
        else if (!want && on) { sound.stop(); on = false }
        tell(on)
    }

    /** Stopped on A: the notification's Stop, the time limit, a call, the end of the session. False if it was not on. */
    fun stop(): Boolean {
        if (!on) return false
        sound.stop()
        on = false
        tell(false)
        return true
    }

    companion object {
        /** The sound stops by itself after this long. */
        const val LIMIT_MS = 120_000L
    }
}
