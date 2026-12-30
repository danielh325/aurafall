package local.aurafall.phone

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtException
import ai.onnxruntime.OrtSession
import android.content.Context
import android.util.Log
import java.io.IOException
import java.nio.FloatBuffer
import java.util.Random

/** The last few seconds of sound, so that what was said before it was noticed isn't lost. */
class Lately(private val size: Int) {
    private val ring = ShortArray(size)
    private var written = 0L
    val count get() = minOf(written, size.toLong()).toInt()

    fun add(samples: ShortArray, count: Int = samples.size) { for (i in 0 until count) ring[(written++ % size).toInt()] = samples[i] }
    fun clear() { written = 0 }

    /** The last [wanted] samples, or as many as there are. */
    fun last(wanted: Int = size): ShortArray {
        val n = minOf(wanted, count)
        return ShortArray(n) { ring[((written - n + it) % size).toInt()] }
    }
}

/** Tells sound worth listening to from a quiet room, which costs next to nothing. Most of the day is quiet, and that is what makes listening all day affordable. */
class Stir {
    var background = 0.0; private set
    private var left = 0

    /** Takes the loudness of the next [WakeWord.STEP_MS]. True while something is going on, and a little longer. */
    fun hear(loudness: Double): Boolean {
        background = when {
            background == 0.0 -> loudness
            loudness < background -> background * 0.7 + loudness * 0.3
            else -> background * 1.02
        }.coerceAtLeast(QUIETEST)
        if (loudness > background * ABOVE) left = GOES_ON
        return left-- > 0
    }

    private companion object {
        const val QUIETEST = 15.0
        const val ABOVE = 1.6
        const val GOES_ON = 12   // about a second: the pause in "Hi … Jarvis", and time for the model to see the end of it
    }
}

/**
 * Notices "Hey Jarvis" (and "Hi", "Hello") on this phone. Nothing it hears is kept or leaves the phone unless it does.
 * openWakeWord's models: sound becomes a spectrum, and that becomes [FEATURES] numbers every 80 ms. From the last 16 of those [GreetingModel] says how sure it is.
 */
class WakeWord private constructor(private val env: OrtEnvironment, private val spectrum: OrtSession, private val features: OrtSession, private val name: OrtSession, private val greetings: GreetingModel) : AutoCloseable {
    private val lately = Lately(LOOK_BACK * STEP + OVERLAP)
    private val stir = Stir()
    private var wasStirring = false
    private var bands = FloatArray(0)   // 32 for each 10 ms
    private var seen = FloatArray(0)
    val background get() = stir.background
    /** Takes the next [STEP] samples. */
    fun hear(samples: ShortArray): Greeting? {
        lately.add(samples)
        val isStirring = stir.hear(loudness(samples, samples.size))
        if (!isStirring) {
            if (wasStirring && !isLearning) greetings.nearly?.let { (greeting, sure) -> onNear(greeting, sure) }
            wasStirring = false
            return null
        }
        if (wasStirring) return step(lately.last(STEP + OVERLAP))?.also(::tell)
        wasStirring = true
        greetings.reset()
        // Catches up on what it skipped. Only the last few looks can have more than quiet in them, and the others would take a slow phone up to a second.
        val all = lately.last()
        bands = FloatArray(0)
        seen = FloatArray(0)
        val steps = (all.size - OVERLAP) / STEP
        if (steps < LOOK_BACK) for (i in 0 until LOOKS) seen += quiet   // it has only just begun to listen
        else for (i in 0 until LOOKS - CATCH_UP) seen += quiet
        var found: Greeting? = null
        for (i in steps - 1 downTo 0) {
            val end = all.size - i * STEP
            found = step(all.copyOfRange(end - STEP - OVERLAP, end), looks = i < CATCH_UP) ?: found
        }
        return found?.also(::tell)
    }

    /** Once: what it doesn't take for a greeting by itself, and how sure it was. */
    fun takeMaybe(): Pair<Greeting, Float>? = greetings.takeMaybe()?.also { (greeting, sure) -> onNear(greeting, sure) }

    private var isLearning = false   // then nothing is said to it
    private fun tell(greeting: Greeting) { if (greetings.isNew && !isLearning) onHeard(greeting, greetings.sureness) }

