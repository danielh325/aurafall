package local.aurafall.phone

import android.app.DatePickerDialog
import android.app.TimePickerDialog
import android.content.Context
import android.text.format.DateFormat
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import java.util.Calendar
import java.util.Date
import kotlinx.coroutines.flow.collectLatest

/** The Mac's settings. */
@Composable
fun ControlsPage(ui: Ui, phone: Phone, onBack: () -> Unit) {
    val controls = phone.controls
    val now by controls.ui.collectAsState()
    var shown by rememberSaveable { mutableStateOf<String?>(null) }
    val context = LocalContext.current
    LaunchedEffect(phone) { phone.visibility.collectLatest { if (it) controls.follow() } }
    DisposableEffect(Unit) { onDispose { if (!context.isChangingShape) controls.leave() } }
    val title = stringResource(R.string.owner_title)
    LaunchedEffect(now.waitsForOwner) { if (now.waitsForOwner != null) Owner.check(context, title).let { why -> phone.change { ownerChecked(why == null, why?.ifEmpty { null }) } } }
    now.question?.let { (text, _) -> Ask(text, stringResource(R.string.yes), onNo = { phone.change { answer(false) } }) { phone.change { answer(true) } } }

    val page = now.settings?.pages?.firstOrNull { it.id == shown }
    now.draft?.let { return FormPage(it, now, phone) }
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
                item { Card { Column { pages.forEach { p -> EntryLine(p.title, p.detail, Modifier.clickable(role = Role.Button) { controls.clearMessage(); shown = p.id }) } } } }
            } else page.sections.forEach { s ->
                item { Topic(s.title) }
                val (cards, lines) = s.rows.partition { it.type == "item" }
                val before = lines.takeWhile { s.rows.indexOf(it) < s.rows.indexOfFirst { row -> row.type == "item" } }
                if (before.isNotEmpty()) item { Lines(before, now, phone) }
                items(cards) { Card { ItemRow(it, now, phone) } }
                val after = lines - before.toSet()
                if (after.isNotEmpty()) item { Lines(after, now, phone) }
                s.note?.let { item { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium) } }
            }
        }
    }
}

private val Context.isChangingShape get() = (this as? android.app.Activity)?.isChangingConfigurations == true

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

/** A title, what goes with it, and something at the end. */
@Composable
private fun EntryLine(title: String, detail: String?, modifier: Modifier = Modifier, isEnabled: Boolean = true, end: @Composable () -> Unit = {}) =
    Row(modifier.fillMaxWidth().heightIn(min = 60.dp).padding(horizontal = 16.dp, vertical = 10.dp).alpha(if (isEnabled) 1f else 0.5f), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(title, style = MaterialTheme.typography.bodyLarge)
            if (!detail.isNullOrEmpty()) Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
        }
        end()
    }

@Composable
private fun SwitchLine(title: String, detail: String?, isOn: Boolean, isEnabled: Boolean, onChange: (Boolean) -> Unit) =
    EntryLine(title, detail, Modifier.toggleable(isOn, isEnabled, Role.Switch, onValueChange = onChange), isEnabled) { Switch(isOn, null, Modifier.padding(start = 12.dp), enabled = isEnabled) }

// MARK: The Mac's

@Composable
private fun Lines(rows: List<SettingRow>, now: ControlsUi, phone: Phone) = Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
    val (buttons, lines) = rows.partition { it.type == "button" }
    if (lines.isNotEmpty()) Card { Column { lines.forEach { SettingLine(it, now, phone) } } }
    buttons.forEach { row -> row.deeds.firstOrNull()?.let { DeedButton(it, row.isEnabled && now.canChange, phone, isWide = true) } }
}

