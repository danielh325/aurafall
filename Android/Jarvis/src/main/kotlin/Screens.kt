package local.aurafall.phone

import android.os.Build
import android.app.Activity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.IconButtonDefaults
import androidx.compose.material3.RadioButton
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalResources
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.toggleableState
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun Aurafall(
    ui: Ui, phone: Phone, link: String, returns: Int, onName: (Boolean) -> Unit, onLink: (String) -> Unit, onPaired: () -> Unit, onStay: (Boolean) -> Unit, onTalk: () -> Unit, onHeadset: () -> Unit, onTurnOff: () -> Unit,
) {
    var showsHelp by rememberSaveable { mutableStateOf(false) }
    var showsSettings by rememberSaveable { mutableStateOf(false) }
    var isWatching by rememberSaveable { mutableStateOf(false) }
    var showsName by rememberSaveable { mutableStateOf(false) }
    if (isWatching && ui.macName != null && link.isEmpty()) return Watching(ui, phone, onTalk) { isWatching = false }
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Box(Modifier.safeDrawingPadding(), Alignment.TopCenter) {
            Box(Modifier.widthIn(max = 600.dp).padding(horizontal = 20.dp)) {
                when {
                    showsHelp -> Help { showsHelp = false }
                    ui.macName == null || link.isNotEmpty() -> Pair(ui, phone, link, onLink, onPaired) { showsHelp = true }
                    showsName -> NamePage(ui, phone, returns, onName) { showsName = false }
                    showsSettings -> ControlsPage(ui, phone) { showsSettings = false }
                    else -> Talk(ui, phone, onTalk, onName = { showsName = true }, onSettings = { showsSettings = true }, onHelp = { showsHelp = true }, onStay, onHeadset, onTurnOff, onWatch = { isWatching = true })
                }
            }
        }
    }
}

// MARK: Talk

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Talk(ui: Ui, phone: Phone, onTalk: () -> Unit, onName: () -> Unit, onSettings: () -> Unit, onHelp: () -> Unit, onStay: (Boolean) -> Unit, onHeadset: () -> Unit, onTurnOff: () -> Unit, onWatch: () -> Unit) = BoxWithConstraints {
    val isLow = maxHeight < 480.dp
    Column(Modifier.fillMaxSize()) {
        Header(ui, phone, onName, onSettings, onHelp, onStay, onHeadset, onTurnOff, onWatch)
        Conversation(ui, phone, Modifier.weight(1f))
        Text(LocalResources.current.let { texts -> ui.status { texts.getString(it, BuildConfig.NAME) } }, Modifier.fillMaxWidth().padding(vertical = 8.dp).semantics { if (!ui.isListening) liveRegion = LiveRegionMode.Polite },   // or TalkBack talks into the recording
            color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center, style = MaterialTheme.typography.titleMedium, maxLines = 2)
        val showsButton = !WindowInsets.isImeVisible
        val isAuto by phone.isLanguageAuto.collectAsState()
        if (showsButton && !isLow) Row(Modifier.fillMaxWidth(), Arrangement.Center, Alignment.CenterVertically) {
            if (!isAuto) LanguageSwitch(phone)
            TalkButton(ui, phone, 112, onTalk)
            if (!isAuto) Box(Modifier.size(56.dp))   // as wide as the languages, which keeps the button in the middle
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (!isAuto && (!showsButton || isLow)) LanguageSwitch(phone, Modifier.padding(end = 8.dp), isFlat = true)
            TypeField(phone::type, Modifier.weight(1f))
            if (showsButton && isLow) TalkButton(ui, phone, 64, onTalk)
        }
    }
}

