package local.aurafall.phone

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.flow.collectLatest

/** The Mac's settings, to look at. */
@Composable
fun ControlsPage(ui: Ui, phone: Phone, onBack: () -> Unit) {
    val now by phone.controls.ui.collectAsState()
    var shown by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(phone) { phone.visibility.collectLatest { if (it) phone.controls.follow() } }
    val page = now.settings?.pages?.firstOrNull { it.id == shown }
    BackHandler { if (page != null) shown = null else onBack() }
    Column(Modifier.fillMaxSize()) {
        Title(page?.title ?: stringResource(R.string.settings_mac, ui.macName.orEmpty())) { if (page != null) shown = null else onBack() }
        val place = rememberSaveable(page?.id, saver = LazyListState.Saver) { LazyListState() }   // each page begins at its top
        LazyColumn(Modifier.fillMaxSize(), place, contentPadding = PaddingValues(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            // Otherwise a question would wait unseen behind this page.
            if (ui.state?.confirm != null || ui.state?.question != null) item { Card { Column(Modifier.padding(16.dp), Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.settings_asks, BuildConfig.NAME), style = MaterialTheme.typography.bodyLarge)
                Button(onBack) { Text(stringResource(R.string.settings_see)) }
            } } }
            now.message?.let { item { Told(it) } }
            if (now.isTooOld) item { Body(stringResource(R.string.settings_too_old, BuildConfig.NAME)) }
            else if (!now.isReachable) item { Row(verticalAlignment = Alignment.CenterVertically) {
                CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                Text(stringResource(if (now.settings == null) R.string.settings_loading else R.string.settings_offline), Modifier.padding(start = 12.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
            } }
            if (page == null) now.settings?.pages?.let { pages ->
                item { Card { Column { pages.forEach { p -> EntryLine(p.title, p.detail, Modifier.clickable(role = Role.Button) { shown = p.id }) } } } }
            } else page.sections.forEach { s ->
                item { Topic(s.title) }
                val (cards, lines) = s.rows.partition { it.type == "item" }
                if (lines.isNotEmpty()) item { Card { Column { lines.forEach { SettingLine(it) } } } }
                items(cards) { Card { ItemRow(it) } }
                s.note?.let { item { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium) } }
            }
        }
    }
}

@Composable
private fun Title(text: String, onBack: () -> Unit) = Row(Modifier.padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
    IconButton(onBack) { Icon(painterResource(R.drawable.ic_back), stringResource(R.string.back)) }
    Text(text, Modifier.padding(start = 8.dp).semantics { heading() }, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
}

@Composable
private fun Card(content: @Composable () -> Unit) = Surface(Modifier.fillMaxWidth(), color = MaterialTheme.colorScheme.surfaceContainer, shape = RoundedCornerShape(20.dp), content = content)

@Composable
private fun Told(text: String) = Surface(Modifier.fillMaxWidth(), color = MaterialTheme.colorScheme.secondaryContainer, contentColor = MaterialTheme.colorScheme.onSecondaryContainer, shape = RoundedCornerShape(20.dp)) {
    Text(text, Modifier.padding(16.dp).semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.bodyLarge)
}

/** A title and what goes with it. */
@Composable
private fun EntryLine(title: String, detail: String?, modifier: Modifier = Modifier) =
    Column(modifier.fillMaxWidth().heightIn(min = 60.dp).padding(horizontal = 16.dp, vertical = 10.dp).semantics(mergeDescendants = true) {}, Arrangement.Center) {
        Text(title, style = MaterialTheme.typography.bodyLarge)
        if (!detail.isNullOrEmpty()) Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
    }

@Composable
private fun SettingLine(row: SettingRow) =
    if (row.type == "note") Text(row.title, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
    else EntryLine(row.title, row.value?.toString())

@Composable
private fun ItemRow(row: SettingRow) = Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp), Arrangement.spacedBy(4.dp)) {
    row.badge?.let { Text(it, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelLarge) }
    Text(row.title, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
    if (!row.detail.isNullOrEmpty()) Text(row.detail, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
}
