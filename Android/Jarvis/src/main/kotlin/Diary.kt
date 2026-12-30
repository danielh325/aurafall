package local.aurafall.phone

import android.content.Context
import android.util.Log
import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.concurrent.Executors

/** The last things that happened to "Hey Jarvis" on this phone: when, what and how sure. Never a sound or a word that was said, and it stays on the phone. */
class Diary(private val file: File, private val now: () -> Long = System::currentTimeMillis) {
    constructor(context: Context) : this(File(context.noBackupFilesDir, "diary.txt"))

    enum class Kind(val text: Int) {
        ON(R.string.diary_on), OFF(R.string.diary_off), HEARD(R.string.diary_heard), NEARLY(R.string.diary_nearly), MAC(R.string.diary_mac), SENT(R.string.diary_sent),
        BLOCKED(R.string.diary_blocked), FREE(R.string.diary_free), BUSY(R.string.diary_busy), OVER(R.string.diary_over), NOT_OVER(R.string.diary_not_over),
        SCROLL(R.string.diary_scroll), CHECKED(R.string.diary_checked), TRAINED(R.string.diary_trained)
    }
    class Entry(val at: Long, val kind: Kind, val detail: String)

    private val writer = Executors.newSingleThreadExecutor { Thread(it, "diary").apply { isDaemon = true } }
    private val entries = ArrayDeque<Entry>()
    private var isListening = false

    init {
        try {
            if (file.exists()) file.readLines().forEach { line -> read(line)?.let(entries::add) }
        } catch (e: IOException) { Log.w("Aurafall", "No diary", e) }
    }

    /** Newest first. */
    @get:Synchronized val all: List<Entry> get() = entries.reversed()

    @Synchronized fun note(kind: Kind, detail: String = "") {
        // The same trouble again and again is one entry.
        if (kind in setOf(Kind.BUSY, Kind.BLOCKED) && entries.lastOrNull()?.kind == kind) return
        entries.add(Entry(now(), kind, detail.replace('\t', ' ').replace('\n', ' ')))
        while (entries.size > MOST) entries.removeFirst()
        val text = entries.joinToString("\n") { "${it.at}\t${it.kind.name}\t${it.detail}" }
        writer.execute { try { file.writeText(text) } catch (e: IOException) { Log.w("Aurafall", "The diary can't be kept", e) } }
    }

    /** It stops for a moment whenever the phone speaks. Only longer breaks tell anything, so the caller leaves those out. */
    fun listens(on: Boolean) {
        if (on == isListening) return
        isListening = on
        note(if (on) Kind.ON else Kind.OFF)
    }

    fun clear() { synchronized(this) { entries.clear() }; writer.execute { file.delete() } }

    /** To send to somebody who can make sense of it. */
    fun text(about: String, word: (Kind) -> String): String = (listOf(about) + all.map { line(it, word(it.kind)) }).joinToString("\n")

    companion object {
        const val MOST = 200
        private val clock = DateTimeFormatter.ofPattern("MM-dd HH:mm:ss")
        fun line(entry: Entry, word: String) = clock.format(Instant.ofEpochMilli(entry.at).atZone(ZoneId.systemDefault())) + "  " + word + if (entry.detail.isEmpty()) "" else " (${entry.detail})"
        private fun read(line: String): Entry? {
            val (at, kind, detail) = line.split('\t').takeIf { it.size == 3 } ?: return null
            return Entry(at.toLongOrNull() ?: return null, Kind.entries.firstOrNull { it.name == kind } ?: return null, detail)
        }
    }
}
