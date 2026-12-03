package app.ibridge.core

import org.json.JSONObject

/** Field values PROTOCOL.md 6 fixes, kept free of Android so tools/interop runs them as they are. */
object Fields {
    /** `contacts` item `note`: at most this many UTF-16 units. */
    const val NOTE_MAX = 2000

    private val ISO = Regex("""^(\d{4})-(\d{1,2})-(\d{1,2})(?:[T ].*)?$""")
    private val COMPACT = Regex("""^(\d{4})(\d{2})(\d{2})$""")
    private val NO_YEAR = Regex("""^--(\d{1,2})-(\d{1,2})$""")

    /**
     * A contact event's free-text start date as `YYYY-MM-DD` or `--MM-DD`, or null when it is neither shape.
     * Contacts apps write `1990-05-12`, `--05-12` (no year), `19900512` or an ISO date-time; year 1604 is Apple's "no year".
     */
    fun date(raw: String?): String? {
        val s = raw?.trim().orEmpty()
        val (y, m, d) = ISO.matchEntire(s)?.destructured?.let { (y, m, d) -> Triple(y, m, d) }
            ?: COMPACT.matchEntire(s)?.destructured?.let { (y, m, d) -> Triple(y, m, d) }
            ?: NO_YEAR.matchEntire(s)?.destructured?.let { (m, d) -> Triple("", m, d) }
            ?: return null
        val month = m.toInt()
        val day = d.toInt()
        if (month !in 1..12 || day < 1 || day > daysIn(month, y.toIntOrNull())) return null
        val md = String.format(java.util.Locale.ROOT, "%02d-%02d", month, day) // never Persian digits
        return if (y.isEmpty() || y == "1604" || y == "0000") "--$md" else "$y-$md"
    }

    /** February has 29 days without a year (a leap-day birthday). */
    private fun daysIn(month: Int, year: Int?): Int = when (month) {
        2 -> if (year == null || year == 1604 || year == 0 || (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0))) 29 else 28
        4, 6, 9, 11 -> 30
        else -> 31
    }

    /** One `dates` entry; `kind` is `birthday`, `anniversary` or `other`. */
    fun dateEntry(d: String, kind: String, label: String?): JSONObject =
        JSONObject().put("d", d).put("kind", kind).putOpt("label", label?.trim()?.takeIf { it.isNotEmpty() })

    /** A note cut to [NOTE_MAX], never through a surrogate pair; null when blank. */
    fun note(raw: String?): String? {
        val s = raw?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        if (s.length <= NOTE_MAX) return s
        val end = if (Character.isHighSurrogate(s[NOTE_MAX - 1])) NOTE_MAX - 1 else NOTE_MAX
        return s.substring(0, end)
    }

    fun storage(free: Long, total: Long): JSONObject = JSONObject().put("free", free).put("total", total)

    /** `status.net`. */
    val NETS = setOf("wifi", "cell", "none")
}
