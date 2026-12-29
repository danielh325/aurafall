package local.aurafall.phone

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.exp

enum class Greeting { HELLO, BYE }

/** A small classifier on the same sixteen openWakeWord embeddings. The weights include
 * input normalization. Output order is other speech, Hi/Hey Jarvis, Bye Jarvis. */
class GreetingModel(bytes: ByteArray) {
    private val weights = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer()
    private val hidden = FloatArray(48)
    private val scores = FloatArray(3)

    private var hellos = 0
    private var goodbyes = 0

    fun reset() {
        hellos = 0
        goodbyes = 0
    }

    private fun layer(input: FloatArray, output: FloatArray) {
        for (i in output.indices) {
            var sum = 0f
            for (value in input) sum += value * weights.get()
            output[i] = sum
        }
        for (i in output.indices) output[i] += weights.get()
    }

    fun classify(features: FloatArray, jarvis: Float): Greeting? {
        weights.rewind()
        layer(features, hidden)
        for (i in hidden.indices) hidden[i] = hidden[i].coerceAtLeast(0f)
        layer(hidden, scores)
        val peak = scores.max()
        val probabilities = scores.map { exp(it - peak) }
        val total = probabilities.sum()
        val hi = probabilities[1] / total
        val bye = probabilities[2] / total
        // Require two 80 ms decisions and support from the original name detector.
        // A sustained, very clear phrase also counts when it misses the first vowel.
        hellos = if (hi > 0.75f) hellos + 1 else 0
        goodbyes = if (bye > 0.86f) goodbyes + 1 else 0
        return when {
            goodbyes >= 2 && (jarvis > 0.05f || goodbyes >= 4 && bye > 0.9995f) -> Greeting.BYE
            hellos >= 2 && (jarvis > 0.1f || hellos >= 4 && hi > 0.9995f) -> Greeting.HELLO
            else -> null
        }
    }
}
