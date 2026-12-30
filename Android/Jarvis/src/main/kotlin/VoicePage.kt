package local.aurafall.phone

import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import java.io.IOException
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull

/** What the page of the training shows. */
private sealed interface Reading {
    data object Before : Reading
    data object Waits : Reading
    data object Saves : Reading
    /** [why]: what was wrong with it the last time. */
    data class Sentence(val text: String, val number: Int, val count: Int, val isTest: Boolean, val why: Int? = null) : Reading
    /** The voice is saved, and only the test is left. */
    data object Learned : Reading
    data class Over(val known: Int, val knownBefore: Int, val tests: Int) : Reading
    data class Failed(val why: String) : Reading
}

/** Reads sentences aloud so that the Mac knows this voice through this phone: twelve or more to learn from, then four to see whether it did. They go to the Mac and nowhere else. */
@Composable
fun VoicePage(phone: Phone, onBack: () -> Unit) {
    var now by remember { mutableStateOf<Reading>(Reading.Before) }
    var round by remember { mutableIntStateOf(0) }
    var level by remember { mutableDoubleStateOf(0.0) }
    var state by remember { mutableStateOf<VoiceState?>(null) }
    var mandarin by remember { mutableStateOf(false) }
    var asked by remember { mutableStateOf(false) }   // the user has said whether they speak it
    var trouble by remember { mutableStateOf<String?>(null) }
    val context = LocalContext.current
    val view = LocalView.current
    var isSaved by remember { mutableStateOf(false) }
    var leaves by remember { mutableStateOf(false) }
    // Whoever leaves in the middle should know what has become of it.
    val back = { if (now is Reading.Sentence || now is Reading.Waits || now is Reading.Saves || now is Reading.Learned) leaves = true else onBack() }
    BackHandler(onBack = back)
    if (leaves) AlertDialog({ leaves = false }, title = { Text(stringResource(if (isSaved) R.string.voice_leave_saved else R.string.voice_leave)) },
        text = { Text(stringResource(if (isSaved) R.string.voice_leave_saved_text else R.string.voice_leave_text)) },
        confirmButton = { TextButton({ leaves = false }) { Text(stringResource(R.string.voice_go_on)) } }, dismissButton = { TextButton(onBack) { Text(stringResource(R.string.voice_leave_now)) } })
    DisposableEffect(Unit) {
        phone.teach(true)
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = false; phone.teach(false) }
    }
    fun why(e: Exception): String = when (e) {
        is Refused -> if (e.status == 404) context.words(R.string.voice_old_mac) else e.message.orEmpty()
        is NotReady -> e.why ?: context.words(R.string.mac_not_open, BuildConfig.NAME)
        is SoundBusy -> context.words(R.string.sound_busy)
        else -> context.words(R.string.status_no_connection)
    }
    LaunchedEffect(Unit) {
        // The phone may just be finding its way back to the Mac, so one question isn't enough, and a lost one mustn't be waited for.
        while (state == null) {
            try {
                state = withTimeoutOrNull(ANSWERS_MS) { phone.voiceState() }?.also { if (!asked) mandarin = it.mandarin; if (!it.isReady) now = Reading.Failed(context.words(R.string.voice_mac_first)) }
                if (state == null) trouble = context.words(R.string.status_no_connection)
            } catch (e: IOException) { trouble = why(e) } catch (e: Refused) { now = Reading.Failed(why(e)); return@LaunchedEffect }
            if (state == null) delay(ASKS_AGAIN_MS)
        }
    }
    val title = stringResource(R.string.owner_title)
    LaunchedEffect(round) {
        if (round == 0) return@LaunchedEffect
        // Whoever teaches it a voice is its user from then on.
        Owner.check(context, title)?.let { now = if (it.isEmpty()) Reading.Before else Reading.Failed(it); return@LaunchedEffect }
        now = Reading.Waits
        isSaved = false
        try {
            val all = phone.beginVoice(mandarin) ?: run { now = Reading.Failed(context.words(R.string.voice_mac_first)); return@LaunchedEffect }
            suspend fun read(n: Int): ReadAloud {
                val isTest = n >= all.lessons
                val shown = Reading.Sentence(all.sentences[n], if (isTest) n - all.lessons + 1 else n + 1, if (isTest) all.sentences.size - all.lessons else all.lessons, isTest)
                var trouble: Int? = null
                var silent = 0
                while (true) {
                    now = shown.copy(why = trouble)
                    delay(350)   // the voice of the sentence before is still in the room
                    val sound = phone.sentence { level = it }
                    level = 0.0
                    if (leaves) continue   // they are reading the question instead
                    if (sound == null) {
                        if (++silent == SILENT) throw NotReady(context.words(R.string.heard_nothing))
                        trouble = R.string.voice_quiet
                        continue
                    }
                    val result = phone.readAloud(all.id, n, sound)
                    trouble = when (result.why) { null -> return result; "words" -> R.string.voice_words; else -> R.string.voice_quiet }
                }
            }
            for (n in 0 until all.lessons) read(n)
            while (true) {
                now = Reading.Saves
                val learned = phone.learnVoice(all.id)
                if (learned.isDifferent) { now = Reading.Failed(context.words(R.string.voice_different)); return@LaunchedEffect }
                if (learned.again.isEmpty()) break
                learned.again.forEach { read(it) }
            }
            phone.training.learned()
            isSaved = true
            now = Reading.Learned
            delay(LEARNED_MS)
            val tests = (all.lessons until all.sentences.size).map { read(it) }
            phone.training.tested(tests.count { it.now }, tests.size)
            now = Reading.Over(tests.count { it.now }, tests.count { it.before }, tests.size)
            phone.diary.note(Diary.Kind.TRAINED, "${tests.count { it.now }}/${tests.size}, before ${tests.count { it.before }}/${tests.size}")
        } catch (e: IOException) { now = Reading.Failed(why(e)) } catch (e: Refused) { now = Reading.Failed(why(e)) } catch (e: SoundBusy) { now = Reading.Failed(why(e)) }
        level = 0.0
    }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(back) { Icon(painterResource(R.drawable.ic_back), stringResource(R.string.back)) }
            Text(stringResource(R.string.voice_title), Modifier.padding(start = 8.dp).semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(vertical = 24.dp), Arrangement.spacedBy(20.dp), Alignment.CenterHorizontally) {
            val told = Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite }
            when (val shown = now) {
                Reading.Before -> {
                    Text(stringResource(R.string.voice_text), Modifier.fillMaxWidth(), style = MaterialTheme.typography.bodyLarge)
                    if (state?.isUsed == false) Text(stringResource(R.string.voice_unused), Modifier.fillMaxWidth(), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(Modifier.fillMaxWidth().toggleable(mandarin, role = Role.Switch) { mandarin = it; asked = true }.heightIn(min = 60.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(R.string.voice_mandarin), Modifier.weight(1f).padding(end = 12.dp), style = MaterialTheme.typography.bodyLarge)
                        Switch(mandarin, null)
                    }
                    if (state == null) Row(told, Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                        CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                        Text(trouble ?: stringResource(R.string.status_looking), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    Button({ round++ }, enabled = state != null) { Text(stringResource(R.string.voice_begin)) }
                }
                Reading.Waits -> CircularProgressIndicator()
                Reading.Saves -> {
                    CircularProgressIndicator()
                    Text(stringResource(R.string.voice_saving), told, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyLarge)
                }
                Reading.Learned -> {
                    Complete()
                    Text(stringResource(R.string.voice_learned_text), told, textAlign = TextAlign.Center, style = MaterialTheme.typography.bodyLarge)
                }
                is Reading.Sentence -> {
                    LinearProgressIndicator({ (shown.number - 1) / shown.count.toFloat() }, Modifier.fillMaxWidth())
                    Text(stringResource(if (shown.isTest) R.string.voice_test_step else R.string.voice_step, shown.number, shown.count), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text(shown.text, told, textAlign = TextAlign.Center, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
                    shown.why?.let { Text(stringResource(it), textAlign = TextAlign.Center, color = MaterialTheme.colorScheme.error) }
                    val glow by animateFloatAsState(1f + (level / 4_000).coerceIn(0.0, 1.0).toFloat() * 0.6f, label = "level")
                    Box(Modifier.size(140.dp), Alignment.Center) {
                        Box(Modifier.size(80.dp).scale(glow).background(MaterialTheme.colorScheme.primary.copy(alpha = 0.25f), CircleShape))
                        Icon(painterResource(R.drawable.ic_mic), null, Modifier.size(36.dp), tint = MaterialTheme.colorScheme.primary)
                    }
                }
                is Reading.Over -> {
                    Complete()
                    Text(stringResource(R.string.voice_result, shown.known, shown.tests), told, style = MaterialTheme.typography.titleMedium)
                    Text(stringResource(R.string.voice_result_before, shown.knownBefore, shown.tests), Modifier.fillMaxWidth(), style = MaterialTheme.typography.bodyLarge)
                    Button(onBack) { Text(stringResource(R.string.voice_close)) }
                }
                is Reading.Failed -> {
                    Text(shown.why, told, style = MaterialTheme.typography.bodyLarge)
                    if (isSaved) Text(stringResource(R.string.voice_leave_saved_text), Modifier.fillMaxWidth(), style = MaterialTheme.typography.bodyLarge)
                    Button({ if (state?.isReady == true) round++ else onBack() }) { Text(stringResource(if (state?.isReady == true) R.string.voice_try_again else R.string.voice_close)) }
                }
            }
        }
    }
}
/** Nobody should have to wonder whether it worked. */
@Composable
private fun Complete() = Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally) {
    Box(Modifier.size(88.dp).background(DONE, CircleShape), Alignment.Center) { Icon(painterResource(R.drawable.ic_check), null, Modifier.size(48.dp), tint = Color.White) }
    Text(stringResource(R.string.voice_complete), Modifier.semantics { heading(); liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
}
val DONE = Color(0xFF2E8B57)
private const val LEARNED_MS = 3_500L
/** So often in a row nobody said anything. */
private const val SILENT = 3
private const val ANSWERS_MS = 4_000L
private const val ASKS_AGAIN_MS = 1_000L