    /** What a recording of somebody saying [kind] teaches: the moments right after it, and as a counterexample those when only its first word was said. */
    fun learn(sound: ShortArray, kind: Greeting): List<Example> {
        reset()
        isLearning = true
        val levels = (0..sound.size - FRAME_SAMPLES step FRAME_SAMPLES).map { loudness(sound.copyOfRange(it, it + FRAME_SAMPLES), FRAME_SAMPLES) }
        val loud = (levels.maxOrNull() ?: return emptyList()) * 0.12
        val end = (levels.indexOfLast { it > loud } + 1) * FRAME_MS
        val found = mutableListOf<Example>()
        for (i in 0..sound.size - STEP step STEP) {
            taught = null
            hear(sound.copyOfRange(i, i + STEP))
            val hidden = taught ?: continue
            val since = (i + STEP) * 1_000 / SAMPLE_RATE - end
            if (since in 0..300) found += Example(hidden, if (kind == Greeting.HELLO) 1 else 2) else if (since < -450) found += Example(hidden, 0)
        }
        reset()
        isLearning = false
        return found
    }
    private var taught: FloatArray? = null
    /** The last layer as it came with the app, to fit to a voice. */
    val untaught get() = greetings.last

    /** What a look at a quiet room gives. */
    private val quiet: FloatArray by lazy {
        val random = Random(1)
        val sound = FloatArray((FRAMES + 3) * SAMPLE_RATE / 100) { (random.nextGaussian() * 26).toFloat() }
        run(features, bands(sound).lastOnes(FRAMES * BANDS), longArrayOf(1, FRAMES.toLong(), BANDS.toLong(), 1))
    }

    private fun bands(sound: FloatArray): FloatArray = run(spectrum, sound, longArrayOf(1, sound.size.toLong())).also { for (i in it.indices) it[i] = it[i] / 10 + 2 }

    fun reset() {
        lately.clear()
        // A voice can begin immediately after a reply. Supply the missing quiet history
        // so the first syllable is present in the very first embedding.
        lately.add(ShortArray(LOOK_BACK * STEP + OVERLAP))
        wasStirring = false
    }

    private fun step(samples: ShortArray, looks: Boolean = true): Greeting? {
        if (samples.size < STEP + OVERLAP) return null
        bands = (bands + bands(FloatArray(samples.size) { samples[it].toFloat() })).lastOnes(FRAMES * BANDS)
        if (!looks || bands.size < FRAMES * BANDS) return null
        seen = (seen + run(features, bands, longArrayOf(1, FRAMES.toLong(), BANDS.toLong(), 1))).lastOnes(LOOKS * FEATURES)
        if (seen.size != LOOKS * FEATURES) return null
        taught = greetings.hidden(seen)
        return greetings.classify(seen, run(name, seen, longArrayOf(1, LOOKS.toLong(), FEATURES.toLong()))[0])
    }

    private fun FloatArray.lastOnes(count: Int) = if (size <= count) this else copyOfRange(size - count, size)

    private fun run(model: OrtSession, input: FloatArray, shape: LongArray): FloatArray = OnnxTensor.createTensor(env, FloatBuffer.wrap(input), shape).use { tensor ->
        model.run(mapOf(model.inputNames.first() to tensor)).use { out -> (out[0] as OnnxTensor).floatBuffer.let { all -> FloatArray(all.remaining()).also(all::get) } }
    }

    override fun close() = listOf(spectrum, features, name).forEach(OrtSession::close)

    companion object {
        /** For the diary: something that was nearly the name, and the name, with how sure it was. */
        @Volatile var onNear: (Greeting, Float) -> Unit = { _, _ -> }
        @Volatile var onHeard: (Greeting, Float) -> Unit = { _, _ -> }
        const val STEP = 1_280
        const val STEP_MS = STEP * 1_000 / SAMPLE_RATE
        private const val OVERLAP = 480
        private const val FRAMES = 76
        private const val BANDS = 32
        private const val LOOKS = 16
        private const val FEATURES = 96
        private const val CATCH_UP = 4
        private const val LOOK_BACK = 14   // steps: a look takes 10, and there are [CATCH_UP] of them

        /** Null if this phone can't run it. */
        fun load(context: Context): WakeWord? = try {
            val env = OrtEnvironment.getEnvironment()
            val options = OrtSession.SessionOptions().apply { setIntraOpNumThreads(1); setInterOpNumThreads(1) }
            val (spectrum, features, name) = listOf("melspectrogram", "embedding_model", "hey_jarvis").map { file ->
                env.createSession(context.assets.open("wake/$file.onnx").use { it.readBytes() }, options)
            }
            val (first, second) = listOf("greetings.bin", "greetings-2.bin").map { file -> context.assets.open(file).use { it.readBytes() } }
            val greetings = GreetingModel(first, second, OwnVoice.load(context))
            WakeWord(env, spectrum, features, name, greetings).also { it.quiet }
        } catch (e: OrtException) { cannot(e) } catch (e: IOException) { cannot(e) } catch (e: LinkageError) { cannot(e) }

        private fun cannot(e: Throwable): WakeWord? {
            Log.w("Aurafall", "Can't listen for the name", e)
            return null
        }
    }
}
