package app.ibridge.call

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.provider.Settings
import android.util.Log
import com.flyfishxu.kadb.Kadb
import com.flyfishxu.kadb.cert.KadbCert
import kotlinx.coroutines.runBlocking
import java.io.File
import java.net.InetAddress
import java.net.NetworkInterface
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * iBridge's own ADB client for this phone's Wireless debugging (Kadb, Apache-2.0): pair once with the code the
 * user types, then connect and run one shell command to start the call helper. Blocking; call off the main thread.
 *
 * The RSA key Android trusts after pairing lives in app-private no-backup storage. Android forgets a key not used
 * for 7 days (`adb_allowed_connection_time`), so [lastUse] lets the caller connect again before that.
 */
class Adb(private val context: Context) {
    private val dir = File(context.noBackupFilesDir, "adb").apply { mkdirs() }
    private val certFile = File(dir, "cert.der")
    private val keyFile = File(dir, "key.der")
    private val prefs = context.getSharedPreferences("adb", Context.MODE_PRIVATE)

    /** True once a pairing succeeded. Unpairing on the phone is noticed only when a connect is refused. */
    val paired get() = prefs.getBoolean("paired", false)
    val lastUse get() = prefs.getLong("last_use", 0)

    /** The phone refused our key (unpaired in Settings, or expired): setup starts over. */
    fun forget() { prefs.edit().putBoolean("paired", false).apply(); Log.i(TAG, "adb: pairing forgotten") }

    private fun loadKey() {
        if (certFile.exists() && keyFile.exists()) {
            runCatching { KadbCert.set(certFile.readBytes(), keyFile.readBytes()); return }
                .onFailure { Log.w(TAG, "adb key unreadable, making a new one: ${it.javaClass.simpleName}") }
        }
        val (cert, key) = KadbCert.get(cn = "iBridge", ou = "iBridge", o = "iBridge", l = "-", st = "-", c = "-",
            notAfter = System.currentTimeMillis() + 30 * 365L * 86_400_000)
        certFile.writeBytes(cert)
        keyFile.writeBytes(key)
        prefs.edit().putBoolean("paired", false).apply() // a new key is not paired with anything
    }

    // ---- Wireless debugging switch ----

    val wirelessOn get() = Settings.Global.getInt(context.contentResolver, "adb_wifi_enabled", 0) == 1
    val developerOptionsOn get() = Settings.Global.getInt(context.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1
    val canSwitch get() = context.checkSelfPermission("android.permission.WRITE_SECURE_SETTINGS") == android.content.pm.PackageManager.PERMISSION_GRANTED

    /** Samsung Auto Blocker (One UI 6+). Null when the phone does not tell this app. */
    val autoBlocker: Boolean? get() = try {
        Settings.Secure.getInt(context.contentResolver, "rampart_main_switch_enabled").let { it == 1 }
    } catch (e: Exception) { null }

    // ---- HyperOS (Xiaomi, Redmi, POCO): docs/notes/hyperos-call-helper.md ----

    /** Xiaomi's HyperOS or MIUI, which add two switches before the helper can keep calls going after a restart. */
    val hyperOs: Boolean by lazy { sysprop("ro.mi.os.version.name").isNotEmpty() || sysprop("ro.miui.ui.version.name").isNotEmpty() }

    /** HyperOS "Background autostart" for iBridge (its app-op 10008); null when the phone doesn't say. */
    val autostart: Boolean? get() = if (!hyperOs) null else runCatching {
        val ops = context.getSystemService(android.app.AppOpsManager::class.java)
        val mode = android.app.AppOpsManager::class.java.getMethod("checkOpNoThrow", Int::class.javaPrimitiveType, Int::class.javaPrimitiveType, String::class.java)
            .invoke(ops, OP_AUTOSTART, android.os.Process.myUid(), context.packageName) as Int
        mode == android.app.AppOpsManager.MODE_ALLOWED
    }.getOrNull()

    /**
     * The phone restarted since the setup sheet first asked for one: HyperOS applies "USB debugging (Security settings)"
     * only after a restart. The first call remembers the boot count.
     */
    fun restartedSinceAsked(): Boolean {
        val now = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)
        if (canSwitch) { prefs.edit().remove("restart_asked_boot").apply(); return false } // done: a later loss starts over
        val asked = prefs.getInt("restart_asked_boot", -1)
        if (asked < 0) { prefs.edit().putInt("restart_asked_boot", now).apply(); return false }
        return now > asked
    }

    private fun sysprop(key: String): String = runCatching {
        Class.forName("android.os.SystemProperties").getMethod("get", String::class.java).invoke(null, key) as String
    }.getOrDefault("")

    /** iBridge turned Wireless debugging on and has not seen it off since (kept across a process death mid-start). */
    val wirelessOurs get() = prefs.getBoolean("wireless_ours", false)

