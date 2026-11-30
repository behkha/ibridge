package app.ibridge.core

import java.io.ByteArrayOutputStream
import java.util.zip.Deflater

/**
 * The packed form of a `DATA` plaintext (PROTOCOL.md 5.1): `0x01 || raw DEFLATE of the JSON`. JSON never starts with 0x01.
 * Only sent where the iPhone asked for it.
 */
object Pack {
    const val DEFLATED: Byte = 0x01
    /** The iPhone refuses a record that unpacks to this or more. */
    const val LIMIT = 1 shl 18

    fun deflate(json: ByteArray): ByteArray {
        val d = Deflater(Deflater.BEST_COMPRESSION, true) // true: raw, what Apple calls zlib
        try {
            d.setInput(json)
            d.finish()
            val out = ByteArrayOutputStream(json.size / 3 + 64)
            out.write(DEFLATED.toInt())
            val buf = ByteArray(16 * 1024)
            while (!d.finished()) out.write(buf, 0, d.deflate(buf))
            return out.toByteArray()
        } finally { d.end() }
    }
}
