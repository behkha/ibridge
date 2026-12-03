import app.ibridge.core.Deframer
import app.ibridge.core.Fields
import app.ibridge.core.Framer
import app.ibridge.core.LinkEngine
import app.ibridge.core.P256
import app.ibridge.core.Pack
import app.ibridge.core.Pairing
import app.ibridge.core.Peer
import app.ibridge.core.PeerStore
import app.ibridge.core.ProtocolException
import app.ibridge.core.Ring
import app.ibridge.core.SoftwareKey
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.File
import java.util.Base64
import kotlin.system.exitProcess

/** Android side of the interop check. Chunks travel as u16 length + bytes on stdin/stdout, at a 23-byte MTU. */
fun main(args: Array<String>) {
    val windowFile = File(args[0])
    val identity = SoftwareKey()
    val peers = object : PeerStore {
        override var peer: Peer? = null
        override fun save(peer: Peer) { this.peer = peer; System.err.println("ANDROID paired with ${peer.name}") }
    }
    Pairing.open()
    val w = Pairing.current()!!
    val b64 = Base64.getUrlEncoder().withoutPadding()
    val uri = "ibridge://pair?v=1&k=${b64.encodeToString(P256.compressed(identity.publicKey))}&t=${b64.encodeToString(w.token)}&n=Pixel%208a"
    windowFile.writeText(JSONObject().put("uri", uri).put("code", w.code).toString())

    val input = DataInputStream(System.`in`.buffered())
    val output = DataOutputStream(System.out.buffered())
    val framer = Framer()
    val deframer = Deframer()
    fun send(packet: ByteArray) {
        framer.split(packet, 20).forEach { output.writeShort(it.size); output.write(it) }
        output.flush()
    }
    lateinit var engine: LinkEngine
    // `ring` (PROTOCOL.md 6) through the app's own state machine; the sound is a log line here.
    val ring = Ring(object : Ring.Sound {
        override fun start() = true.also { System.err.println("ANDROID sound on") }
        override fun stop() = System.err.println("ANDROID sound off")
    }) { on -> engine.sendMessage(JSONObject().put("t", "ringing").put("on", on)) }
    // `bench` (PROTOCOL.md 6): n AUDIO records of stream 0 out, then count the iPhone's n back and answer bench.done.
    var benchExpect = 0
    var benchGot = 0
    engine = LinkEngine("Pixel 8a", identity, peers, { System.err.println("ANDROID $it") }, ::send,
        onLive = { System.err.println("ANDROID live") },
        onMessage = { m ->
            when (m.optString("t")) {
                "hello" -> engine.sendMessage(JSONObject().put("t", "status").put("battery", 82).put("name", "Pixel 8a")
                    .put("storage", Fields.storage(41_000_000_000, 256_000_000_000)).put("net", "wifi").put("dnd", true))
                "ring" -> ring.ask(m.optBoolean("on"), busy = false)
                "ping" -> engine.sendMessage(JSONObject().put("t", "pong").put("ts", 1))
                "sync" -> if (m.optString("kind") == "contacts") {
                    // The contacts app's raw start dates and a note too long, through the app's own Fields.
                    val raw = listOf("1990-05-12" to "birthday", "--03-04" to "anniversary", "19851224" to "other",
                        "1604-07-01" to "birthday", "2001-02-03T00:00:00Z" to "other", "12/24/1985" to "other", "1990-13-01" to "other", "1990-02-29" to "other", "--04-31" to "other")
                    val dates = raw.mapNotNull { (d, kind) -> Fields.date(d)?.let { Fields.dateEntry(it, kind, if (kind == "other") " Name day " else null) } }
                    val item = JSONObject().put("id", "7").put("name", "Sara").put("phones", listOf(JSONObject().put("n", "+98912").put("label", "Mobile")))
                        .put("dates", dates).put("note", Fields.note("یادداشت 😀 ".repeat(250)))
                    engine.sendMessage(JSONObject().put("t", "page").put("kind", "contacts").put("more", false).put("cursor", "v2:7").put("left", 0).put("items", listOf(item)))
                } else {
                    val page = JSONObject().put("t", "page").put("kind", "sms").put("more", false).put("cursor", "9|0")
                        .put("items", List(40) { JSONObject().put("id", "$it").put("addr", "+98912").put("body", "سلام $it \u0001\"\\ 😀 ".repeat(30)).put("ts", 1) })
                    if (m.optBoolean("z")) send(engine.sealData(Pack.deflate(page.toString().toByteArray()))!!) else engine.sendMessage(page)
                }
                "bench" -> {
                    benchExpect = m.optInt("n"); benchGot = 0
                    repeat(benchExpect) { i ->
                        val plain = ByteArray(3 + m.optInt("size", 60)).also { it[1] = (i shr 8).toByte(); it[2] = i.toByte() }
                        // Skip every third counter: the receiver must accept any counter above the last (PROTOCOL.md 5.1).
                        if (i % 3 == 2) engine.sealAudio(plain)
                        send(engine.sealAudio(plain)!!)
                    }
                }
            }
        },
        onAudio = { plain ->
            if (plain[0].toInt() == 0 && benchExpect > 0 && ++benchGot == benchExpect) {
                engine.sendMessage(JSONObject().put("t", "bench.done").put("n", benchGot).put("ms", 0))
                benchExpect = 0
            }
        })
    try {
        while (true) {
            val n = input.readUnsignedShort()
            val chunk = ByteArray(n).also { input.readFully(it) }
            deframer.feed(chunk)?.let { engine.onPacket(it) }
        }
    } catch (e: EOFException) {
        engine.close()
        if (peers.peer != null) exitProcess(0)
        // Not paired: the attempt must have replaced the code (PROTOCOL.md 4.3).
        val replaced = Pairing.current()?.code != w.code || Pairing.locked
        System.err.println("ANDROID hung up unpaired, code replaced: $replaced")
        exitProcess(if (replaced) 3 else 4)
    } catch (e: ProtocolException) {
        System.err.println("ANDROID ERROR ${e.error} ${e.message}")
        send(LinkEngine.error(e.error, e.message ?: ""))
        exitProcess(3)
    }
}