    /**
     * Turns Wireless debugging on or off. False when Android did not take it (Auto Blocker, no Wi-Fi, no permission).
     * Turning it on marks it as iBridge's before the switch; seeing it off clears the mark.
     */
    fun setWireless(on: Boolean): Boolean {
        if (!canSwitch) return (wirelessOn == on).also { if (it && !on) prefs.edit().remove("wireless_ours").apply() }
        if (on) prefs.edit().putBoolean("wireless_ours", true).commit()
        try { Settings.Global.putInt(context.contentResolver, "adb_wifi_enabled", if (on) 1 else 0) } catch (e: SecurityException) { return false }
        for (i in 0 until 15) { if (wirelessOn == on) break; Thread.sleep(200) }
        val ok = wirelessOn == on
        if (ok && !on) prefs.edit().remove("wireless_ours").apply()
        return ok
    }

    // ---- pairing and running ----

    /** Pairs with the code shown under "Pair device with pairing code". Throws on a wrong code or no pairing screen. */
    fun pair(code: String) {
        loadKey()
        val port = discover(PAIRING, 8_000) ?: throw IllegalStateException("no pairing service: is “Pair device with pairing code” open?")
        runBlocking { Kadb.pair(LOCALHOST, port, code.trim(), "iBridge") }
        prefs.edit().putBoolean("paired", true).putLong("last_use", System.currentTimeMillis()).apply()
        Log.i(TAG, "adb: paired")
    }

    /** Connects over Wireless debugging (which must be on) and runs [command]; returns its output. */
    fun shell(command: String): String {
        loadKey()
        // mDNS can still hold the port of an earlier Wireless debugging session: try every port seen for this phone.
        // Right after Wireless debugging turns on, the new port is announced a moment later: look again a few times.
        // No new record of this phone: adbd's announcement may have failed (HyperOS starts mdnsd on demand and adbd's
        // first registration can come too early, error -65563; adbd does not retry while Wireless debugging stays on).
        // Then this phone's own listening ports are searched once (docs/notes/hyperos-call-helper.md).
        val tried = HashSet<Int>()
        var scanned = false
        var last: Exception? = null
        repeat(4) { round ->
            if (round > 0) Thread.sleep(2_000)
            var ports = discoverAll(CONNECT, 8_000, settleMs = 1_500)
            if (!scanned && ports.all { it in tried }) { scanned = true; ports = ports + scanLoopback() }
            for (port in ports) {
                if (!tried.add(port)) continue
                try {
                    Kadb.create(LOCALHOST, port, connectTimeout = 5_000, socketTimeout = 15_000).use { k ->
                        val r = k.shell(command)
                        prefs.edit().putLong("last_use", System.currentTimeMillis()).apply()
                        return r.allOutput
                    }
                } catch (e: java.net.ConnectException) {
                    Log.i(TAG, "adb: port $port refused (stale mDNS record)"); last = e
                }
            }
        }
        throw last ?: IllegalStateException("no Wireless debugging service")
    }

    /**
     * adbd's Wireless debugging port without mDNS: the loopback ports in Android's ephemeral range (37000-50000, then the
     * kernel's 32768-60999) whose listener answers an ADB hello with STLS, which only adbd's TLS server does. Only this
     * phone's loopback is searched, and the connection after it is still TLS with iBridge's paired key.
     */
    private fun scanLoopback(): List<Int> {
        val t0 = android.os.SystemClock.elapsedRealtime()
        val pool = java.util.concurrent.Executors.newFixedThreadPool(32)
        try {
            for (range in listOf(37_000..50_000, (32_768..36_999) + (50_001..60_999))) {
                val found = range.map { p -> pool.submit<Int?> { p.takeIf { speaksTls(it) } } }.mapNotNull { it.get() }
                if (found.isNotEmpty()) {
                    Log.i(TAG, "adb: no mDNS record of this phone; adbd found on $found by its loopback ports in ${android.os.SystemClock.elapsedRealtime() - t0} ms")
                    return found
                }
            }
        } finally { pool.shutdownNow() }
        Log.i(TAG, "adb: no mDNS record of this phone and no adbd on its loopback ports (${android.os.SystemClock.elapsedRealtime() - t0} ms)")
        return emptyList()
    }

    /** True when 127.0.0.1:[port] answers an ADB CNXN with STLS (adbd's TLS server asking for the TLS handshake). */
    private fun speaksTls(port: Int): Boolean = runCatching {
        java.net.Socket().use { s ->
            s.connect(java.net.InetSocketAddress(LOCALHOST, port), 300)
            s.soTimeout = 1_000
            val payload = "host::\u0000".toByteArray()
            val head = java.nio.ByteBuffer.allocate(24 + payload.size).order(java.nio.ByteOrder.LITTLE_ENDIAN)
                .putInt(A_CNXN).putInt(0x01000001).putInt(256 * 1024).putInt(payload.size)
                .putInt(payload.sumOf { it.toInt() and 0xFF }).putInt(A_CNXN.inv()).put(payload)
            s.getOutputStream().apply { write(head.array()); flush() }
            val reply = ByteArray(24)
            java.io.DataInputStream(s.getInputStream()).readFully(reply)
            val b = java.nio.ByteBuffer.wrap(reply).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            b.getInt(0) == A_STLS && b.getInt(20) == A_STLS.inv()
        }
    }.getOrDefault(false)