@Composable
private fun SettingLine(row: SettingRow, now: ControlsUi, phone: Phone) {
    val value = now.wishes[row.key] ?: row.value
    val isEnabled = row.isEnabled && now.canChange
    fun set(new: Any) = phone.change { set(row, new) }
    when (row.type) {
        "toggle" -> SwitchLine(row.title, row.detail, value == true, isEnabled) { set(it) }
        "choice" -> ChoiceLine(row.title, row.detail, row.options, value, isEnabled) { set(it) }
        "slider" -> SliderLine(row, (value as? Number)?.toDouble() ?: row.min, isEnabled) { set(it) }
        "time" -> TimeLine(row.title, (value as? Number)?.toInt() ?: 0, isEnabled) { set(it) }
        "text" -> TextLine(row, value as? String ?: "", isEnabled) { set(it) }
        "info" -> EntryLine(row.title, row.value?.toString())
        "note" -> Text(row.title, Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ItemRow(row: SettingRow, now: ControlsUi, phone: Phone) = Column(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 14.dp, bottom = 6.dp), Arrangement.spacedBy(4.dp)) {
    row.badge?.let { Text(it, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelLarge) }
    Text(row.title, style = MaterialTheme.typography.bodyLarge, fontWeight = FontWeight.SemiBold)
    if (!row.detail.isNullOrEmpty()) Text(row.detail, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp)) { row.deeds.forEach { DeedButton(it, now.canChange, phone, about = row.title) } }
}

@Composable
private fun DeedButton(deed: Deed, isEnabled: Boolean, phone: Phone, isWide: Boolean = false, about: String? = null) {
    var asks by remember(deed) { mutableStateOf(false) }
    val go = { if (deed.form != null) phone.controls.open(deed) else phone.change { act(deed) } }
    val press = { if (deed.ask != null) asks = true else go() }
    if (isWide) FilledTonalButton(press, Modifier.fillMaxWidth().heightIn(min = 52.dp), isEnabled) { Text(deed.title, style = MaterialTheme.typography.titleMedium) }
    else TextButton(press, Modifier.semantics { if (about != null) contentDescription = "${deed.title}: $about" }, isEnabled, contentPadding = PaddingValues(end = 16.dp)) {
        Text(deed.title, color = if (deed.isDanger && isEnabled) MaterialTheme.colorScheme.error else androidx.compose.ui.graphics.Color.Unspecified)
    }
    if (asks) Ask(deed.ask.orEmpty(), deed.title, onNo = { asks = false }) { asks = false; go() }
}

@Composable
private fun Ask(text: String, yes: String, onNo: () -> Unit, onYes: () -> Unit) = AlertDialog(onDismissRequest = onNo, text = { Text(text) },
    confirmButton = { TextButton(onYes) { Text(yes) } }, dismissButton = { TextButton(onNo) { Text(stringResource(R.string.cancel)) } })

@Composable
private fun ChoiceLine(title: String, detail: String?, options: List<Choice>, value: Any?, isEnabled: Boolean, onChoose: (Any) -> Unit) {
    var isOpen by remember { mutableStateOf(false) }
    val chosen = options.firstOrNull { same(it.value, value) }?.title ?: value?.toString()?.ifEmpty { null } ?: stringResource(R.string.settings_choose)
    EntryLine(title, listOfNotNull(chosen, detail).joinToString("\n"), Modifier.clickable(isEnabled, role = Role.Button) { isOpen = true }, isEnabled)
    if (isOpen) AlertDialog(onDismissRequest = { isOpen = false }, title = { Text(title) }, text = {
        LazyColumn { items(options) { option ->
            val isChosen = same(option.value, value)
            Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).selectable(isChosen, role = Role.RadioButton) { isOpen = false; onChoose(option.value) }, verticalAlignment = Alignment.CenterVertically) {
                RadioButton(isChosen, null)
                Text(option.title, Modifier.padding(start = 16.dp), style = MaterialTheme.typography.bodyLarge)
            }
        } }
    }, confirmButton = { TextButton({ isOpen = false }) { Text(stringResource(R.string.cancel)) } })
}

@Composable
private fun SliderLine(row: SettingRow, value: Double, isEnabled: Boolean, onChange: (Double) -> Unit) {
    var moved by remember(value) { mutableStateOf<Double?>(null) }
    val shown = moved ?: value
    Column(Modifier.padding(horizontal = 16.dp, vertical = 10.dp).alpha(if (isEnabled) 1f else 0.5f)) {
        Row { Text(row.title, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge); Text(row.shown(shown), color = MaterialTheme.colorScheme.onSurfaceVariant) }
        Slider(shown.toFloat(), { moved = row.snapped(it.toDouble()) }, Modifier.semantics { contentDescription = row.title }, isEnabled, valueRange = row.min.toFloat()..row.max.toFloat(),
            onValueChangeFinished = { moved?.let(onChange) })
    }
}

@Composable
private fun TimeLine(title: String, minutes: Int, isEnabled: Boolean, onChange: (Int) -> Unit) {
    val context = LocalContext.current
    EntryLine(title, clock(context, minutes), Modifier.clickable(isEnabled, role = Role.Button) { pickTime(context, minutes, onChange) }, isEnabled)
}

private fun clock(context: Context, minutes: Int): String = DateFormat.getTimeFormat(context).format(Calendar.getInstance().apply { set(Calendar.HOUR_OF_DAY, minutes / 60); set(Calendar.MINUTE, minutes % 60) }.time)
private fun pickTime(context: Context, minutes: Int, onPick: (Int) -> Unit) =
    TimePickerDialog(context, { _, hour, minute -> onPick(hour * 60 + minute) }, minutes / 60, minutes % 60, DateFormat.is24HourFormat(context)).show()

