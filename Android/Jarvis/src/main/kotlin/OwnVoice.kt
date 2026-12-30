package local.aurafall.phone

import android.content.Context
import android.util.Log
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.exp

/** What the first layer of [GreetingModel] makes of a moment, and what it was: 0 other speech, 1 hello, 2 goodbye. */
class Example(val hidden: FloatArray, val kind: Int)

/**
 * Fits the last layer of [GreetingModel] to one voice, on this phone. A few examples of a voice alone would make it wake up at anything that voice says. So for the bank,
 * examples of all sorts of voices and sentences that come with the app, it has to go on thinking what it thought before: only what is new about this voice changes it.
 */
object OwnVoice {
    private const val HIDDEN = 48
    private const val KINDS = 3
    private const val STEPS = 400
    private const val RATE = 0.05f
    /** How much the voice counts next to the whole bank, and how much staying as it was. */
    private const val SHARE = 0.25f
    private const val HOLD = 0.002f

    /** The last layer as it comes with the app is [KINDS] rows of [HIDDEN] weights, then [KINDS] offsets. */
    fun fit(before: FloatArray, own: List<Example>, bank: List<Example>): FloatArray {
        require(before.size == HIDDEN * KINDS + KINDS && own.isNotEmpty() && bank.isNotEmpty())
        val scale = FloatArray(HIDDEN) { i -> maxOf(kotlin.math.sqrt(bank.sumOf { (it.hidden[i] * it.hidden[i]).toDouble() } / bank.size).toFloat(), 1e-3f) }
        val weights = before.copyOf()
        val examples = own + bank
        val shares = FloatArray(examples.size) { if (it < own.size) SHARE / own.size else (1 - SHARE) / bank.size }
        val wanted = Array(examples.size) { n -> FloatArray(KINDS).also { if (n < own.size) it[own[n].kind] = 1f else score(before, examples[n].hidden, it) } }
        val gradient = FloatArray(weights.size)
        val speed = FloatArray(weights.size)
        val scores = FloatArray(KINDS)
        repeat(STEPS) {
            gradient.fill(0f)
            for ((n, example) in examples.withIndex()) {
                score(weights, example.hidden, scores)
                for (k in 0 until KINDS) {
                    val off = (scores[k] - wanted[n][k]) * shares[n]
                    for (i in 0 until HIDDEN) gradient[k * HIDDEN + i] += off * example.hidden[i] / scale[i]
                    gradient[HIDDEN * KINDS + k] += off
                }
            }
            for (i in weights.indices) {
                val unit = if (i < HIDDEN * KINDS) scale[i % HIDDEN] else 1f
                speed[i] = 0.9f * speed[i] + gradient[i] + HOLD * (weights[i] - before[i]) * unit
                weights[i] -= RATE * speed[i] / unit
            }
        }
        return weights
    }

    /**
     * New weights from what each recording taught, or null if they aren't better. A recording counts as understood if two moments in a row are sure, as in [GreetingModel].
     * Every fifth is kept aside: how well it does on those shows whether it has understood the voice or only learned the recordings by heart.
     */
    fun teach(before: FloatArray, lessons: List<List<Example>>, bank: List<Example>): FloatArray? {
        val useful = lessons.filter { lesson -> lesson.any { it.kind != 0 } }
        if (useful.size < FEWEST) return null
        val aside = useful.filterIndexed { i, _ -> i % 5 == 2 }
        val trial = fit(before, useful.filterIndexed { i, _ -> i % 5 != 2 }.flatten(), bank)
        val allowed = mistakes(before, bank) + MORE_MISTAKES
        if (understood(trial, aside) < understood(before, aside) || mistakes(trial, bank) > allowed) return null
        val weights = fit(before, useful.flatten(), bank)
        return weights.takeIf { understood(it, useful) >= understood(before, useful) && mistakes(it, bank) <= allowed }
    }
    private const val FEWEST = 10
    private const val MORE_MISTAKES = 0.01

    fun understood(weights: FloatArray, lessons: List<List<Example>>): Int {
        val scores = FloatArray(KINDS)
        return lessons.count { lesson ->
            var row = 0
            lesson.filter { it.kind != 0 }.any { example ->
                score(weights, example.hidden, scores)
                row = if (scores[example.kind] > if (example.kind == 1) GreetingModel.SURE_HELLO else GreetingModel.SURE_BYE) row + 1 else 0
                row >= GreetingModel.IN_A_ROW
            }
        }
    }

    /** How sure [weights] are of each kind. */
    fun score(weights: FloatArray, hidden: FloatArray, into: FloatArray) {
        for (k in 0 until KINDS) {
            var sum = weights[HIDDEN * KINDS + k]
            for (i in 0 until HIDDEN) sum += weights[k * HIDDEN + i] * hidden[i]
            into[k] = sum
        }
        val peak = into.max()
        for (k in into.indices) into[k] = exp(into[k] - peak)
        val total = into.sum()
        for (k in into.indices) into[k] /= total
    }

    /** The share of [examples] of other speech that would pass for a greeting: what must not get worse. */
    fun mistakes(weights: FloatArray, examples: List<Example>): Double {
        val scores = FloatArray(KINDS)
        val others = examples.filter { it.kind == 0 }
        return others.count { score(weights, it.hidden, scores); scores[1] > GreetingModel.SURE_HELLO || scores[2] > GreetingModel.SURE_BYE }.toDouble() / others.size.coerceAtLeast(1)
    }

    /** `bank.bin`: how many, the largest value of each number, then for each example its kind and its numbers as 0 to 255. */
    fun read(bytes: ByteArray): List<Example> {
        val data = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        val count = data.int
        val most = FloatArray(HIDDEN) { data.float }
        return List(count) {
            val kind = data.get().toInt()
            Example(FloatArray(HIDDEN) { i -> (data.get().toInt() and 0xFF) / 255f * most[i] }, kind)
        }
    }

    private fun file(context: Context) = File(context.noBackupFilesDir, "own-voice.bin")
    fun isTaught(context: Context) = file(context).exists()
    fun forget(context: Context) { file(context).delete() }

    fun load(context: Context): FloatArray? = try {
        file(context).takeIf { it.exists() }?.readBytes()?.takeIf { it.size == 4 * (HIDDEN * KINDS + KINDS) + 4 }?.let {
            val data = ByteBuffer.wrap(it).order(ByteOrder.LITTLE_ENDIAN)
            // Another version of the app may see the sound differently, so what was learned with the last one doesn't fit.
            if (data.int == GreetingModel.VERSION) FloatArray(HIDDEN * KINDS + KINDS) { data.float } else null
        }
    } catch (e: IOException) { Log.w("Aurafall", "Can't read the voice", e); null }

    fun save(context: Context, weights: FloatArray) {
        val data = ByteBuffer.allocate(4 * weights.size + 4).order(ByteOrder.LITTLE_ENDIAN).putInt(GreetingModel.VERSION)
        weights.forEach(data::putFloat)
        file(context).writeBytes(data.array())
    }
}
