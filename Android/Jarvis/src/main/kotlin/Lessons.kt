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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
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
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.delay

/** What to say in a lesson, and how: as different as it is said on different days. */
private class Phrase(val text: String, val kind: Greeting, val how: Int)
private val PHRASES = listOf("Hey Jarvis" to Greeting.HELLO, "Bye Jarvis" to Greeting.BYE).flatMap { (text, kind) ->
    val other = if (kind == Greeting.HELLO) "Hi Jarvis" else "Goodbye Jarvis"
    listOf(text to R.string.how_normal, other to R.string.how_normal, text to R.string.how_pause, text to R.string.how_quiet, other to R.string.how_pause,
        text to R.string.how_quick, text to R.string.how_far, other to R.string.how_far, text to R.string.how_tired, other to R.string.how_normal).map { (said, how) -> Phrase(said, kind, how) }
}

/** About twenty times "Hey Jarvis" and "Bye Jarvis", for a phone that doesn't notice this voice well. The recordings are only in memory, and gone once it has learned from them. */
@Composable
fun Lessons(phone: Phone, onBack: () -> Unit) {
    var step by remember { mutableIntStateOf(-1) }   // -1 before it begins
    var round by remember { mutableIntStateOf(0) }
    var level by remember { mutableDoubleStateOf(0.0) }
    var trouble by remember { mutableStateOf<Int?>(null) }
    var result by remember { mutableStateOf<Int?>(null) }
    val sounds = remember { mutableListOf<Pair<ShortArray, Greeting>>() }
    val view = LocalView.current
    BackHandler(onBack = onBack)
    DisposableEffect(Unit) {
        phone.teach(true)
        view.keepScreenOn = true
        onDispose { view.keepScreenOn = false; phone.teach(false) }
    }
    LaunchedEffect(step, round) {
        if (step < 0 || result != null) return@LaunchedEffect
        if (step == PHRASES.size) {
            result = if (phone.learnVoice(sounds.toList())) R.string.lessons_done else R.string.lessons_no_better
            sounds.clear()
            return@LaunchedEffect
        }
        delay(if (step == 0) 300 else 700)   // time to read how
        val sound = try { phone.lesson { level = it } } catch (_: SoundBusy) { trouble = R.string.sound_busy; return@LaunchedEffect }
        level = 0.0
        if (sound == null) { trouble = R.string.heard_nothing; return@LaunchedEffect }
        sounds += sound to PHRASES[step].kind
        step++
    }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onBack) { Icon(painterResource(R.drawable.ic_back), stringResource(R.string.back)) }
            Text(stringResource(R.string.lessons_title), Modifier.padding(start = 8.dp).semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(vertical = 24.dp), Arrangement.spacedBy(20.dp), Alignment.CenterHorizontally) {
            val phrase = PHRASES.getOrNull(step)
            when {
                result != null -> {
                    Text(stringResource(result!!), Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.bodyLarge)
                    Button(onBack) { Text(stringResource(R.string.lessons_close)) }
                }
                step < 0 -> {
                    Text(stringResource(R.string.lessons_text), Modifier.fillMaxWidth(), style = MaterialTheme.typography.bodyLarge)
                    Button({ step = 0 }) { Text(stringResource(R.string.lessons_begin)) }
                }
                phrase == null -> {
                    CircularProgressIndicator()
                    Text(stringResource(R.string.lessons_learning), style = MaterialTheme.typography.bodyLarge)
                }
                else -> {
                    LinearProgressIndicator({ step / PHRASES.size.toFloat() }, Modifier.fillMaxWidth())
                    Text(stringResource(R.string.lessons_step, step + 1, PHRASES.size), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Text("“${phrase.text}”", Modifier.fillMaxWidth().semantics { liveRegion = LiveRegionMode.Polite }, textAlign = TextAlign.Center, style = MaterialTheme.typography.displaySmall, fontWeight = FontWeight.SemiBold)
                    Text(stringResource(phrase.how), textAlign = TextAlign.Center, style = MaterialTheme.typography.titleMedium)
                    val glow by animateFloatAsState(1f + (level / 4_000).coerceIn(0.0, 1.0).toFloat() * 0.6f, label = "level")
                    Box(Modifier.size(140.dp), Alignment.Center) {
                        Box(Modifier.size(80.dp).scale(glow).background(MaterialTheme.colorScheme.primary.copy(alpha = 0.25f), CircleShape))
                        Icon(painterResource(R.drawable.ic_mic), null, Modifier.size(36.dp), tint = MaterialTheme.colorScheme.primary)
                    }
                    trouble?.let {
                        Text(stringResource(it), color = MaterialTheme.colorScheme.error)
                        Button({ trouble = null; round++ }) { Text(stringResource(R.string.lessons_again)) }
                    }
                }
            }
        }
    }
}