/** What the user is about to speak or type. */
@Composable
private fun LanguageSwitch(phone: Phone, modifier: Modifier = Modifier, isFlat: Boolean = false) {
    val spoken by phone.language.collectAsState()
    val title = stringResource(R.string.language)
    val frame = modifier.clip(RoundedCornerShape(28.dp)).background(MaterialTheme.colorScheme.surfaceContainerHighest).selectableGroup().semantics { contentDescription = title }
    val choices: @Composable () -> Unit = {
        for (lang in Lang.entries) {
            val isChosen = lang == spoken
            val label = stringResource(lang.title)
            Box((if (isFlat) Modifier.size(42.dp, 48.dp) else Modifier.size(56.dp, 48.dp)).clip(CircleShape).background(if (isChosen) MaterialTheme.colorScheme.primary else Color.Transparent)
                .selectable(isChosen, role = Role.RadioButton) { phone.speak(lang) }, Alignment.Center) {
                Text(lang.short, Modifier.clearAndSetSemantics { contentDescription = label }, maxLines = 1, softWrap = false, style = MaterialTheme.typography.titleMedium,
                    color = if (isChosen) MaterialTheme.colorScheme.onPrimary else MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
    if (isFlat) Row(frame) { choices() } else Column(frame) { choices() }
}

/** Leaves language selection to the Mac or sets a fixed language. */
@Composable
private fun ChooseLanguage(phone: Phone, onDone: () -> Unit) {
    val spoken by phone.language.collectAsState()
    val isAuto by phone.prefersAuto.collectAsState()
    AlertDialog(
        onDismissRequest = onDone,
        title = { Text(stringResource(R.string.language)) },
        text = {
            Column(Modifier.selectableGroup()) {
                for (lang in listOf(null) + Lang.entries) {
                    val isChosen = if (lang == null) isAuto else !isAuto && lang == spoken
                    Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).selectable(isChosen, role = Role.RadioButton) { phone.choose(lang); onDone() }, verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(isChosen, null)
                        Text(stringResource(lang?.title ?: R.string.automatic), Modifier.padding(start = 16.dp), style = MaterialTheme.typography.bodyLarge)
                    }
                }
            }
        },
        confirmButton = { TextButton(onDone) { Text(stringResource(R.string.cancel)) } },
    )
}

/** The language of the app: the phone's, or one of its own. What is spoken is another choice. */
@Composable
private fun ChooseAppLanguage(phone: Phone, onDone: () -> Unit) {
    val context = LocalContext.current
    val chosen = remember { AppLanguage.chosen(context) }
    AlertDialog(
        onDismissRequest = onDone,
        title = { Text(stringResource(R.string.app_language)) },
        text = {
            Column(Modifier.selectableGroup()) {
                for (lang in listOf(null) + Lang.entries) {
                    val isChosen = lang == chosen
                    Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).selectable(isChosen, role = Role.RadioButton) {
                        onDone()
                        if (!isChosen) {
                            phone.useLanguage(lang)
                            if (Build.VERSION.SDK_INT < 33) (context as? Activity)?.recreate()
                        }
                    }, verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(isChosen, null)
                        Text(lang?.ownName ?: stringResource(R.string.same_as_phone), Modifier.padding(start = 16.dp), style = MaterialTheme.typography.bodyLarge)
                    }
                }
                Text(stringResource(R.string.app_language_text), Modifier.padding(top = 8.dp), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            }
        },
        confirmButton = { TextButton(onDone) { Text(stringResource(R.string.cancel)) } },
    )
}

/** How the live screen is on this phone. */
@Composable
private fun ChooseLive(phone: Phone, onDone: () -> Unit) {
    val scrolls by phone.scrollSize.collectAsState()
    val captions by phone.captionSize.collectAsState()
    AlertDialog(
        onDismissRequest = onDone,
        title = { Text(stringResource(R.string.live_screen)) },
        text = { Column(Modifier.verticalScroll(rememberScrollState()), Arrangement.spacedBy(12.dp)) { Sizes(stringResource(R.string.caption_size), captions) { phone.showCaptions(it) }; Sizes(stringResource(R.string.scroll_size), scrolls, phone::scrollBy) } },
        confirmButton = { TextButton(onDone) { Text(stringResource(R.string.lessons_close)) } },
    )
}

@Composable
private fun Sizes(title: String, chosen: LiveSize, onChoose: (LiveSize) -> Unit) = Column(Modifier.selectableGroup()) {
    Text(title, style = MaterialTheme.typography.titleMedium)
    for (size in LiveSize.entries) Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).selectable(size == chosen, role = Role.RadioButton) { onChoose(size) }, verticalAlignment = Alignment.CenterVertically) {
        RadioButton(size == chosen, null)
        Text(stringResource(size.title), Modifier.padding(start = 16.dp), style = MaterialTheme.typography.bodyLarge)
    }
}

