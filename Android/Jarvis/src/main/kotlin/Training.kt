package local.aurafall.phone

import android.content.SharedPreferences
import android.text.format.DateUtils
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

/** When the Mac last learned the voice through this phone, 0 if this phone doesn't know, and in how many of [tests] new sentences it then recognized it, if they were read. */
data class Trained(val at: Long, val known: Int = 0, val tests: Int = 0)

/** Keeps that, as whoever has left the page of the training still wants to see that it worked. */
class Training(private val prefs: SharedPreferences, private val now: () -> Long = System::currentTimeMillis) {
    val last get() = if (prefs.contains("at")) Trained(prefs.getLong("at", 0), prefs.getInt("known", 0), prefs.getInt("tests", 0)) else null

    fun learned() = keep(Trained(now()))
    fun tested(known: Int, tests: Int) = keep(Trained(last?.at ?: now(), known, tests))

    /** What the Mac says about it. */
    fun isKnown(known: Boolean) { if (!known) prefs.edit().clear().apply() else if (last == null) keep(Trained(0)) }

    private fun keep(new: Trained) = prefs.edit().putLong("at", new.at).putInt("known", new.known).putInt("tests", new.tests).apply()
}

@Composable
fun TrainedLine(trained: Trained) = Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
    Box(Modifier.size(32.dp).background(DONE, CircleShape), Alignment.Center) { Icon(painterResource(R.drawable.ic_check), null, Modifier.size(20.dp), tint = Color.White) }
    Column {
        Text(stringResource(R.string.voice_known), style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
        val day = if (trained.at == 0L) null else stringResource(R.string.voice_trained, DateUtils.getRelativeTimeSpanString(trained.at, System.currentTimeMillis(), DateUtils.DAY_IN_MILLIS))
        val score = if (trained.tests == 0) null else stringResource(R.string.voice_score, trained.known, trained.tests)
        val more = listOfNotNull(day, score).joinToString(" ")
        if (more.isNotEmpty()) Text(more, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
    }
}
