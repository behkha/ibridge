package app.ibridge.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.MediaPlayer
import android.net.Uri
import android.provider.Settings
import android.util.Log
import app.ibridge.R
import app.ibridge.core.Ring
import java.util.concurrent.Executors

/**
 * The find-my-phone sound, as KDE Connect's FindMyPhone plugin plays it: the default alarm sound (else the ringtone,
 * else the notification sound) looped on `USAGE_ALARM`, which plays through silent mode; the alarm volume saved, set
 * to its maximum and put back afterwards. No Do-Not-Disturb policy access: a DND mode that mutes alarms mutes it too.
 * The player runs on its own thread ([MediaPlayer.prepare] blocks); [failed] runs there when nothing could be played.
 */
class AlarmSound(private val context: Context, private val failed: () -> Unit) : Ring.Sound {
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "ibridge-ring") }
    private val audio = context.getSystemService(AudioManager::class.java)
    private val notifications = context.getSystemService(NotificationManager::class.java)
    private var player: MediaPlayer? = null
    /** Kept on disk too: if the process dies mid-sound, the next start puts the alarm volume back. */
    private val prefs = context.getSharedPreferences("ring", Context.MODE_PRIVATE)
    private var savedVolume = -1

    init {
        worker.execute {
            val left = prefs.getInt(SAVED, -1)
            if (left >= 0) {
                runCatching { audio.setStreamVolume(AudioManager.STREAM_ALARM, left, 0) }
                prefs.edit().remove(SAVED).apply()
                Log.i(BridgeService.TAG, "ring: alarm volume put back to $left after a stop that never ran")
            }
        }
    }

    override fun start(): Boolean {
        notifications.createNotificationChannel(
            NotificationChannel(CHANNEL, context.getString(R.string.channel_ring), NotificationManager.IMPORTANCE_HIGH).apply { setSound(null, null) }
        )
        notifications.notify(NOTIFICATION, notice())
        worker.execute {
            val p = listOf(Settings.System.DEFAULT_ALARM_ALERT_URI, Settings.System.DEFAULT_RINGTONE_URI, Settings.System.DEFAULT_NOTIFICATION_URI)
                .firstNotNullOfOrNull(::prepared)
            if (p == null) { Log.w(BridgeService.TAG, "ring: no playable sound"); failed(); return@execute }
            savedVolume = audio.getStreamVolume(AudioManager.STREAM_ALARM)
            prefs.edit().putInt(SAVED, savedVolume).commit()
            val max = audio.getStreamMaxVolume(AudioManager.STREAM_ALARM)
            runCatching { audio.setStreamVolume(AudioManager.STREAM_ALARM, max, 0) }
            p.start()
            player = p
            Log.i(BridgeService.TAG, "ring: playing, alarm volume $savedVolume → ${audio.getStreamVolume(AudioManager.STREAM_ALARM)} of $max")
        }
        return true
    }

    override fun stop() {
        notifications.cancel(NOTIFICATION)
        worker.execute {
            player?.let { runCatching { it.stop() }; it.release() }
            player = null
            if (savedVolume >= 0) runCatching { audio.setStreamVolume(AudioManager.STREAM_ALARM, savedVolume, 0) }
            prefs.edit().remove(SAVED).apply()
            Log.i(BridgeService.TAG, "ring: stopped, alarm volume back to ${audio.getStreamVolume(AudioManager.STREAM_ALARM)} (saved $savedVolume)")
            savedVolume = -1
        }
    }

    /** The service ends: stop whatever plays, then let the thread go. */
    fun close() {
        stop()
        worker.shutdown()
    }

    private fun prepared(uri: Uri): MediaPlayer? {
        val p = MediaPlayer()
        return runCatching {
            p.setDataSource(context, uri)
            p.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ALARM).setContentType(AudioAttributes.CONTENT_TYPE_UNKNOWN).build())
            p.isLooping = true
            p.prepare()
            p
        }.onFailure { p.release() }.getOrNull()
    }

    /** Shown while it plays; tapping it or Stop ends the sound. */
    private fun notice(): Notification {
        val stop = PendingIntent.getBroadcast(context, 0, Intent(context, RingStopReceiver::class.java), PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_link)
            .setContentTitle(context.getString(R.string.ring_title))
            .setContentIntent(stop)
            .setDeleteIntent(stop) // swiped away (Android 14 allows it for ongoing ones): the sound goes too
            .addAction(Notification.Action.Builder(Icon.createWithResource(context, R.drawable.ic_link), context.getString(R.string.ring_stop), stop).build())
            .setCategory(Notification.CATEGORY_ALARM)
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val CHANNEL = "ring"
        private const val NOTIFICATION = 3
        private const val SAVED = "saved_alarm_volume"
    }
}

/** The Stop of [AlarmSound]'s notification. Not exported: only that notification's PendingIntent reaches it. */
class RingStopReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) { BridgeService.ringControl?.invoke(false, "Stop on the phone") }
}