@Composable
private fun Header(ui: Ui, phone: Phone, onName: () -> Unit, onSettings: () -> Unit, onHelp: () -> Unit, onStay: (Boolean) -> Unit, onHeadset: () -> Unit, onTurnOff: () -> Unit, onWatch: () -> Unit) {
    var showsMenu by remember { mutableStateOf(false) }
    var asksHeadset by remember { mutableStateOf(false) }
    var asksToRemove by remember { mutableStateOf(false) }
    var asksForLanguage by remember { mutableStateOf(false) }
    var asksForLive by remember { mutableStateOf(false) }
    var asksForAppLanguage by remember { mutableStateOf(false) }
    val listens by phone.listensForName.collectAsState()
    Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Image(painterResource(R.drawable.logo), null, Modifier.size(36.dp))
        Column(Modifier.weight(1f).padding(start = 12.dp).semantics(mergeDescendants = true) {}) {
            Text(ui.macName.orEmpty(), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, maxLines = 1)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(8.dp).background(if (ui.isConnected) Color(0xFF2E9E5B) else MaterialTheme.colorScheme.outline, CircleShape))
                Text(stringResource(if (ui.isConnected) R.string.connected else R.string.not_connected), Modifier.padding(start = 6.dp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            }
        }
        IconButton(onName, colors = if (listens) IconButtonDefaults.filledTonalIconButtonColors() else IconButtonDefaults.iconButtonColors()) {
            Icon(painterResource(R.drawable.ic_name), stringResource(R.string.name_title))
        }
        IconButton(onWatch) { Icon(painterResource(R.drawable.ic_screen), stringResource(R.string.see_screen)) }
        Box {
            IconButton({ showsMenu = true }) { Icon(painterResource(R.drawable.ic_more), stringResource(R.string.more)) }
            DropdownMenu(showsMenu, { showsMenu = false }) {
                if (ui.state?.isClever == true) DropdownMenuItem({ Text(stringResource(R.string.language)) }, { showsMenu = false; asksForLanguage = true })
                DropdownMenuItem({ Text(stringResource(R.string.app_language)) }, { showsMenu = false; asksForAppLanguage = true })
                DropdownMenuItem({ Text(stringResource(R.string.live_screen)) }, { showsMenu = false; asksForLive = true })
                DropdownMenuItem({ Text(stringResource(R.string.mac_settings)) }, { showsMenu = false; onSettings() })
                DropdownMenuItem({ Text(stringResource(R.string.help)) }, { showsMenu = false; onHelp() })
                DropdownMenuItem({ Text(stringResource(R.string.name_title)) }, { showsMenu = false; onName() })
                val stays = phone.staysConnected
                DropdownMenuItem({ Text(stringResource(R.string.stay_connected)) }, { showsMenu = false; onStay(!stays) }, Modifier.semantics { toggleableState = ToggleableState(stays) },
                    trailingIcon = { Checkbox(stays, null) })
                if (!phone.headsetSession) DropdownMenuItem({ Text(stringResource(R.string.headset)) }, { showsMenu = false; asksHeadset = true })
                DropdownMenuItem({ Text(stringResource(R.string.turn_off)) }, { showsMenu = false; onTurnOff() })
                DropdownMenuItem({ Text(stringResource(R.string.remove_mac)) }, { showsMenu = false; asksToRemove = true })
            }
        }
    }
    if (asksForLanguage) ChooseLanguage(phone) { asksForLanguage = false }
    if (asksForLive) ChooseLive(phone) { asksForLive = false }
    if (asksForAppLanguage) ChooseAppLanguage(phone) { asksForAppLanguage = false }
    if (asksHeadset) AlertDialog(
        onDismissRequest = { asksHeadset = false },
        text = { Text(stringResource(R.string.headset_notice)) },
        confirmButton = { TextButton({ asksHeadset = false; onHeadset() }) { Text(stringResource(R.string.headset)) } },
        dismissButton = { TextButton({ asksHeadset = false }) { Text(stringResource(android.R.string.cancel)) } })
    if (asksToRemove) AlertDialog(
        onDismissRequest = { asksToRemove = false },
        title = { Text(stringResource(R.string.remove_title, ui.macName.orEmpty())) },
        text = { Text(stringResource(R.string.remove_text)) },
        confirmButton = { TextButton({ asksToRemove = false; phone.unpair() }) { Text(stringResource(R.string.remove)) } },
        dismissButton = { TextButton({ asksToRemove = false }) { Text(stringResource(R.string.cancel)) } },
    )
}

