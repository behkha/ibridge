package app.ibridge.service

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothAdapter
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.database.ContentObserver
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.provider.CallLog
import android.provider.Telephony
import android.telecom.TelecomManager
import android.telephony.SmsManager
import android.util.Log
import app.ibridge.MainActivity
import app.ibridge.R
import app.ibridge.call.CallAudio
import app.ibridge.core.Link
import app.ibridge.core.LinkEngine
import app.ibridge.core.Pack
import app.ibridge.core.Pairing
import app.ibridge.data.Phone
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

/** Foreground service of type connected-device: keeps the BLE link and relays the phone's events. */
class BridgeService : Service() {
    private lateinit var phone: Phone
    private lateinit var gatt: Gatt
    private lateinit var relay: CallRelay
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val observerThread = HandlerThread("ibridge-observers").apply { start() }
    private val observerHandler = Handler(observerThread.looper)

    /** Every text's read bit and type at the last look; the SMS observer diffs against it. */
    @Volatile private var smsStates: HashMap<Long, Int>? = null
    /** Highest text id seen while running: a "new" id at or below it is a reused one. */
    private var maxSmsId = 0L
    /** Highest call-log `_id` already pushed live, so the observer only sends new rows. */
    private var lastCallId = 0L
    private var lastStatusAt = 0L
    private var lastPerms = ""
    /** `net` and `dnd` in the last `status` sent, and at the last look (logged when it moves, linked or not). */
    private var lastLook = ""
    @Volatile private var seenLook = ""
    /** A `status` is due once the 30 s are up: `net` or `dnd` changed inside them. */
    private var statusDue = false

    /** Find my phone (PROTOCOL.md 6, `ring`). GATT thread only. */
    private lateinit var finder: app.ibridge.core.Ring
    private lateinit var alarm: AlarmSound
    private var ringEpoch = 0
    private var ringDownEpoch = 0

