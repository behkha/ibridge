package app.ibridge.data

import android.Manifest
import android.annotation.SuppressLint
import android.content.ContentResolver
import android.content.ContentUris
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.database.Cursor
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.BatteryManager
import android.os.Bundle
import android.os.PowerManager
import android.provider.CallLog
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Phone as PhoneKind
import android.provider.Telephony
import android.telephony.PhoneNumberUtils
import android.telephony.SubscriptionManager
import android.telephony.TelephonyManager
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.util.concurrent.ConcurrentHashMap

/** Reads the phone's texts, calls, contacts and status as PROTOCOL.md section 6 items. */
class Phone(private val context: Context) {
    private val resolver = context.contentResolver

    /**
     * Query with a limit passed as Bundle args. The call log provider uses strict SQL grammar
     * (Android 11+) and throws on "LIMIT" inside the sort order.
     */
    private fun query(uri: Uri, cols: Array<String>, where: String?, args: Array<String>?, order: String, limit: Int): Cursor? =
        resolver.query(uri, cols, Bundle().apply {
            if (where != null) putString(ContentResolver.QUERY_ARG_SQL_SELECTION, where)
            if (args != null) putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, args)
            putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, order)
            putInt(ContentResolver.QUERY_ARG_LIMIT, limit)
        }, null)

    fun has(permission: String) = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    // ---- names ----

    private val names = ConcurrentHashMap<String, String>()

    fun nameFor(addr: String): String? {
        if (addr.isBlank() || !has(Manifest.permission.READ_CONTACTS)) return null
        names[addr]?.let { return it.ifEmpty { null } }
        val name = if (mayBeContact(addr)) lookUp(addr) else null
        names[addr] = name ?: ""
        return name
    }

    private fun lookUp(addr: String): String? = runCatching {
        val uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(addr))
        resolver.query(uri, arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull()

    /** The last digits of every contact's number; null until read. A history has thousands of senders, and a [lookUp] takes 30 ms. */
    @Volatile private var endings: Set<String>? = null

    /** False only when no contact's number ends like [addr]: Android matches a number on at least its last 7 digits. */
    private fun mayBeContact(addr: String): Boolean {
        val ends = endings ?: runCatching {
            resolver.query(PhoneKind.CONTENT_URI, arrayOf(PhoneKind.NUMBER), null, null, null)?.use { c ->
                buildSet {
                    while (c.moveToNext()) {
                        val n = c.getString(0).orEmpty()
                        add(ending(n))
                        add(ending(n.takeWhile { it.isDigit() || it in "+()-./" || it.isWhitespace() })) // without an extension
                    }
                    remove("")
                }
            }
        }.getOrNull()?.also { endings = it } ?: return true
        val e = ending(addr)
        return if (e.length == ENDING) e in ends || ends.any { it.length < ENDING && e.endsWith(it) } else ends.any { it.endsWith(e) }
    }

    /** Letters become keypad digits, as in Android's own matching. */
    private fun ending(number: String) = PhoneNumberUtils.normalizeNumber(number).takeLast(ENDING)

    fun forgetNames() { forgetEndings(); names.clear() }

    /** Contacts may have changed: the next unknown sender is checked against them as they are then. */
    fun forgetEndings() { endings = null }

    // ---- SIM slots ----

    @Volatile private var subsCache: Pair<Long, List<android.telephony.SubscriptionInfo>>? = null

    /** The active SIMs, cached for 10 s: a sync asks once per text, and each ask is a system call. */
    @SuppressLint("MissingPermission")
    private fun subscriptions(): List<android.telephony.SubscriptionInfo> {
        if (!has(Manifest.permission.READ_PHONE_STATE)) return emptyList()
        val now = System.currentTimeMillis()
        subsCache?.let { (at, list) -> if (now - at < 10_000) return list }
        val list = context.getSystemService(SubscriptionManager::class.java).activeSubscriptionInfoList.orEmpty()
        subsCache = now to list
        return list
    }

    private fun slotForSub(subId: Int): Int = subscriptions().firstOrNull { it.subscriptionId == subId }?.simSlotIndex?.plus(1) ?: 1

    fun slotForSubscription(subId: Int): Int = slotForSub(subId)

    fun subForSlot(slot: Int?): Int? = subscriptions().firstOrNull { it.simSlotIndex + 1 == slot }?.subscriptionId

    // ---- texts ----

    private val smsCols = arrayOf(
        Telephony.Sms._ID, Telephony.Sms.THREAD_ID, Telephony.Sms.ADDRESS, Telephony.Sms.BODY,
        Telephony.Sms.DATE, Telephony.Sms.TYPE, Telephony.Sms.READ, Telephony.Sms.SUBSCRIPTION_ID,
    )

    private fun smsItem(c: Cursor): JSONObject {
        val addr = c.getString(2).orEmpty()
        val type = c.getInt(5)
        val body = c.getString(3).orEmpty()
        return JSONObject()
            .put("id", c.getLong(0).toString())
            .put("thread", c.getLong(1).toString())
            .put("addr", addr)
            .putOpt("name", nameFor(addr))
            .put("body", body)
            .putOpt("code", if (type == Telephony.Sms.MESSAGE_TYPE_INBOX) findCode(body) else null)
            .put("ts", c.getLong(4))
            .put("dir", if (type == Telephony.Sms.MESSAGE_TYPE_INBOX) "in" else "out")
            .put("read", c.getInt(6) == 1)
            .put("sim", slotForSub(c.getInt(7)))
            .put("state", when (type) {
                Telephony.Sms.MESSAGE_TYPE_FAILED -> "failed"
                Telephony.Sms.MESSAGE_TYPE_OUTBOX, Telephony.Sms.MESSAGE_TYPE_QUEUED -> "pending"
                else -> "ok"
            })
    }

    /**
     * Texts with `_id` above [afterId], oldest first. The limit is in the sort order: the text store's provider, unlike
     * the call log's, ignores [query]'s limit argument and would hand over every text still to come, for each page.
     */
    fun smsAfter(afterId: Long, sinceTs: Long, limit: Int): List<JSONObject> {
        if (!has(Manifest.permission.READ_SMS)) return emptyList()
        return resolver.query(
            Telephony.Sms.CONTENT_URI, smsCols,
            "${Telephony.Sms._ID} > ? AND ${Telephony.Sms.DATE} >= ? AND ${Telephony.Sms.TYPE} != ${Telephony.Sms.MESSAGE_TYPE_DRAFT}",
            arrayOf(afterId.toString(), sinceTs.toString()),
            "${Telephony.Sms._ID} ASC LIMIT $limit",
        )?.use { c -> buildList { while (size < limit && c.moveToNext()) add(smsItem(c)) } }.orEmpty()
    }

    /** Texts still to come after [afterId]. */
    fun smsCountAfter(afterId: Long) = countAfter(
        Telephony.Sms.CONTENT_URI, Telephony.Sms._ID, afterId, Manifest.permission.READ_SMS,
        " AND ${Telephony.Sms.TYPE} != ${Telephony.Sms.MESSAGE_TYPE_DRAFT}",
    )

    /** Re-reads specific texts, oldest first: new rows, and rows whose state changed. */
    fun smsByIds(ids: Collection<Long>): List<JSONObject> {
        if (ids.isEmpty() || !has(Manifest.permission.READ_SMS)) return emptyList()
        return ids.sorted().chunked(500).flatMap { chunk ->
            query(
                Telephony.Sms.CONTENT_URI, smsCols, "${Telephony.Sms._ID} IN (${chunk.joinToString(",")})", null,
                "${Telephony.Sms._ID} ASC", chunk.size,
            )?.use { c -> buildList { while (c.moveToNext()) add(smsItem(c)) } }.orEmpty()
        }
    }

    /**
     * Every text as `_id` → read bit | type shl 1. The SMS observer diffs two of these to find new,
     * read, re-stated (pending → sent / failed) and deleted texts. Ids and two ints only: cheap even at 10k rows.
     */
    fun smsStates(): HashMap<Long, Int>? {
        if (!has(Manifest.permission.READ_SMS)) return null
        // Null, never empty or partial, when the read fails: that would look like every text was deleted.
        return runCatching {
            resolver.query(
                Telephony.Sms.CONTENT_URI, arrayOf(Telephony.Sms._ID, Telephony.Sms.READ, Telephony.Sms.TYPE),
                "${Telephony.Sms.TYPE} != ${Telephony.Sms.MESSAGE_TYPE_DRAFT}", null, null,
            )?.use { c ->
                HashMap<Long, Int>(c.count * 2).apply { while (c.moveToNext()) put(c.getLong(0), c.getInt(1).coerceIn(0, 1) or (c.getInt(2) shl 1)) }
            }
        }.getOrNull()
    }

    /**
     * Marks texts read in Android's text store. Android ignores the write (0 rows) unless iBridge is the
     * default SMS app or holds the WRITE_SMS app-op (PROTOCOL.md "Read state").
     */
    fun markRead(ids: Collection<Long>): Int {
        if (ids.isEmpty() || !has(Manifest.permission.READ_SMS)) return 0
        val values = android.content.ContentValues().apply { put(Telephony.Sms.READ, 1); put(Telephony.Sms.SEEN, 1) }
        return ids.chunked(500).sumOf { chunk ->
            runCatching {
                resolver.update(Telephony.Sms.CONTENT_URI, values, "${Telephony.Sms._ID} IN (${chunk.joinToString(",")}) AND ${Telephony.Sms.READ} = 0", null)
            }.getOrDefault(0)
        }
    }

    // ---- calls ----

    private val callCols = arrayOf(
        CallLog.Calls._ID, CallLog.Calls.NUMBER, CallLog.Calls.CACHED_NAME, CallLog.Calls.TYPE,
        CallLog.Calls.DATE, CallLog.Calls.DURATION, CallLog.Calls.PHONE_ACCOUNT_ID,
    )

    private fun callItem(c: Cursor): JSONObject {
        val addr = c.getString(1).orEmpty()
        val kind = when (c.getInt(3)) {
            CallLog.Calls.INCOMING_TYPE, CallLog.Calls.ANSWERED_EXTERNALLY_TYPE -> "in"
            CallLog.Calls.OUTGOING_TYPE -> "out"
            CallLog.Calls.REJECTED_TYPE, CallLog.Calls.BLOCKED_TYPE -> "rejected"
            else -> "missed"
        }
        val account = c.getString(6)
        val sim = subscriptions().firstOrNull { account != null && (account == it.subscriptionId.toString()) }
            ?.simSlotIndex?.plus(1) ?: 1
        return JSONObject()
            .put("id", c.getLong(0).toString())
            .put("addr", addr)
            .putOpt("name", c.getString(2)?.ifBlank { null } ?: nameFor(addr))
            .put("kind", kind)
            .put("ts", c.getLong(4))
            .put("dur", c.getLong(5))
            .put("sim", sim)
    }

    fun callsAfter(afterId: Long, sinceTs: Long, limit: Int): List<JSONObject> {
        if (!has(Manifest.permission.READ_CALL_LOG)) return emptyList()
        return query(
            CallLog.Calls.CONTENT_URI, callCols,
            "${CallLog.Calls._ID} > ? AND ${CallLog.Calls.DATE} >= ?",
            arrayOf(afterId.toString(), sinceTs.toString()),
            "${CallLog.Calls._ID} ASC", limit,
        )?.use { c -> buildList { while (c.moveToNext()) add(callItem(c)) } }.orEmpty()
    }

    fun callsCountAfter(afterId: Long) = countAfter(CallLog.Calls.CONTENT_URI, CallLog.Calls._ID, afterId, Manifest.permission.READ_CALL_LOG)

    /** Every call-log `_id`, to find deleted rows; null when the read fails (never taken for "all deleted"). */
    fun callIds(): HashSet<Long>? {
        if (!has(Manifest.permission.READ_CALL_LOG)) return null
        return runCatching {
            resolver.query(CallLog.Calls.CONTENT_URI, arrayOf(CallLog.Calls._ID), null, null, null)?.use { c ->
                HashSet<Long>(c.count * 2).apply { while (c.moveToNext()) add(c.getLong(0)) }
            }
        }.getOrNull()
    }

    fun latestCallId(): Long = maxId(CallLog.Calls.CONTENT_URI, CallLog.Calls._ID, Manifest.permission.READ_CALL_LOG)

    // ---- contacts ----

    /** Contacts with a phone number, by contact id, starting after [afterId]. */
    fun contactsAfter(afterId: Long, limit: Int): List<JSONObject> {
        if (!has(Manifest.permission.READ_CONTACTS)) return emptyList()
        val byId = LinkedHashMap<Long, JSONObject>()
        val looks = looks()
        resolver.query(
            PhoneKind.CONTENT_URI, arrayOf(PhoneKind.CONTACT_ID, PhoneKind.DISPLAY_NAME, PhoneKind.NUMBER, PhoneKind.TYPE, PhoneKind.LABEL),
            "${PhoneKind.CONTACT_ID} > ?", arrayOf(afterId.toString()), "${PhoneKind.CONTACT_ID} ASC",
        )?.use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                if (id !in byId && byId.size == limit) break
                val item = byId.getOrPut(id) {
                    val look = looks[id]
                    JSONObject().put("id", id.toString()).put("name", c.getString(1).orEmpty()).put("phones", JSONArray())
                        .putOpt("star", if (look?.star == true) true else null).putOpt("photo", look?.photo)
                }
                val label = PhoneKind.getTypeLabel(context.resources, c.getInt(3), c.getString(4)).toString()
                item.getJSONArray("phones").put(JSONObject().put("n", c.getString(2).orEmpty()).put("label", label))
            }
        }
        return byId.values.toList()
    }

    /** What a contact looks like beyond its name: the star, and a key that changes with its photo. */
    private data class Look(val star: Boolean, val photo: String?)

    /** Contacts with a star or a photo. Photo key: the display photo's file id, else the thumbnail row and its version. */
    private fun looks(only: Long? = null): Map<Long, Look> {
        val c = ContactsContract.Contacts._ID
        val versions = HashMap<Long, Int>()
        val out = HashMap<Long, Look>()
        resolver.query(
            ContactsContract.Data.CONTENT_URI, arrayOf(ContactsContract.Data._ID, ContactsContract.Data.DATA_VERSION),
            "${ContactsContract.Data.MIMETYPE} = ?" + (only?.let { " AND ${ContactsContract.Data.CONTACT_ID} = $it" } ?: ""),
            arrayOf(ContactsContract.CommonDataKinds.Photo.CONTENT_ITEM_TYPE), null,
        )?.use { while (it.moveToNext()) versions[it.getLong(0)] = it.getInt(1) }
        resolver.query(
            ContactsContract.Contacts.CONTENT_URI,
            arrayOf(c, ContactsContract.Contacts.STARRED, ContactsContract.Contacts.PHOTO_ID, ContactsContract.Contacts.PHOTO_FILE_ID),
            only?.let { "$c = $it" } ?: "${ContactsContract.Contacts.STARRED} = 1 OR ${ContactsContract.Contacts.PHOTO_ID} IS NOT NULL", null, null,
        )?.use {
            while (it.moveToNext()) {
                val photo = when {
                    !it.isNull(3) && it.getLong(3) > 0 -> "f${it.getLong(3)}"
                    !it.isNull(2) && it.getLong(2) > 0 -> "t${it.getLong(2)}.${versions[it.getLong(2)] ?: 0}"
                    else -> null
                }
                out[it.getLong(0)] = Look(it.getInt(1) == 1, photo)
            }
        }
        return out
    }

    /** The only write to contacts: the star, on every account's copy. False when the contact is gone or not allowed. */
    fun setStar(id: Long, on: Boolean): Boolean {
        if (!has(Manifest.permission.WRITE_CONTACTS)) return false
        val values = android.content.ContentValues().apply { put(ContactsContract.Contacts.STARRED, if (on) 1 else 0) }
        return runCatching {
            resolver.update(ContentUris.withAppendedId(ContactsContract.Contacts.CONTENT_URI, id), values, null, null) > 0
        }.getOrDefault(false)
    }

    /**
     * A contact's photo as JPEG: a 160 px square, or ([large]) up to 720 px. Null when it has none, or a newer one than
     * [key]. Slow: never on the GATT thread.
     */
    fun photo(id: Long, key: String, large: Boolean): ByteArray? = runCatching {
        if (!has(Manifest.permission.READ_CONTACTS) || looks(id)[id]?.photo != key) return null
        val uri = ContentUris.withAppendedId(ContactsContract.Contacts.CONTENT_URI, id)
        val raw = ContactsContract.Contacts.openContactPhotoInputStream(resolver, uri, true)?.use { it.readBytes() } ?: return null
        val box = if (large) 720 else 160
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(raw, 0, raw.size, bounds)
        val least = minOf(bounds.outWidth, bounds.outHeight)
        val opts = BitmapFactory.Options().apply { inSampleSize = maxOf(1, Integer.highestOneBit(maxOf(1, least / box))) }
        val full = BitmapFactory.decodeByteArray(raw, 0, raw.size, opts) ?: return null
        val shown = if (large) {
            val k = minOf(1f, box.toFloat() / maxOf(full.width, full.height))
            Bitmap.createScaledBitmap(full, maxOf(1, (full.width * k).toInt()), maxOf(1, (full.height * k).toInt()), true)
        } else {
            val side = minOf(full.width, full.height)
            val square = Bitmap.createBitmap(full, (full.width - side) / 2, (full.height - side) / 2, side, side)
            if (side > box) Bitmap.createScaledBitmap(square, box, box, true) else square
        }
        ByteArrayOutputStream().also { shown.compress(Bitmap.CompressFormat.JPEG, 80, it) }.toByteArray()
    }.onFailure { Log.w("iBridge", "photo failed: ${it.javaClass.simpleName}") }.getOrNull()

    fun contactsCountAfter(afterId: Long): Int {
        if (!has(Manifest.permission.READ_CONTACTS)) return 0
        return resolver.query(PhoneKind.CONTENT_URI, arrayOf(PhoneKind.CONTACT_ID), "${PhoneKind.CONTACT_ID} > ?", arrayOf(afterId.toString()), null)
            ?.use { c -> HashSet<Long>().apply { while (c.moveToNext()) add(c.getLong(0)) }.size } ?: 0
    }

    /** A hash of every contact's name and numbers: changes when a contact is added, edited or deleted. */
    fun contactsSignature(): Int {
        if (!has(Manifest.permission.READ_CONTACTS)) return 0
        var h = 1
        runCatching {
            resolver.query(
                PhoneKind.CONTENT_URI, arrayOf(PhoneKind.CONTACT_ID, PhoneKind.DISPLAY_NAME, PhoneKind.NUMBER, PhoneKind.TYPE, PhoneKind.LABEL),
                null, null, "${PhoneKind.CONTACT_ID} ASC, ${PhoneKind.NUMBER} ASC",
            )?.use { c ->
                while (c.moveToNext()) for (i in 0 until 5) h = 31 * h + (c.getString(i)?.hashCode() ?: 0)
            }
            h = 31 * h + looks().hashCode()
        }
        return h
    }

    // ---- status ----

    @SuppressLint("MissingPermission")
    fun signalLevel(): Int {
        if (!has(Manifest.permission.READ_PHONE_STATE)) return -1
        return context.getSystemService(TelephonyManager::class.java).signalStrength?.level ?: -1
    }

    @SuppressLint("MissingPermission")
    fun status(name: String, perms: JSONObject): JSONObject {
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.let { it.getIntExtra(BatteryManager.EXTRA_LEVEL, 0) * 100 / it.getIntExtra(BatteryManager.EXTRA_SCALE, 100) } ?: -1
        val plugged = (battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0
        val tm = context.getSystemService(TelephonyManager::class.java)
        val sims = JSONArray()
        subscriptions().forEach { s ->
            sims.put(
                JSONObject()
                    .put("sim", s.simSlotIndex + 1)
                    .put("carrier", s.carrierName?.toString().orEmpty())
                    .put("signal", tm.createForSubscriptionId(s.subscriptionId).signalStrength?.level ?: 0)
            )
        }
        return JSONObject().put("t", "status").put("battery", level).put("charging", plugged)
            .put("sims", sims).put("perms", perms).put("name", name)
    }

    fun ignoresBatteryOptimizations(): Boolean =
        context.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(context.packageName)

    /** The cursor's own count: the call log provider refuses `count(*)`. */
    private fun countAfter(uri: Uri, col: String, afterId: Long, perm: String, and: String = ""): Int {
        if (!has(perm)) return 0
        return resolver.query(uri, arrayOf(col), "$col > ?$and", arrayOf(afterId.toString()), null)?.use { it.count } ?: 0
    }

    private fun maxId(uri: Uri, col: String, perm: String): Long {
        if (!has(perm)) return 0
        return query(uri, arrayOf(col), null, null, "$col DESC", 1)?.use {
            if (it.moveToFirst()) it.getLong(0) else 0
        } ?: 0
    }

    companion object {
        private const val ENDING = 5
        private val CODE_WORDS = Regex("(code|کد|رمز|pin|otp|password|passcode|verification)", RegexOption.IGNORE_CASE)
        private val DIGITS = Regex("(?<![0-9])[0-9]{4,8}(?![0-9])")

        /** PROTOCOL.md "One-time codes": Persian and Arabic digits are mapped to ASCII first. */
        fun findCode(body: String): String? {
            val ascii = buildString {
                body.forEach { ch ->
                    append(
                        when (ch) {
                            in '۰'..'۹' -> '0' + (ch - '۰')
                            in '٠'..'٩' -> '0' + (ch - '٠')
                            else -> ch
                        }
                    )
                }
            }
            if (!CODE_WORDS.containsMatchIn(ascii)) return null
            val runs = DIGITS.findAll(ascii).map { it.value }.toList()
            return runs.singleOrNull()
        }
    }
}
