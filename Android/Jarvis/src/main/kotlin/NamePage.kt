package local.aurafall.phone

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import java.io.IOException

/** Everything for "Hey Jarvis" in one place: the switch, what the phone still has to allow, and how well it has worked. [returns] changes whenever the user is back. */
@Composable
fun NamePage(ui: Ui, phone: Phone, returns: Int, onName: (Boolean) -> Unit, onBack: () -> Unit) {
    val context = LocalContext.current
    val listens by phone.listensForName.collectAsState()
    val hasBar = remember(returns) { Settings.canDrawOverlays(context) }
    val brand = Brand.of(Build.MANUFACTURER)
    var reads by rememberSaveable { mutableStateOf(false) }
    var teaches by rememberSaveable { mutableStateOf(false) }
    if (teaches) return Lessons(phone) { teaches = false }
    if (reads) return VoicePage(phone) { reads = false }
    BackHandler(onBack = onBack)
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onBack) { Icon(painterResource(R.drawable.ic_back), stringResource(R.string.back)) }
            Text(stringResource(R.string.name_title), Modifier.padding(start = 8.dp).semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(vertical = 16.dp), Arrangement.spacedBy(12.dp)) {
            Surface(color = MaterialTheme.colorScheme.primaryContainer, contentColor = MaterialTheme.colorScheme.onPrimaryContainer, shape = RoundedCornerShape(28.dp)) {
                Row(Modifier.fillMaxWidth().toggleable(listens, role = Role.Switch, onValueChange = onName).heightIn(min = 72.dp).padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.name_switch), Modifier.weight(1f).padding(end = 12.dp), style = MaterialTheme.typography.titleMedium)
                    Switch(listens, null)
                }
            }
            ui.notice?.let { Body(it) }
            Body(stringResource(R.string.name_text))
            Topic(stringResource(R.string.bar_title))
            Body(stringResource(if (hasBar) R.string.bar_on else R.string.bar_off))
            if (!hasBar) OpenButton(stringResource(R.string.bar_allow)) {
                context.startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.fromParts("package", context.packageName, null)))
            }
            if (phone.canRecord) {
                Topic(stringResource(R.string.voice_title))
                // The Mac knows best: it may have been trained before this was kept here, or been told to forget it.
                var trained by remember { mutableStateOf(phone.training.last) }
                LaunchedEffect(returns, ui.isConnected) {
                    val known = try { phone.voiceState()?.isKnown } catch (_: IOException) { null } catch (_: Refused) { null } ?: return@LaunchedEffect
                    phone.training.isKnown(known)
                    trained = phone.training.last
                }
                trained?.let { TrainedLine(it) } ?: Body(stringResource(R.string.voice_why))
                OpenButton(stringResource(if (trained == null) R.string.voice_begin else R.string.voice_again)) { reads = true }
                var knows by remember { mutableStateOf(phone.knowsVoice) }
                Topic(stringResource(R.string.lessons_title))
                Body(stringResource(if (knows) R.string.lessons_known else R.string.lessons_why))
                OpenButton(stringResource(if (knows) R.string.lessons_repeat else R.string.lessons_begin)) { teaches = true }
                if (knows) TextButton({ phone.forgetVoice(); knows = false }) { Text(stringResource(R.string.lessons_forget)) }
            }
            Topic(stringResource(R.string.name_background))
            Body(stringResource(R.string.name_background_text))
            Body(stringResource(brand?.steps ?: R.string.help_pocket_2))
            OpenButton(stringResource(R.string.settings_for, stringResource(R.string.app_name))) { context.openSettings(context.packageName) }
            if (brand != null) OpenButton(stringResource(R.string.autostart)) { context.openAutostart(brand) }
            if (listens) {
                Topic(stringResource(R.string.tally_title))
                val tally = phone.tally
                val minutes = remember(returns, ui.waitsForName) { tally.time / 60_000 }
                Body(stringResource(R.string.tally_text, minutes / 60, minutes % 60, tally.calls))
            }
            DiaryList(phone.diary, returns to ui.waitsForName)
        }
    }
}

@Composable
private fun DiaryList(diary: Diary, key: Any) {
    val context = LocalContext.current
    var round by remember { mutableIntStateOf(0) }
    val entries = remember(key, round) { diary.all }
    Topic(stringResource(R.string.diary_title))
    Body(stringResource(R.string.diary_text))
    if (entries.isEmpty()) return Body(stringResource(R.string.diary_empty))
    Column(Modifier.padding(horizontal = 4.dp), Arrangement.spacedBy(4.dp)) {
        for (entry in entries.take(SHOWN)) Text(Diary.line(entry, stringResource(entry.kind.text)), style = MaterialTheme.typography.bodyMedium,
            color = if (entry.kind in setOf(Diary.Kind.NEARLY, Diary.Kind.BLOCKED, Diary.Kind.BUSY)) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        OutlinedButton({
            val about = "Android ${Build.VERSION.RELEASE}, ${Build.MANUFACTURER} ${Build.MODEL}, app ${BuildConfig.VERSION_NAME}"
            context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, diary.text(about) { context.words(it.text) }), null))
        }) { Text(stringResource(R.string.diary_share)) }
        TextButton({ diary.clear(); round++ }) { Text(stringResource(R.string.diary_clear)) }
    }
}
private const val SHOWN = 40