    /**
     * Finds this phone's own adbd service of [type] by mDNS (other phones on the same Wi-Fi advertise too) and
     * returns its port. Null after [timeoutMs].
     */
    private fun discover(type: String, timeoutMs: Long): Int? = discoverAll(type, timeoutMs, settleMs = 0).firstOrNull()

    /** Every port of this phone's [type] service seen until [settleMs] after the first one (or [timeoutMs] without one), last resolved first. */
    private fun discoverAll(type: String, timeoutMs: Long, settleMs: Long): List<Int> {
        val nsd = context.getSystemService(NsdManager::class.java)
        val own = ownAddresses()
        val found = CountDownLatch(1)
        val ports = java.util.LinkedHashSet<Int>()
        var port: Int? = null
        val resolving = java.util.concurrent.atomic.AtomicBoolean(false)
        val pending = ArrayDeque<NsdServiceInfo>()
        lateinit var resolveNext: () -> Unit
        val resolver = object : NsdManager.ResolveListener {
            override fun onResolveFailed(info: NsdServiceInfo, error: Int) { resolving.set(false); resolveNext() }
            override fun onServiceResolved(info: NsdServiceInfo) {
                @Suppress("DEPRECATION")
                val hosts = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
                if (hosts.any { it in own }) { synchronized(ports) { ports.add(info.port) }; port = info.port; found.countDown() }
                resolving.set(false); resolveNext()
            }
        }
        resolveNext = {
            synchronized(pending) {
                if ((settleMs > 0 || port == null) && !resolving.get()) pending.removeFirstOrNull()?.let {
                    resolving.set(true)
                    @Suppress("DEPRECATION") nsd.resolveService(it, resolver)
                }
            }
        }
        val discovery = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) { found.countDown() }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onServiceFound(info: NsdServiceInfo) { synchronized(pending) { pending.addLast(info) }; resolveNext() }
        }
        nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, discovery)
        try {
            if (found.await(timeoutMs, TimeUnit.MILLISECONDS) && settleMs > 0) Thread.sleep(settleMs)
        } finally { runCatching { nsd.stopServiceDiscovery(discovery) } }
        return synchronized(ports) { ports.toList().asReversed() }
    }

    /**
     * Watches for this phone's pairing service, which exists only while "Pair device with pairing code" is open.
     * Returns the function that stops watching.
     */
    fun watchPairing(onVisible: (Boolean) -> Unit): () -> Unit {
        val nsd = context.getSystemService(NsdManager::class.java)
        val own = ownAddresses()
        val seen = HashSet<String>()
        val queue = ArrayDeque<NsdServiceInfo>()
        var resolving = false
        lateinit var next: () -> Unit
        val resolver = object : NsdManager.ResolveListener {
            override fun onResolveFailed(info: NsdServiceInfo, error: Int) { synchronized(queue) { resolving = false }; next() }
            override fun onServiceResolved(info: NsdServiceInfo) {
                @Suppress("DEPRECATION")
                val hosts = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
                if (hosts.any { it in own || it.isLoopbackAddress }) synchronized(seen) { seen += info.serviceName; onVisible(true) }
                synchronized(queue) { resolving = false }; next()
            }
        }
        next = {
            synchronized(queue) {
                if (!resolving) queue.removeFirstOrNull()?.let { resolving = true; @Suppress("DEPRECATION") nsd.resolveService(it, resolver) }
            }
        }
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceFound(info: NsdServiceInfo) { synchronized(queue) { queue.addLast(info) }; next() }
            override fun onServiceLost(info: NsdServiceInfo) { synchronized(seen) { if (seen.remove(info.serviceName)) onVisible(seen.isNotEmpty()) } }
        }
        nsd.discoverServices(PAIRING, NsdManager.PROTOCOL_DNS_SD, listener)
        return { runCatching { nsd.stopServiceDiscovery(listener) } }
    }

    private fun ownAddresses(): Set<InetAddress> =
        NetworkInterface.getNetworkInterfaces()?.toList().orEmpty().flatMap { it.inetAddresses.toList() }.toSet()

    companion object {
        const val TAG = "iBridge"
        const val LOCALHOST = "127.0.0.1"
        const val PAIRING = "_adb-tls-pairing._tcp"
        const val CONNECT = "_adb-tls-connect._tcp"
        private const val OP_AUTOSTART = 10008
        private const val A_CNXN = 0x4e584e43
        private const val A_STLS = 0x534c5453
    }
}