    /** What changed while the iPhone was away (PROTOCOL.md 6, "While the link is down"). Kept across restarts. */
    private val away by lazy { getSharedPreferences("away", MODE_PRIVATE) }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        Link.init(this)
        phone = Phone(this)
        startInForeground()
        again = ::syncAgain
        running = this
        gatt = Gatt(this, ::engineFor, { Link.setConnected(false); keepRecent(); relay.onLinkDown(); ringLinkDown() }, { callBusy })
        relay = CallRelay(this, gatt, phone, ::push, { sendStatus(force = true) }, ::answerHeldSyncs)
        alarm = AlarmSound(this) { gatt.post { stopRing("no playable sound") } }
        finder = app.ibridge.core.Ring(alarm) { on ->
            push(JSONObject().put("t", "ringing").put("on", on))
        }
        ringControl = { on, why -> gatt.post { if (on) askRing(true) else stopRing(why) } }
        gatt.start()
        registerObservers()
        registerReceiver(stateReceiver, IntentFilter().apply {
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
            addAction(Intent.ACTION_BATTERY_CHANGED)
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
            addAction(NotificationManager.ACTION_INTERRUPTION_FILTER_CHANGED)
        })
        getSystemService(android.net.ConnectivityManager::class.java).registerDefaultNetworkCallback(netWatch, observerHandler)
        scope.launch { calls.collect { gatt.post { onCallEvent(it) } } }
        scope.launch {
            Pairing.window.collectLatest {
                gatt.setFastAdvertising(it != null)
                // Swiped away with the sheet open, nothing closes the window: its 5 minutes end the name and the fast advertising.
                if (it != null) { delay(it.expiresAt - System.currentTimeMillis()); gatt.setFastAdvertising(false) }
            }
        }
        Link.setSignal(phone.signalLevel())
        CallAudio.init(this)
        CallAudio.listener = relay
        CallAudio.kick("service start")
        // Debug builds only: `am broadcast -a app.ibridge.DEBUG_PAIR --es code 123456` stands in for the notification reply.
        // Only a sender holding DUMP (the shell) reaches it.
        if (app.ibridge.BuildConfig.DEBUG) registerReceiver(object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) { i.getStringExtra("code")?.let { CallAudio.pair(it) } }
        }, IntentFilter("app.ibridge.DEBUG_PAIR"), Manifest.permission.DUMP, null, RECEIVER_EXPORTED)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        gatt.start()
        registerObservers() // permissions may have been granted since onCreate
        gatt.post { sendStatus() } // sent at once when perms changed
        if (intent?.action == ACTION_UNLINK) gatt.post {
            stopRing("unlinked")
            push(JSONObject().put("t", "unpair"))
            Link.setPeer(null)
            gatt.stop(); gatt.start()
        }
        return START_STICKY
    }

    override fun onDestroy() {
        scope.cancel()
        contentResolver.unregisterContentObserver(smsObserver)
        contentResolver.unregisterContentObserver(callObserver)
        contentResolver.unregisterContentObserver(contactsObserver)
        unregisterReceiver(stateReceiver)
        runCatching { getSystemService(android.net.ConnectivityManager::class.java).unregisterNetworkCallback(netWatch) }
        ringControl = null
        alarm.close() // stops the sound and restores the volume; `ringing` is not sent from this thread (it seals records)
        gatt.stop()
        observerThread.quitSafely()
        contactsWorker.shutdownNow()
        historyWorker.shutdownNow()
        again = null
        running = null
        super.onDestroy()
    }

    private fun startInForeground() {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, getString(R.string.channel_link), NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_link)
            .setContentTitle(getString(R.string.app_name))
            .setContentText(getString(R.string.notification_running))
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
    }

    // ---- link ----

    private val peerStore = object : app.ibridge.core.PeerStore {
        override val peer get() = Link.peer
        override fun save(peer: app.ibridge.core.Peer) = Link.setPeer(peer)
    }

    private fun engineFor(send: (ByteArray) -> Unit, linkLive: () -> Unit) = LinkEngine(
        deviceName = deviceName(this),
        identity = app.ibridge.core.Identity,
        peers = peerStore,
        log = { Log.i(TAG, it) },
        send = send,
        onLive = { Link.setConnected(true); linkLive() },
        onMessage = ::onMessage,
        onAudio = { relay.onAudio(it) },
    )

    /** Sends one message to the iPhone. Logs its type and id only, never its content. */
    private fun push(msg: JSONObject): Boolean {
        val ok = gatt.engine?.sendMessage(msg) == true
        Log.i(TAG, "→ ${msg.optString("t")} ${msg.optString("id", msg.optString("call", msg.optString("kind")))}${if (ok) "" else " (not sent: no live link)"}")
        return ok
    }

    /** Runs on the GATT worker thread. */
    private fun onMessage(m: JSONObject) {
        Log.i(TAG, "← ${m.optString("t")} ${m.optString("kind", m.optString("call"))}")
        when (m.optString("t")) {
            "hello" -> { ringDownEpoch++; heldSyncs.clear(); heldPhoto = null; keepRecent(); sendStatus(force = true); catchUp(); relay.onHello(); if (ringMsg != null) silenceRinger() }
            "read" -> {
                val ids = m.optJSONArray("ids")?.let { a -> (0 until a.length()).mapNotNull { a.optString(it).toLongOrNull() } }.orEmpty()
                Log.i(TAG, "marked ${phone.markRead(ids)} of ${ids.size} texts read")
            }
            "ping" -> push(JSONObject().put("t", "pong").put("ts", System.currentTimeMillis()))
            "sync" -> sync(m)
            "star" -> setStar(m)
            "photo" -> photo(m)
            "send" -> sendText(m)
            "call.decline" -> declineCall(m.optString("call"))
            "call.answer" -> if (relay.answer(m, ringing, ringMsg)) { ringing = null; ringMsg = null } // OFFHOOK is not "answered on A"
            "call.dial" -> { stopRing("a call"); relay.dial(m) }
            "ring" -> askRing(m.optBoolean("on"))
            "call.hangup" -> relay.hangup(m)
            "call.dtmf" -> relay.dtmf(m)
            "bench" -> relay.bench(m)
            "unpair" -> {
                stopRing("unlinked")
                Link.setPeer(null)
                gatt.stop(); gatt.start()
            }
            else -> Log.d(TAG, "ignored ${m.optString("t")}")
        }
    }

    private fun perms() = JSONObject()
        .put("sms", phone.has(Manifest.permission.READ_SMS) && phone.has(Manifest.permission.SEND_SMS))
        .put("calls", phone.has(Manifest.permission.READ_CALL_LOG) && phone.has(Manifest.permission.READ_PHONE_STATE))
        .put("contacts", phone.has(Manifest.permission.READ_CONTACTS))
        .put("star", phone.has(Manifest.permission.WRITE_CONTACTS))
        .put("notifications", phone.has(Manifest.permission.POST_NOTIFICATIONS))
        .put("battery", phone.ignoresBatteryOptimizations())

    /**
     * At most every 30 s, but at once when forced or when a permission changed. A change of `net` or `dnd` inside the
     * 30 s is sent when they are up, so it is never lost.
     */
    private fun sendStatus(force: Boolean = false) {
        Link.setSignal(phone.signalLevel())
        val look = "net ${phone.net()}, dnd ${phone.dnd()}"
        if (look != seenLook) { Log.i(TAG, "status: $look (was ${seenLook.ifEmpty { "unknown" }})"); seenLook = look }
        if (gatt.engine?.isLive != true) return
        val now = System.currentTimeMillis()
        val perms = perms()
        if (!force && now - lastStatusAt < 30_000 && perms.toString() == lastPerms) {
            if (look != lastLook && !statusDue) {
                statusDue = true
                gatt.post(delayMs = 30_000 - (now - lastStatusAt)) { statusDue = false; sendStatus() }
            }
            return
        }
        val status = statusNow(perms)
        if (push(status)) {
            lastStatusAt = now; lastPerms = perms.toString(); lastLook = look
            val storage = status.getJSONObject("storage")
            Log.i(TAG, "status sent: $look, storage ${storage.getLong("free") / 1_000_000_000} of ${storage.getLong("total") / 1_000_000_000} GB free")
        }
    }

    private fun statusNow(perms: JSONObject = perms()) = phone.status(deviceName(this), perms).put("audio", CallAudio.state.wire)

    /** Debug (STATUS_CHECK over adb): the `status` this phone would send now. */
    fun statusCheck(): String = statusNow().toString()

    /** Debug (CONTACTS_CHECK over adb): counts only, never names, dates or notes. Off the GATT thread. */
    fun contactsCheck(): String {
        var after = 0L
        var n = 0; var withDates = 0; var birthdays = 0; var withNote = 0; var largest = 0; var longestNote = 0
        while (true) {
            val page = phone.contactsAfter(after, 200)
            if (page.isEmpty()) break
            for (c in page) {
                n++
                val dates = c.optJSONArray("dates")
                if (dates != null) { withDates++; if ((0 until dates.length()).any { dates.getJSONObject(it).optString("kind") == "birthday" }) birthdays++ }
                c.optString("note").takeIf { it.isNotEmpty() }?.let { withNote++; longestNote = maxOf(longestNote, it.length) }
                largest = maxOf(largest, c.toString().toByteArray().size)
            }
            after = page.last().getString("id").toLong()
        }
        return "contacts $n, with dates $withDates (birthday $birthdays), with a note $withNote (longest $longestNote chars), largest item $largest B, signature ${phone.contactsSignature()}"
    }

    /** `ring` from the iPhone, or the debug broadcast: refused while a call rings or is relayed. */
    private fun askRing(on: Boolean) {
        val was = finder.on
        finder.ask(on, callBusy || galaxyInCall())
        when {
            finder.on && !was -> {
                val epoch = ++ringEpoch
                Log.i(TAG, "ring: started")
                gatt.post(delayMs = app.ibridge.core.Ring.LIMIT_MS) { if (epoch == ringEpoch) stopRing("2-minute limit") }
            }
            on && !finder.on -> Log.i(TAG, "ring: refused${if (callBusy || galaxyInCall()) " (a call)" else ""}")
            was && !finder.on -> Log.i(TAG, "ring: stopped (the iPhone)")
        }
    }

    /** A call rings or is up on the Galaxy itself (not relayed): no alarm over it. */
    private fun galaxyInCall() = getSystemService(android.media.AudioManager::class.java).mode != android.media.AudioManager.MODE_NORMAL

    private fun stopRing(why: String) {
        if (finder.stop()) { ringEpoch++; Log.i(TAG, "ring: stopped ($why)") }
    }

    /** The sound outlives a short drop (out of range, a relink) and stops when the iPhone stays away 20 s. */
    private fun ringLinkDown() {
        if (!finder.on) return
        val epoch = ringEpoch
        val down = ++ringDownEpoch
        gatt.post(delayMs = 20_000) { if (epoch == ringEpoch && down == ringDownEpoch && gatt.engine?.isLive != true) stopRing("iPhone away 20 s") }
    }

    /** Default network changes: `status.net` may have moved (the look in [sendStatus] filters the noise). */
    private val netWatch = object : android.net.ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: android.net.Network) = moved()
        override fun onLost(network: android.net.Network) = moved()
        override fun onCapabilitiesChanged(network: android.net.Network, caps: android.net.NetworkCapabilities) = moved()
        /** Capabilities change with every Wi-Fi signal step: only a different `net` counts. Read here, off the GATT thread. */
        private fun moved() { if (!seenLook.startsWith("net ${phone.net()},")) gatt.post { sendStatus() } }
    }

    /** Right after `status`: what changed while the iPhone was away. New texts and calls come by cursor sync. */
    private fun catchUp() {
        ringMsg?.let { push(it) }
        push(JSONObject().put("t", "ringing").put("on", finder.on)) // the iPhone may have missed a change while away
        val state = awayIds("state")
        if (state.isNotEmpty() && phone.smsByIds(state).all { push(JSONObject(it.toString()).put("t", "sms")) }) { clearAway("state"); remember("state", state) }
        for ((key, type) in AWAY_IDS) {
            val ids = awayIds(key)
            if (ids.isNotEmpty() && pushIds(type, ids)) { clearAway(key); remember(key, ids) }
        }
        if (away.getBoolean("contacts", false) && push(JSONObject().put("t", "contacts.changed"))) {
            away.edit().putBoolean("contacts", false).apply()
            remember("contacts", emptyList())
        }
    }

    /**
     * Changes pushed in the last 15 s. `push` only queues: when the link drops (or the iPhone starts over on the
     * same link) these may never have arrived, so they are kept for the next catch-up. All of them are idempotent.
     */
    private val recent = ArrayDeque<Triple<Long, String, Collection<Long>>>()

    private fun remember(key: String, ids: Collection<Long>) {
        val now = System.currentTimeMillis()
        while (recent.isNotEmpty() && now - recent.first().first > 15_000) recent.removeFirst()
        recent.addLast(Triple(now, key, ids))
    }

    private fun keepRecent() {
        val now = System.currentTimeMillis()
        recent.filter { now - it.first <= 15_000 }.forEach { (_, key, ids) ->
            if (key == "contacts") { if (Link.peer != null) away.edit().putBoolean("contacts", true).apply() } else keepAway(key, ids)
        }
        recent.clear()
    }

    private fun awayIds(key: String): List<Long> = away.getStringSet(key, emptySet())!!.mapNotNull { it.toLongOrNull() }
    /** Only for a paired iPhone: with none, there is no one to catch up. */
    private fun keepAway(key: String, ids: Collection<Long>) {
        if (ids.isEmpty() || Link.peer == null) return
        away.edit().putStringSet(key, HashSet(away.getStringSet(key, emptySet())!!).apply { ids.forEach { add(it.toString()) } }).apply()
    }
    private fun clearAway(key: String) = away.edit().remove(key).apply()
    private fun dropAway(key: String, ids: Set<Long>) {
        val kept = away.getStringSet(key, emptySet())!!.filterNot { it.toLongOrNull() in ids }.toSet()
        away.edit().putStringSet(key, kept).apply()
    }

    /** `sms.read`, `sms.gone`, `calls.gone` in messages of at most 500 ids. False when any part could not be sent. */
    private fun pushIds(type: String, ids: Collection<Long>): Boolean =
        ids.isEmpty() || ids.sorted().chunked(500).map { chunk -> push(JSONObject().put("t", type).put("ids", JSONArray(chunk.map(Long::toString)))) }.all { it }

    private val callBusy get() = relay.active || ringMsg != null

    /** A page holds the link, which also carries a call's sound: while a call rings or is relayed the iPhone's `sync` waits (PROTOCOL.md 8). Last one per kind. */
    private val heldSyncs = LinkedHashMap<String, JSONObject>()

    /** A second later: reading a page first would hold up the `call.end` still queued for the link. */
    private fun answerHeldSyncs() = gatt.post(delayMs = 1_000) {
        if (callBusy) return@post
        gatt.takePages().forEach { heldSyncs[it.optString("kind")] = it }
        heldPhoto?.let { heldPhoto = null; photo(it) }
        if (heldSyncs.isEmpty()) return@post
        val held = heldSyncs.values.toList()
        heldSyncs.clear()
        Log.i(TAG, "answering ${held.size} sync held for a call")
        held.forEach { sync(it) }
    }

    /** Reads history pages, in order: never on the GATT thread, which may carry a call's sound. */
    private val historyWorker = java.util.concurrent.Executors.newSingleThreadExecutor()
    /** Moves on when something a page may hold changed on A: a page read before that is read again, so it can't undo the change on I. */
    @Volatile private var historyVersion = 0

    private fun historyChanged() {
        historyVersion++
        gatt.takePages().forEach { sync(it) }
    }

    /** A page read before it was asked for: good for exactly this link, request and [historyVersion]. */
    private class Ahead(val link: LinkEngine?, val version: Int, val request: String, val page: Gatt.Page)

    /** Per kind, the page after the last one answered, read while that one travels. [historyWorker] only. */
    private val ahead = HashMap<String, Ahead>()

    private fun sync(m: JSONObject) {
        val kind = m.optString("kind")
        if (callBusy) { heldSyncs[kind] = m; return }
        val asked = gatt.engine
        val version = historyVersion
        historyWorker.execute {
            val ready = ahead.remove(kind)?.takeIf { it.link === asked && it.version == version && it.request == pageKey(m) }
            val page = runCatching { ready?.page ?: historyPage(m) }
            gatt.post {
                when {
                    gatt.engine !== asked -> Unit
                    callBusy -> heldSyncs[kind] = m
                    version != historyVersion -> sync(m)
                    else -> page.getOrThrow()?.let { gatt.sendPage(it) }
                }
            }
            val next = page.getOrNull()?.next ?: return@execute
            if (gatt.engine !== asked || version != historyVersion) return@execute
            runCatching { historyPage(next) }.getOrNull()?.let { ahead[kind] = Ahead(asked, version, pageKey(next), it) }
        }
    }

    private fun pageKey(m: JSONObject) = "${m.opt("cursor")} ${m.optInt("limit", 200)} ${m.optBoolean("z")}"

    /**
     * One page of history (PROTOCOL.md 6, "Sync and cursors"). Full history, oldest first.
     * Pages stop at [limit] items or about 40 KB of JSON, whichever comes first, so a record never
     * nears the 64 KB packet limit. Cursors are "v2:<last id>"; anything else starts over from the
     * beginning (older iPhones held 30-day cursors), and the iPhone de-duplicates by id.
     */
    private fun historyPage(m: JSONObject): Gatt.Page? {
        val kind = m.optString("kind")
        val started = System.nanoTime()
        val limit = m.optInt("limit", 200).coerceIn(1, 200)
        val cursor = if (m.isNull("cursor")) null else m.optString("cursor")
        val afterId = cursor?.takeIf { it.startsWith("v2:") }?.removePrefix("v2:")?.toLongOrNull() ?: 0L
        val items = when (kind) {
            "sms" -> phone.smsAfter(afterId, 0, limit + 1)
            "calls" -> phone.callsAfter(afterId, 0, limit + 1)
            "contacts" -> phone.contactsAfter(afterId, limit + 1)
            else -> return null
        }
        val read = System.nanoTime()
        val page = ArrayList<JSONObject>()
        var bytes = 0
        for (item in items.take(limit)) {
            val size = item.toString().toByteArray().size
            if (page.isNotEmpty() && bytes + size > PAGE_BYTES) break
            page += item
            bytes += size
        }
        val last = page.lastOrNull()?.getString("id") ?: afterId.toString()
        val more = items.size > page.size
        val left = if (!more) 0 else when (kind) {
            "sms" -> smsStates?.keys?.count { it > last.toLong() } ?: phone.smsCountAfter(last.toLong())
            "calls" -> callIds?.count { it > last.toLong() } ?: phone.callsCountAfter(last.toLong())
            else -> phone.contactsCountAfter(last.toLong())
        }
        val counted = System.nanoTime()
        val json = JSONObject().put("t", "page").put("kind", kind).put("items", JSONArray(page))
            .put("cursor", "v2:$last").put("more", more).put("left", left).toString().toByteArray()
        val plain = if (m.optBoolean("z") && json.size < Pack.LIMIT) Pack.deflate(json) else json
        fun ms(a: Long, b: Long) = (b - a) / 1_000_000
        val what = "page $kind: ${page.size} items, ${json.size} B, read ${ms(started, read)} count ${ms(read, counted)} pack ${ms(counted, System.nanoTime())} ms"
        return Gatt.Page(m, plain, what, if (more) JSONObject(m.toString()).put("cursor", "v2:$last") else null)
    }

    /**
     * Debug (SYNC_AGAIN over adb, verify skill 2d): the iPhone fetches texts again from after `--el from <id>`, as after a
     * new pairing (0: all of them). An empty page makes it ask with that cursor; items it has are replaced by themselves.
     */
    private fun syncAgain(from: Long) = gatt.post {
        push(JSONObject().put("t", "page").put("kind", "sms").put("items", JSONArray()).put("cursor", "v2:$from").put("more", true))
    }

    /** The iPhone's own star needs no contacts re-sync: the version it was told about moves along with the write. */
    private fun setStar(m: JSONObject) {
        contactsWorker.execute { // not on the GATT thread, which may carry a call's sound
            val id = m.optString("id").toLongOrNull()
            val known = away.getInt("contacts_sig", 0) == phone.contactsSignature()
            val ok = id != null && phone.setStar(id, m.optBoolean("on"))
            if (ok && known) away.edit().putInt("contacts_sig", phone.contactsSignature()).apply()
            gatt.post { historyChanged(); push(JSONObject().put("t", "starred").put("id", m.optString("id")).put("on", m.optBoolean("on")).put("ok", ok)) }
        }
    }

    /** Reads photos and writes stars, in order. */
    private val contactsWorker = java.util.concurrent.Executors.newSingleThreadExecutor()
    /** The photo being sent in parts, and what it is of. Photo thread only. */
    private var photoBytes: Pair<String, ByteArray?>? = null
    /** A part asked for while a call rings or is relayed: it would hold up the sound, as a page would. */
    private var heldPhoto: JSONObject? = null

    /** One part of a contact's photo (PROTOCOL.md 6, "Photos"). Read and encoded off the GATT thread. */
    private fun photo(m: JSONObject) {
        if (callBusy) { heldPhoto = m; return }
        val (id, key, size) = listOf("id", "key", "size").map { m.optString(it) }
        val part = m.optInt("part")
        val asked = gatt.engine
        contactsWorker.execute {
            val what = "$id $key $size"
            if (photoBytes?.first != what || part == 0) photoBytes = what to id.toLongOrNull()?.let { phone.photo(it, key, size == "l") }
            val bytes = photoBytes?.second
            val answer = JSONObject().put("t", "photo").put("id", id).put("key", key).put("size", size)
            val from = part * PHOTO_PART
            if (bytes == null || from !in bytes.indices) answer.put("none", true)
            else answer.put("part", part).put("parts", (bytes.size + PHOTO_PART - 1) / PHOTO_PART)
                .put("data", android.util.Base64.encodeToString(bytes, from, minOf(PHOTO_PART, bytes.size - from), android.util.Base64.NO_WRAP))
            gatt.post { if (gatt.engine !== asked) Unit else if (callBusy) heldPhoto = m else push(answer) }
        }
    }

    private fun sendText(m: JSONObject) {
        val req = m.optString("req")
        val to = m.optString("to")
        val body = m.optString("body")
        if (to.isBlank() || body.isBlank() || !phone.has(Manifest.permission.SEND_SMS)) {
            push(JSONObject().put("t", "sent").put("req", req).put("ok", false).put("err", "not allowed"))
            return
        }
        val base = getSystemService(SmsManager::class.java)
        val sms = phone.subForSlot(m.optInt("sim", 0).takeIf { it > 0 })?.let { base.createForSubscriptionId(it) } ?: base
        val parts = sms.divideMessage(body)
        val action = "app.ibridge.SENT.$req"
        val sent = PendingIntent.getBroadcast(this, req.hashCode(), Intent(action).setPackage(packageName), PendingIntent.FLAG_IMMUTABLE)
        var remaining = parts.size
        var ok = true
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) {
                ok = ok && resultCode == android.app.Activity.RESULT_OK
                if (--remaining > 0) return
                unregisterReceiver(this)
                gatt.post {
                    push(JSONObject().put("t", "sent").put("req", req).put("ok", ok).apply { if (!ok) put("err", "carrier refused") })
                }
            }
        }
        registerReceiver(receiver, IntentFilter(action), RECEIVER_NOT_EXPORTED)
        try {
            sms.sendMultipartTextMessage(to, null, parts, ArrayList(List(parts.size) { sent }), null)
        } catch (e: Exception) { // e.g. a number the radio rejects: answer anyway, or the iPhone waits forever
            Log.w(TAG, "send failed: ${e.javaClass.simpleName}")
            unregisterReceiver(receiver)
            push(JSONObject().put("t", "sent").put("req", req).put("ok", false).put("err", "not sent"))
        }
    }

    /**
     * `endCall` ends the foreground call when one is active, not the call ringing over it: with any other call on the
     * Galaxy (a relayed one included) the decline is ignored and the waiting call keeps ringing.
     */
    @SuppressLint("MissingPermission")
    private fun declineCall(callId: String) {
        if (!phone.has(Manifest.permission.ANSWER_PHONE_CALLS)) return
        if (relay.active || relay.otherCall || inCallAudioMode()) { Log.i(TAG, "decline ignored: another call is active"); return }
        @Suppress("DEPRECATION")
        val ended = getSystemService(TelecomManager::class.java).endCall()
        if (ended) {
            push(JSONObject().put("t", "call.end").put("call", callId).put("how", "declined"))
            if (ringing?.first == callId) { ringing = null; ringMsg = null } // the IDLE broadcast that follows is not a missed call
        }
    }

    /** Telecom holds an in-call audio mode while a call is dialing, active or held (only ringtone mode while one just rings). */
    private fun inCallAudioMode() = getSystemService(android.media.AudioManager::class.java).mode in setOf(
        android.media.AudioManager.MODE_IN_CALL, android.media.AudioManager.MODE_IN_COMMUNICATION,
        android.media.AudioManager.MODE_CALL_REDIRECT, android.media.AudioManager.MODE_COMMUNICATION_REDIRECT,
    )

    // ---- live events ----

    private var smsScan = 0

    /** One look 300 ms after the text store goes quiet: an incoming text fires several changes. */
    private val smsObserver = object : ContentObserver(observerHandler) {
        override fun onChange(selfChange: Boolean) = gatt.post {
            val n = ++smsScan
            gatt.post(delayMs = 300) { if (n == smsScan) scanSms() }
        }
    }

    /** Diffs the text store against the last look: new texts, read ones, re-stated ones (pending → ok / failed), deleted ones. */
    private fun scanSms() {
        val now = phone.smsStates() ?: return // no permission, or the read failed: look again on the next change
        val before = smsStates ?: run { smsStates = now; return }
        smsStates = now
        val added = now.keys.filter { it !in before }
        // The text store reuses the highest id after a delete: that id is not gone any more, and the iPhone's
        // cursor is already past it, so its row has to come by catch-up, not by cursor sync.
        val reused = added.filter { it <= maxSmsId }.toSet()
        if (reused.isNotEmpty()) {
            dropAway("gone", reused)
            recent.replaceAll { (t, key, ids) -> Triple(t, key, if (key == "gone") ids - reused else ids) }
        }
        maxSmsId = maxOf(maxSmsId, now.keys.maxOrNull() ?: 0)
        val restated = now.filter { (id, v) -> before[id]?.let { it shr 1 != v shr 1 } == true }.keys
        val read = now.filter { (id, v) -> before[id]?.let { it and 1 == 0 && v and 1 == 1 } == true }.keys
        val gone = before.keys.filter { it !in now }
        if (restated.isNotEmpty() || read.isNotEmpty() || gone.isNotEmpty() || reused.isNotEmpty()) historyChanged()
        phone.smsByIds(added).forEach { item ->
            val id = item.getString("id").toLong()
            if (!pushNewSms(item) && id in reused) keepAway("state", listOf(id))
        }
        val (pushed, missed) = phone.smsByIds(restated).partition { push(JSONObject(it.toString()).put("t", "sms")) }
        keepAway("state", missed.map { it.getString("id").toLong() })
        remember("state", pushed.map { it.getString("id").toLong() })
        for ((key, ids) in listOf("read" to read, "gone" to gone)) {
            if (ids.isEmpty()) continue
            if (pushIds(if (key == "read") "sms.read" else "sms.gone", ids)) remember(key, ids) else keepAway(key, ids)
        }
    }

    /** False when the link is down. */
    private fun pushNewSms(item: JSONObject): Boolean {
        if (!push(JSONObject(item.toString()).put("t", "sms"))) {
            if (Link.peer != null && item.optString("dir") == "in") Link.countWaiting()
            return false
        }
        Link.countSent(text = true)
        item.optString("code").takeIf { it.isNotEmpty() }?.let { code ->
            push(
                JSONObject().put("t", "otp").put("sms", item.getString("id")).put("code", code)
                    .put("from", item.optString("name", item.getString("addr"))).put("ts", item.getLong("ts"))
            )
        }
        return true
    }

    /** Every call-log id at the last look, to find deleted rows. */
    @Volatile private var callIds: HashSet<Long>? = null

    private val callObserver = object : ContentObserver(observerHandler) {
        override fun onChange(selfChange: Boolean) = gatt.post {
            phone.callsAfter(lastCallId, 0, 50).forEach { item ->
                lastCallId = maxOf(lastCallId, item.getString("id").toLong())
                if (push(JSONObject(item.toString()).put("t", "call"))) Link.countSent(call = true)
            }
            val now = phone.callIds() ?: return@post // the read failed: look again on the next change
            val gone = callIds?.filter { it !in now }.orEmpty()
            callIds = now
            if (gone.isNotEmpty()) { historyChanged(); if (pushIds("calls.gone", gone)) remember("callsGone", gone) else keepAway("callsGone", gone) }
        }
    }

    private var contactsCheckDue = false

    /** Contacts sync accounts touch the store often: look at most every 10 s, and only tell the iPhone on a real change. */
    private val contactsObserver = object : ContentObserver(observerHandler) {
        override fun onChange(selfChange: Boolean) = gatt.post {
            phone.forgetEndings()
            if (contactsCheckDue) return@post
            contactsCheckDue = true
            gatt.post(delayMs = 10_000) { contactsCheckDue = false; checkContacts() }
        }
    }

    private fun checkContacts() = contactsWorker.execute {
        if (!phone.has(Manifest.permission.READ_CONTACTS)) return@execute
        val sig = phone.contactsSignature()
        gatt.post { contactsSeen(sig) }
    }

    private fun contactsSeen(sig: Int) {
        if (sig == away.getInt("contacts_sig", 0)) return
        phone.forgetNames() // a number that had no name may have one now
        val sent = push(JSONObject().put("t", "contacts.changed"))
        away.edit().putInt("contacts_sig", sig).putBoolean("contacts", !sent && Link.peer != null).apply()
        if (sent) remember("contacts", emptyList())
    }

    private var smsWatched = false
    private var callsWatched = false
    private var contactsWatched = false

    /** Idempotent. Starts from the newest row so only texts and calls after this moment go out live. */
    private fun registerObservers() = gatt.post {
        if (!smsWatched && phone.has(Manifest.permission.READ_SMS)) {
            smsStates = phone.smsStates()
            maxSmsId = smsStates?.keys?.maxOrNull() ?: 0
            contentResolver.registerContentObserver(Telephony.Sms.CONTENT_URI, true, smsObserver)
            smsWatched = true
        }
        if (!callsWatched && phone.has(Manifest.permission.READ_CALL_LOG)) {
            lastCallId = phone.latestCallId()
            callIds = phone.callIds()
            contentResolver.registerContentObserver(CallLog.Calls.CONTENT_URI, true, callObserver)
            callsWatched = true
        }
        if (!contactsWatched && phone.has(Manifest.permission.READ_CONTACTS)) {
            contentResolver.registerContentObserver(android.provider.ContactsContract.Contacts.CONTENT_URI, true, contactsObserver)
            contactsWatched = true
            checkContacts() // contacts may have changed while the service was not running
        }
    }

    /** Ringing state from [CallReceiver]: one `call.ring`, then one `call.end`. */
    private var ringing: Pair<String, String>? = null
    /** The `call.ring` of the call still ringing, sent again after `hello` (the iPhone may have relinked mid-ring). */
    private var ringMsg: JSONObject? = null

    private fun onCallEvent(e: CallEvent) {
        when (e.state) {
            "RINGING" -> {
                stopRing("a call")
                relay.onPhoneRinging()
                val number = e.number ?: return // the first broadcast has no number; the second one does
                if (ringing?.second == number) return
                val id = "c${System.currentTimeMillis()}"
                ringing = id to number
                ringMsg = JSONObject().put("t", "call.ring").put("call", id).put("addr", number)
                    .putOpt("name", phone.nameFor(number)).put("sim", e.subId?.let { phone.slotForSubscription(it) } ?: 1)
                    .put("ts", System.currentTimeMillis())
                push(ringMsg!!)
                silenceRinger()
            }
            "OFFHOOK" -> {
                stopRing("a call")
                ringing?.let { (id, _) -> push(JSONObject().put("t", "call.end").put("call", id).put("how", "answered")); ringing = null; ringMsg = null }
            }
            "IDLE" -> {
                ringing?.let { (id, _) -> push(JSONObject().put("t", "call.end").put("call", id).put("how", "missed")); ringing = null; ringMsg = null }
                relay.onPhoneIdle()
            }
        }
        answerHeldSyncs()
    }

    /**
     * The iPhone rings with CallKit while the call can move there, so the Galaxy goes quiet (setting `silence_ringer`,
     * on unless turned off). Only while the iPhone is live and audio is ready.
     */
    private fun silenceRinger() {
        if (gatt.engine?.isLive != true || CallAudio.state != app.ibridge.call.AudioState.READY) return
        if (!getSharedPreferences("calls", MODE_PRIVATE).getBoolean("silence_ringer", true)) return
        if (CallAudio.command(JSONObject().put("c", "silence"))) Log.i(TAG, "ringer silenced: the call rings on the iPhone")
    }

    private val stateReceiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) {
            when (i.action) {
                BluetoothAdapter.ACTION_STATE_CHANGED -> when (i.getIntExtra(BluetoothAdapter.EXTRA_STATE, 0)) {
                    BluetoothAdapter.STATE_ON -> gatt.start()
                    BluetoothAdapter.STATE_TURNING_OFF -> { gatt.post { keepRecent(); relay.onLinkDown(); ringLinkDown() }; gatt.stop(); Link.setConnected(false) }
                }
                else -> gatt.post { sendStatus() }
            }
        }
    }

    data class CallEvent(val state: String, val number: String?, val subId: Int? = null)

    companion object {
        const val TAG = "iBridge"
        @Volatile var again: ((Long) -> Unit)? = null
        /** Starts (true) or stops the find-my-phone sound: the notification's Stop and the debug RING broadcast. */
        @Volatile var ringControl: ((Boolean, String) -> Unit)? = null
        /** The running service, for the DUMP-only debug broadcasts. */
        @Volatile var running: BridgeService? = null
        const val CHANNEL = "link"
        const val ACTION_UNLINK = "app.ibridge.UNLINK"
        const val PAGE_BYTES = 40_000
        /** Raw bytes per photo record: a ringing call or a text waits behind one (about 60 ms at the link's full MTU, 0.5 s at 23). */
        const val PHOTO_PART = 5_000
        /** Away keys sent as id lists after `hello`, and their message types. */
        val AWAY_IDS = listOf("read" to "sms.read", "gone" to "sms.gone", "callsGone" to "calls.gone")

        /** The name the user sees in Settings ("Galaxy S21 Ultra"), not the model code ("SM-G998B"). */
        fun deviceName(context: Context): String =
            android.provider.Settings.Global.getString(context.contentResolver, "device_name")?.takeIf { it.isNotBlank() } ?: Build.MODEL
        val calls = MutableSharedFlow<CallEvent>(extraBufferCapacity = 8)

        fun canStart(context: Context) =
            context.checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED &&
                context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED

        fun start(context: Context, action: String? = null) {
            if (!canStart(context)) return
            context.startForegroundService(Intent(context, BridgeService::class.java).setAction(action))
        }
    }
}
