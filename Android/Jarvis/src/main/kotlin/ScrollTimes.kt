package local.aurafall.phone

import java.util.Locale

/** How long it takes from a tap until the scroll can be seen, both by this phone's own clock. [now] is in milliseconds. */
class ScrollTimes(private val now: () -> Long) {
    private val tapped = sortedMapOf<Int, Long>()
    private val times = mutableListOf<Long>()
    private var last = 0
    private var taps = 0

    /** A tap, and the number it goes by. */
    @Synchronized fun tap(): Int = (++last).also { tapped[it] = now(); taps++ }

    /** Nothing will come of it. */
    @Synchronized fun failed(id: Int) { tapped -= id; taps-- }

    /** The scroll [id] can be seen, and with it all before. Returns how long it took. */
    @Synchronized fun seen(id: Int): Long? {
        val time = tapped[id]?.let { now() - it }
        tapped.headMap(id + 1).clear()
        return time?.also(times::add)
    }

    /** For the list of what happened lately. Null if nothing was measured. Then it begins anew. */
    @Synchronized fun summary(): String? {
        val sorted = times.sorted()
        val count = taps
        times.clear()
        tapped.clear()
        taps = 0
        if (sorted.isEmpty()) return null
        fun part(share: Double) = String.format(Locale.ROOT, "%.2f s", sorted[((sorted.size - 1) * share + 0.5).toInt()] / 1000.0)
        return "${sorted.size}/$count, ${part(0.5)}, 95 % ${part(0.95)}"
    }
}
