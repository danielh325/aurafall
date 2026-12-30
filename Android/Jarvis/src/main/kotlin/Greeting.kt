package local.aurafall.phone

import java.nio.ByteBuffer
import java.nio.ByteOrder

enum class Greeting { HELLO, BYE }

/** What one small classifier makes of sixteen openWakeWord embeddings, which cover about two seconds: one hidden layer, then a score for other speech, Hi/Hey/Hello
 * Jarvis and Bye/Goodbye Jarvis. The weights include input normalization. */
class GreetingLayers(bytes: ByteArray) {
    private val all = FloatArray(bytes.size / 4).also { ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(it) }
    private val inputs = (all.size - 3 * WIDTH - 3) / WIDTH - 1
    val last: FloatArray = all.copyOfRange(all.size - 3 * WIDTH - 3, all.size)

    fun hidden(features: FloatArray, into: FloatArray = FloatArray(WIDTH)): FloatArray {
        for (i in into.indices) {
            var sum = all[inputs * WIDTH + i]
            val row = i * inputs
            for (k in 0 until inputs) sum += features[k] * all[row + k]
            into[i] = sum.coerceAtLeast(0f)
        }
        return into
    }
    companion object { const val WIDTH = 48 }
}

/**
 * Two classifiers listen, and either is enough. The [first] knows the greeting said in one go, together with openWakeWord's own model of the name. The [second] has learned
 * from many more voices and accents, with pauses between the words and through a pocket, and settles which greeting it was. [own] replaces its last layer once the user
 * has taught it their voice, see [OwnVoice].
 */
class GreetingModel(first: ByteArray, second: ByteArray, own: FloatArray? = null) {
    private val first = GreetingLayers(first)
    private val second = GreetingLayers(second)
    /** The last layer as it came with the app. */
    val last get() = second.last
    private val used = own ?: last
    private val hidden = FloatArray(GreetingLayers.WIDTH)
    private val scores = FloatArray(3)

    private var hellos = 0
    private var goodbyes = 0
    private var firstHellos = 0
    private var firstGoodbyes = 0
    private var best: Pair<Greeting, Float>? = null
    private var isFound = false
    /** Looks since it came closest. */
    private var sinceBest = 0

    /** The closest it came to a greeting since [reset], if it wasn't one. Less than half as sure isn't worth telling. */
    val nearly get() = best?.takeIf { !isFound && it.second >= NEARLY }
    /** Once: something that it isn't sure of, when a moment later it still isn't and won't be any more. The Mac can listen to it again. "Hi" and "bye" are easily mixed up then. */
    fun takeMaybe(): Pair<Greeting, Float>? = nearly?.takeIf { sinceBest >= SETTLED }?.also { best = null }
    /** The last look found it for the first time since [reset]. */
    var isNew = false; private set
    /** How sure it was of the last one. */
    var sureness = 0f; private set

    fun reset() {
        hellos = 0
        goodbyes = 0
        firstHellos = 0
        firstGoodbyes = 0
        best = null
        isFound = false
        sinceBest = 0
    }

    fun hidden(features: FloatArray): FloatArray = second.hidden(features)

    /** [name] is how sure openWakeWord's model is that this was "Hey Jarvis". */
    fun classify(features: FloatArray, name: Float): Greeting? {
        OwnVoice.score(first.last, first.hidden(features, hidden), scores)
        val (_, firstHi, firstBye) = scores
        OwnVoice.score(used, second.hidden(features, hidden), scores)
        val (_, hi, bye) = scores
        sinceBest++
        if (maxOf(hi, bye) > (best?.second ?: 0f)) { sinceBest = 0; best = if (hi > bye) Greeting.HELLO to hi else Greeting.BYE to bye }
        // Two looks in a row, 80 ms apart: a single one is often a slip.
        hellos = if (hi > SURE_HELLO) hellos + 1 else 0
        goodbyes = if (bye > SURE_BYE) goodbyes + 1 else 0
        firstHellos = if (firstHi > 0.75f) firstHellos + 1 else 0
        firstGoodbyes = if (firstBye > 0.86f) firstGoodbyes + 1 else 0
        // Needs support from the name, or a sustained, very clear phrase, which also counts when it misses the first vowel.
        val isFirstBye = firstGoodbyes >= 2 && (name > 0.05f || firstGoodbyes >= 4 && firstBye > 0.9995f) && bye >= hi
        val isFirstHello = firstHellos >= 2 && (name > 0.1f || firstHellos >= 4 && firstHi > 0.9995f) && hi >= bye
        val found = if (goodbyes >= IN_A_ROW || isFirstBye) Greeting.BYE else if (hellos >= IN_A_ROW || isFirstHello) Greeting.HELLO else return null
        isNew = !isFound
        isFound = true
        sureness = if (found == Greeting.HELLO) maxOf(hi, firstHi) else maxOf(bye, firstBye)
        return found
    }

    companion object {
        /** Changes with the weights. */
        const val VERSION = 2
        const val SURE_HELLO = 0.95f
        const val SURE_BYE = 0.85f
        const val IN_A_ROW = 2
        private const val NEARLY = 0.4f
        /** A third of a second: the name ends in the look that is the surest, and nobody should have to wait for long. */
        private const val SETTLED = 4
    }
}