/** Saved with the keyboard's key, or the button that appears once it differs. */
@Composable
private fun TextLine(row: SettingRow, value: String, isEnabled: Boolean, onSave: (String) -> Unit) {
    var text by rememberSaveable(value) { mutableStateOf(value) }
    val focus = LocalFocusManager.current
    val save = { focus.clearFocus(); onSave(text.trim()) }
    OutlinedTextField(text, { text = it.take(row.limit) }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), isEnabled, label = { Text(row.title) }, placeholder = { row.hint?.let { Text(it) } }, singleLine = true,
        shape = RoundedCornerShape(16.dp), keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done), keyboardActions = KeyboardActions(onDone = { save() }),
        trailingIcon = { if (text.trim() != value) TextButton(save, enabled = isEnabled) { Text(stringResource(R.string.settings_save)) } })
}

// MARK: Forms

@Composable
private fun FormPage(draft: Draft, now: ControlsUi, phone: Phone) {
    val controls = phone.controls
    val focus = LocalFocusManager.current
    BackHandler(onBack = controls::close)
    Column(Modifier.fillMaxSize().imePadding()) {
        Title(draft.form.title, controls::close)
        Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(vertical = 12.dp), Arrangement.spacedBy(12.dp)) {
            draft.form.fields.filter { it.isShown(draft.values) }.forEach { FormField(it, draft.values[it.key], !now.isBusy) { new -> controls.fill(it.key, new) } }
            draft.form.note?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium) }
        }
        draft.problem?.let { Text(it, Modifier.padding(vertical = 4.dp).semantics { liveRegion = LiveRegionMode.Polite }, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyLarge) }
        if (!now.isReachable) Text(stringResource(R.string.settings_offline), color = MaterialTheme.colorScheme.onSurfaceVariant)
        Row(Modifier.fillMaxWidth().padding(vertical = 12.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            FilledTonalButton(controls::close, Modifier.weight(1f).heightIn(min = 56.dp)) { Text(stringResource(R.string.cancel), style = MaterialTheme.typography.titleMedium) }
            Button({ focus.clearFocus(); phone.change { save() } }, Modifier.weight(1f).heightIn(min = 56.dp), now.canChange) {
                if (now.isBusy) CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp) else Text(draft.form.save, style = MaterialTheme.typography.titleMedium)
            }
        }
    }
}

@Composable
private fun FormField(field: Field, value: Any?, isEnabled: Boolean, onChange: (Any?) -> Unit) = Column {
    when (field.type) {
        "toggle" -> Card { SwitchLine(field.title, null, value == true, isEnabled) { onChange(it) } }
        "choice" -> Card { ChoiceLine(field.title, null, field.options, value, isEnabled) { onChange(it) } }
        "time" -> Card { TimeLine(field.title, (value as? Number)?.toInt() ?: 540, isEnabled) { onChange(it) } }
        "moment" -> Card { MomentLine(field.title, (value as? Number)?.toLong() ?: (System.currentTimeMillis() / 1000), isEnabled) { onChange(it) } }
        else -> OutlinedTextField(
            value?.toString().orEmpty(), { new -> onChange(if (field.type == "number") new.filter(Char::isDigit).take(field.limit).toIntOrNull() else new.take(field.limit)) }, Modifier.fillMaxWidth(), isEnabled,
            label = { Text(field.title) }, placeholder = { field.hint?.let { Text(it) } }, singleLine = field.type != "lines", maxLines = if (field.type == "lines") 6 else 1, shape = RoundedCornerShape(16.dp),
            keyboardOptions = if (field.type == "number") KeyboardOptions(keyboardType = KeyboardType.Number) else KeyboardOptions(if (field.type == "lines") KeyboardCapitalization.Sentences else KeyboardCapitalization.None))
    }
    field.note?.let { Text(it, Modifier.padding(start = 16.dp, top = 4.dp), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall) }
}

/** A day and a time, in seconds since 1970. */
@Composable
private fun MomentLine(title: String, seconds: Long, isEnabled: Boolean, onChange: (Long) -> Unit) {
    val context = LocalContext.current
    val date = Date(seconds * 1000)
    EntryLine(title, "${DateFormat.getMediumDateFormat(context).format(date)}, ${DateFormat.getTimeFormat(context).format(date)}", Modifier.clickable(isEnabled, role = Role.Button) {
        val at = Calendar.getInstance().apply { time = date }
        DatePickerDialog(context, { _, year, month, day ->
            pickTime(context, at.get(Calendar.HOUR_OF_DAY) * 60 + at.get(Calendar.MINUTE)) { minutes ->
                at.set(year, month, day, minutes / 60, minutes % 60, 0)
                onChange(at.timeInMillis / 1000)
            }
        }, at.get(Calendar.YEAR), at.get(Calendar.MONTH), at.get(Calendar.DAY_OF_MONTH)).show()
    }, isEnabled)
}
