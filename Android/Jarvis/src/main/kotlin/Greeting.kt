package local.aurafall.phone

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.exp

enum class Greeting { HELLO, BYE }

/** What one small classifier makes of sixteen openWakeWord embeddings, which cover about two seconds: one hidden layer, then a score for other speech, Hi/Hey/Hello
 * Jarvis and Bye/Goodbye Jarvis. The weights include input normalization. */
class GreetingLayers(bytes: ByteArray) {
    private val all = FloatArray(bytes.size / 4).also { ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer().get(it) }
    private val inputs = (all.size - 3 * WIDTH - 3) / WIDTH - 1
    private val last = all.copyOfRange(all.size - 3 * WIDTH - 3, all.size)

    private fun hidden(features: FloatArray, into: FloatArray) {
        for (i in into.indices) {
            var sum = all[inputs * WIDTH + i]
            val row = i * inputs
            for (k in 0 until inputs) sum += features[k] * all[row + k]
            into[i] = sum.coerceAtLeast(0f)
        }
    }

    /** How likely it is each of the three, into [scores]. [hidden] is only room to count in. */
    fun score(features: FloatArray, hidden: FloatArray, scores: FloatArray) {
        hidden(features, hidden)
        for (c in 0..2) {
            var sum = last[3 * WIDTH + c]
            for (i in 0 until WIDTH) sum += hidden[i] * last[c * WIDTH + i]
            scores[c] = sum
        }
        val peak = scores.max()
        var total = 0f
        for (c in 0..2) { scores[c] = exp(scores[c] - peak); total += scores[c] }
        for (c in 0..2) scores[c] /= total
    }

    companion object { const val WIDTH = 48 }
}

/**
 * Two classifiers listen, and either is enough. The [first] knows the greeting said in one go, together with openWakeWord's own model of the name. The [second] has learned
 * from many more voices and accents, with pauses between the words and through a pocket, and settles which greeting it was.
 */
class GreetingModel(first: ByteArray, second: ByteArray) {
    private val first = GreetingLayers(first)
    private val second = GreetingLayers(second)
    private val hidden = FloatArray(GreetingLayers.WIDTH)
    private val scores = FloatArray(3)

    private var hellos = 0
    private var goodbyes = 0
    private var firstHellos = 0
    private var firstGoodbyes = 0

    fun reset() {
        hellos = 0
        goodbyes = 0
        firstHellos = 0
        firstGoodbyes = 0
    }

    /** [name] is how sure openWakeWord's model is that this was "Hey Jarvis". */
    fun classify(features: FloatArray, name: Float): Greeting? {
        first.score(features, hidden, scores)
        val (_, firstHi, firstBye) = scores
        second.score(features, hidden, scores)
        val (_, hi, bye) = scores
        // Two looks in a row, 80 ms apart: a single one is often a slip.
        hellos = if (hi > SURE_HELLO) hellos + 1 else 0
        goodbyes = if (bye > SURE_BYE) goodbyes + 1 else 0
        firstHellos = if (firstHi > 0.75f) firstHellos + 1 else 0
        firstGoodbyes = if (firstBye > 0.86f) firstGoodbyes + 1 else 0
        // Needs support from the name, or a sustained, very clear phrase, which also counts when it misses the first vowel.
        val isFirstBye = firstGoodbyes >= 2 && (name > 0.05f || firstGoodbyes >= 4 && firstBye > 0.9995f) && bye >= hi
        val isFirstHello = firstHellos >= 2 && (name > 0.1f || firstHellos >= 4 && firstHi > 0.9995f) && hi >= bye
        return if (goodbyes >= IN_A_ROW || isFirstBye) Greeting.BYE else if (hellos >= IN_A_ROW || isFirstHello) Greeting.HELLO else null
    }

    companion object {
        const val SURE_HELLO = 0.95f
        const val SURE_BYE = 0.85f
        const val IN_A_ROW = 2
    }
}