@Composable
private fun Conversation(ui: Ui, phone: Phone, modifier: Modifier) = Column(
    modifier.fillMaxWidth().verticalScroll(rememberScrollState()).animateContentSize().padding(vertical = 20.dp), Arrangement.spacedBy(16.dp),
) {
    val state = ui.state
    val reply = state?.shown
    ui.notice?.let { Notice(it, ui.unsent?.let { phone::sendAgain }) }
    if (!ui.glows && state?.heard == null && reply == null && state?.confirm == null && ui.notice == null) {
        Text(stringResource(R.string.welcome), style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
        val listens by phone.listensForName.collectAsState()
        Text(stringResource(if (listens) R.string.welcome_name else R.string.welcome_text),
            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
    }
    state?.heard?.let {
        val said = stringResource(R.string.you_said, it)
        Text("“$it”", Modifier.clearAndSetSemantics { contentDescription = said },
            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.titleLarge)
    }
    state?.confirm?.let { ConfirmCard(it, state.lang, phone) }
    if (state?.confirm == null) {
        reply?.let {
            Text(it, style = if (it.length < 140) MaterialTheme.typography.headlineSmall else MaterialTheme.typography.bodyLarge)
            if (ui.canRepeat && !ui.isSpeaking && !ui.isListening) TextButton(phone::repeat) {
                Icon(painterResource(R.drawable.ic_repeat), null, Modifier.size(20.dp))
                Text(stringResource(R.string.play_again), Modifier.padding(start = 8.dp))
            }
        }
        if (state?.phase == "thinking" || state?.phase == "acting") CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 3.dp)
    }
}

@Composable
private fun ConfirmCard(confirm: Confirm, lang: Lang, phone: Phone) {
    Surface(color = MaterialTheme.colorScheme.primaryContainer, contentColor = MaterialTheme.colorScheme.onPrimaryContainer, shape = RoundedCornerShape(28.dp)) {
        Column(Modifier.fillMaxWidth().padding(20.dp), Arrangement.spacedBy(16.dp)) {
            Text(Narrator.question(confirm, lang), style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
            confirm.secondsLeft?.let { Text(stringResource(R.string.goes_ahead, it), style = MaterialTheme.typography.bodyLarge) }
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                FilledTonalButton({ phone.decide(confirm, false) }, Modifier.weight(1f).heightIn(min = 56.dp)) { Text(stringResource(R.string.no), style = MaterialTheme.typography.titleMedium) }
                Button({ phone.decide(confirm, true) }, Modifier.weight(1f).heightIn(min = 56.dp), enabled = isSeen(confirm)) { Text(stringResource(R.string.yes), style = MaterialTheme.typography.titleMedium) }
            }
        }
    }
}

/** Not at once, or a finger on its way to something else would approve what nobody has read. */
@Composable
fun isSeen(confirm: Confirm): Boolean {
    val seen by produceState<String?>(null, confirm.id) {
        delay(700)
        value = confirm.id
    }
    return seen == confirm.id
}

@Composable
private fun Notice(text: String, onSendAgain: (() -> Unit)?) =
    Surface(color = MaterialTheme.colorScheme.secondaryContainer, contentColor = MaterialTheme.colorScheme.onSecondaryContainer, shape = RoundedCornerShape(20.dp)) {
        Column(Modifier.fillMaxWidth().padding(16.dp), Arrangement.spacedBy(12.dp)) {
            Text(text, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.bodyLarge)
            onSendAgain?.let { Button(it, Modifier.heightIn(min = 48.dp)) { Text(stringResource(R.string.send_again)) } }
        }
    }

/** The only button. Hold it, talk and let go; or tap it, talk, and it notices the end by itself. With "Hey Jarvis" on, a tap begins or ends the conversation instead.
 * While the Mac works or speaks, a tap stops that, and holding talks. */
@Composable
fun TalkButton(ui: Ui, phone: Phone, size: Int, onAsk: () -> Unit, face: Modifier? = null) {
    val loudness by animateFloatAsState(if (ui.isListening) 1.08f + (ui.level / 4_000).coerceIn(0.0, 1.0).toFloat() * 0.3f else 1f, label = "halo")
    val listens by phone.listensForName.collectAsState()
    val label = stringResource(if (ui.tapStops) R.string.stop_everything else if (listens) (if (ui.isActive) R.string.end_talk else R.string.begin_talk) else if (ui.isListening) R.string.finish_talking else R.string.talk)
    val action = stringResource(if (ui.tapStops) R.string.stop else if (ui.isListening && !listens) R.string.action_send else R.string.action_talk)
    val ask by rememberUpdatedState(onAsk)
    Box(Modifier.size((size * 1.5f).dp), Alignment.Center) {
        if (ui.glows) Box(Modifier.size((size + 8).dp).scale(loudness).background(MaterialTheme.colorScheme.primary.copy(alpha = 0.22f), CircleShape))
        Box(
            Modifier.size(size.dp).then(face ?: Modifier.clip(CircleShape).background(if (ui.glows || ui.tapStops) MaterialTheme.colorScheme.primary else Color.Gray))
                .pointerInput(Unit) {
                    awaitEachGesture {
                        awaitFirstDown().consume()
                        if (!phone.canRecord) {   // asks for the microphone, which takes the finger's attention
                            waitForUpOrCancellation()
                            return@awaitEachGesture ask()
                        }
                        if (phone.listensForName.value || phone.ui.value.tapStops) {
                            if (withTimeoutOrNull(HOLD_MS) { awaitRelease() } != null) return@awaitEachGesture phone.tap()
                            val hasStarted = phone.touch()
                            awaitRelease()
                            return@awaitEachGesture phone.letGo(hasStarted, wasHeld = true)
                        }
                        val hasStarted = phone.touch()
                        val isTap = withTimeoutOrNull(HOLD_MS) { awaitRelease() } != null
                        if (!isTap) awaitRelease()
                        phone.letGo(hasStarted, wasHeld = !isTap)
                    }
                }
                .semantics { contentDescription = label; role = Role.Button; onClick(action) { ask(); true } },   // TalkBack and keyboards only click
            Alignment.Center,
        ) {
            Icon(painterResource(if (ui.tapStops) R.drawable.ic_stop else if (listens) (if (ui.isActive) R.drawable.ic_off else R.drawable.ic_mic) else if (ui.isListening) R.drawable.ic_send else R.drawable.ic_mic), null,
                Modifier.size((size * 0.4f).dp), tint = if (face != null || !ui.glows && !ui.tapStops) Color.White else MaterialTheme.colorScheme.onPrimary)
        }
    }
}
const val HOLD_MS = 350L

/** Until the finger is up, also if it slides off the button. */
private suspend fun AwaitPointerEventScope.awaitRelease() { do { val event = awaitPointerEvent(); event.changes.forEach { it.consume() } } while (event.changes.any { it.pressed }) }

@Composable
private fun TypeField(onSend: (String) -> Unit, modifier: Modifier) {
    var text by rememberSaveable { mutableStateOf("") }
    val focus = LocalFocusManager.current
    val send = {
        if (text.isNotBlank()) {
            onSend(text.trim())
            text = ""
            focus.clearFocus()
        }
    }
    TextField(
        text, { text = it }, modifier.padding(vertical = 12.dp),
        placeholder = { Text(stringResource(R.string.or_type)) }, shape = CircleShape, maxLines = 4,
        trailingIcon = {
            if (text.isNotBlank()) FilledIconButton(send, Modifier.padding(end = 4.dp)) { Icon(painterResource(R.drawable.ic_send), stringResource(R.string.send)) }
        },
        keyboardOptions = KeyboardOptions(KeyboardCapitalization.Sentences, imeAction = ImeAction.Send),
        keyboardActions = KeyboardActions(onSend = { send() }),
        colors = TextFieldDefaults.colors(focusedContainerColor = MaterialTheme.colorScheme.surfaceContainer,
            unfocusedContainerColor = MaterialTheme.colorScheme.surfaceContainer, focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent),
    )
}

// MARK: Pair

@Composable
private fun Pair(ui: Ui, phone: Phone, link: String, onLink: (String) -> Unit, onPaired: () -> Unit, onHelp: () -> Unit) {
    val scope = rememberCoroutineScope()
    var problem by remember { mutableStateOf<String?>(null) }
    var isConnecting by remember { mutableStateOf(false) }
    var practicing by remember { mutableStateOf(false) }
    if (practicing) Practice { practicing = false }
    val scan = rememberLauncherForActivityResult(ScanContract()) { result -> result.contents?.let { onLink(it); problem = null } }
    val found = PairingLink.find(link)
    val clipboard = LocalContext.current.getSystemService(android.content.ClipboardManager::class.java)
    BackHandler(link.isNotEmpty() && ui.macName != null) { onLink("") }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(vertical = 32.dp), Arrangement.spacedBy(20.dp)) {
        Image(painterResource(R.drawable.logo), null, Modifier.size(88.dp))
        Text(stringResource(R.string.pair_title), Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
        if (ui.macName == null) TextButton({ practicing = true }) { Text(stringResource(R.string.practice_title)) }
        ui.notice?.let { Notice(it, null) }
        listOf(
            stringResource(R.string.pair_step_1, BuildConfig.NAME),
            stringResource(R.string.pair_step_2),
            stringResource(R.string.pair_step_3),
        ).forEachIndexed { i, step ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(32.dp).background(MaterialTheme.colorScheme.primaryContainer, CircleShape), Alignment.Center) {
                    Text("${i + 1}", color = MaterialTheme.colorScheme.onPrimaryContainer, style = MaterialTheme.typography.labelLarge)
                }
                Text(step, Modifier.padding(start = 16.dp), style = MaterialTheme.typography.bodyLarge)
            }
        }
        Button({ scan.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE).setBeepEnabled(false).setOrientationLocked(false).setPrompt("")) },
            Modifier.fillMaxWidth().heightIn(min = 56.dp), enabled = !isConnecting) { Text(stringResource(R.string.scan), style = MaterialTheme.typography.titleMedium) }
        OutlinedTextField(
            link, { onLink(it); problem = null }, Modifier.fillMaxWidth(), label = { Text(stringResource(R.string.pair_link)) }, singleLine = true, shape = RoundedCornerShape(16.dp),
            isError = problem != null || (link.isNotEmpty() && found == null),
            supportingText = {
                Text(problem ?: when {
                    link.isEmpty() -> stringResource(R.string.pair_once)
                    found == null -> stringResource(R.string.pair_wrong_link, BuildConfig.NAME)
                    ui.macName != null -> stringResource(R.string.pair_instead, found.host.ifEmpty { stringResource(R.string.pair_this_mac) }, ui.macName)
                    else -> stringResource(R.string.pair_to, found.host.ifEmpty { stringResource(R.string.pair_this_mac) })
                }, Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            },
        )
        Text(stringResource(R.string.pair_tailscale), color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
        Text(stringResource(R.string.disclosure))
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            FilledTonalButton({ clipboard.primaryClip?.getItemAt(0)?.text?.let { onLink(it.toString().trim()); problem = null } },
                Modifier.weight(1f).heightIn(min = 56.dp)) { Text(stringResource(R.string.paste), style = MaterialTheme.typography.titleMedium) }
            Button({
                isConnecting = true
                scope.launch {
                    problem = found?.let { phone.pair(it) }
                    isConnecting = false
                    if (problem == null) onPaired()
                }
            }, Modifier.weight(1f).heightIn(min = 56.dp), enabled = found != null && !isConnecting) {
                Text(stringResource(if (isConnecting) R.string.connecting else R.string.agree_connect), style = MaterialTheme.typography.titleMedium)
            }
        }
        TextButton(onHelp) { Text(stringResource(R.string.help)) }
    }
}

/** Runs the normal confirmation parser locally, without a Mac or a permission request. */
@Composable
private fun Practice(close: () -> Unit) {
    var words by remember { mutableStateOf("") }
    var checked by remember { mutableStateOf(false) }
    AlertDialog(onDismissRequest = close, title = { Text(stringResource(R.string.practice_offline)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), Arrangement.spacedBy(12.dp)) {
                Text(stringResource(R.string.practice_intro))
                Text(stringResource(R.string.practice_question))
                OutlinedTextField(words, { words = it; checked = false },
                    label = { Text(stringResource(R.string.practice_hint)) }, singleLine = true)
                if (checked) Text(stringResource(when (yesOrNo(words)) {
                    true -> R.string.practice_yes
                    false -> R.string.practice_no
                    null -> R.string.practice_unknown
                }), Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            }
        },
        confirmButton = { TextButton({ checked = true }, enabled = words.isNotEmpty()) { Text(stringResource(R.string.practice_check)) } },
        dismissButton = { TextButton(close) { Text(stringResource(R.string.back)) } })
}
