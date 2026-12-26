package local.aurafall.phone

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledIconButton
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilledTonalIconButton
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch

@Composable
fun Aurafall(
    ui: Ui, phone: Phone, link: String, onLink: (String) -> Unit, onPaired: () -> Unit, onTalk: () -> Unit, onTurnOff: () -> Unit,
) {
    var showsHelp by rememberSaveable { mutableStateOf(false) }
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
        Box(Modifier.safeDrawingPadding(), Alignment.TopCenter) {
            Box(Modifier.widthIn(max = 600.dp).padding(horizontal = 20.dp)) {
                when {
                    showsHelp -> Help { showsHelp = false }
                    ui.macName == null || link.isNotEmpty() -> Pair(ui, phone, link, onLink, onPaired) { showsHelp = true }
                    else -> Talk(ui, phone, onTalk, onHelp = { showsHelp = true }, onTurnOff)
                }
            }
        }
    }
}

// MARK: Talk

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Talk(ui: Ui, phone: Phone, onTalk: () -> Unit, onHelp: () -> Unit, onTurnOff: () -> Unit) = BoxWithConstraints {
    val isLow = maxHeight < 480.dp
    Column(Modifier.fillMaxSize()) {
        Header(ui, phone, onHelp, onTurnOff)
        Conversation(ui, phone, Modifier.weight(1f))
        Text(ui.status, Modifier.fillMaxWidth().padding(vertical = 8.dp).semantics { if (!ui.isListening) liveRegion = LiveRegionMode.Polite },   // or TalkBack talks into the recording
            color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center, style = MaterialTheme.typography.titleMedium, maxLines = 2)
        val showsButton = !WindowInsets.isImeVisible
        if (showsButton && !isLow) Row(Modifier.fillMaxWidth(), Arrangement.Center, Alignment.CenterVertically) {
            Box(Modifier.size(56.dp))   // keeps the big button in the middle
            TalkButton(ui, 112, onTalk)
            StopButton(ui, phone::stop)
        }
        Row(verticalAlignment = Alignment.CenterVertically) {
            TypeField(phone::type, Modifier.weight(1f))
            if (showsButton && isLow) {
                TalkButton(ui, 64, onTalk)
                StopButton(ui, phone::stop)
            }
        }
    }
}

@Composable
private fun StopButton(ui: Ui, onStop: () -> Unit) = Box(Modifier.size(56.dp)) {
    if (ui.canStop) FilledTonalIconButton(onStop, Modifier.size(56.dp)) {
        Icon(painterResource(R.drawable.ic_stop), "Stop everything", Modifier.size(28.dp))
    }
}

@Composable
private fun Header(ui: Ui, phone: Phone, onHelp: () -> Unit, onTurnOff: () -> Unit) {
    var showsMenu by remember { mutableStateOf(false) }
    var asksToRemove by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Image(painterResource(R.drawable.logo), null, Modifier.size(36.dp))
        Column(Modifier.weight(1f).padding(start = 12.dp).semantics(mergeDescendants = true) {}) {
            Text(ui.macName.orEmpty(), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, maxLines = 1)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(8.dp).background(if (ui.isConnected) Color(0xFF2E9E5B) else MaterialTheme.colorScheme.outline, CircleShape))
                Text(if (ui.isConnected) "Connected" else "Not connected", Modifier.padding(start = 6.dp),
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
            }
        }
        Box {
            IconButton({ showsMenu = true }) { Icon(painterResource(R.drawable.ic_more), "More") }
            DropdownMenu(showsMenu, { showsMenu = false }) {
                DropdownMenuItem({ Text("Help") }, { showsMenu = false; onHelp() })
                DropdownMenuItem({ Text("Turn off") }, { showsMenu = false; onTurnOff() })
                DropdownMenuItem({ Text("Remove this Mac") }, { showsMenu = false; asksToRemove = true })
            }
        }
    }
    if (asksToRemove) AlertDialog(
        onDismissRequest = { asksToRemove = false },
        title = { Text("Remove ${ui.macName}?") },
        text = { Text("This phone can't talk to it any more until you scan a new code.") },
        confirmButton = { TextButton({ asksToRemove = false; phone.unpair() }) { Text("Remove") } },
        dismissButton = { TextButton({ asksToRemove = false }) { Text("Cancel") } },
    )
}

@Composable
private fun Conversation(ui: Ui, phone: Phone, modifier: Modifier) = Column(
    modifier.fillMaxWidth().verticalScroll(rememberScrollState()).animateContentSize().padding(vertical = 20.dp), Arrangement.spacedBy(16.dp),
) {
    val state = ui.state
    val reply = state?.question ?: state?.reply
    ui.notice?.let { Notice(it, ui.unsent?.let { phone::sendAgain }) }
    if (state?.heard == null && reply == null && state?.confirm == null && ui.notice == null) {
        Text("What should your Mac do?", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
        Text("Press the button here or on your headphones, then say it. It also works while this phone is locked.",
            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
    }
    state?.heard?.let {
        Text("“$it”", Modifier.clearAndSetSemantics { contentDescription = "You said: $it" },
            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.titleLarge)
    }
    state?.confirm?.let { confirm ->
        Surface(color = MaterialTheme.colorScheme.primaryContainer, contentColor = MaterialTheme.colorScheme.onPrimaryContainer, shape = RoundedCornerShape(28.dp)) {
            Column(Modifier.fillMaxWidth().padding(20.dp), Arrangement.spacedBy(16.dp)) {
                Text("${confirm.what.trimEnd('.')}?", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    FilledTonalButton({ phone.decide(confirm, false) }, Modifier.weight(1f).heightIn(min = 56.dp)) { Text("No", style = MaterialTheme.typography.titleMedium) }
                    Button({ phone.decide(confirm, true) }, Modifier.weight(1f).heightIn(min = 56.dp)) { Text("Yes", style = MaterialTheme.typography.titleMedium) }
                }
            }
        }
    }
    if (state?.confirm == null) {
        reply?.let {
            Text(it, style = if (it.length < 140) MaterialTheme.typography.headlineSmall else MaterialTheme.typography.bodyLarge)
        }
        if (state?.phase == "thinking" || state?.phase == "acting") CircularProgressIndicator(Modifier.size(28.dp), strokeWidth = 3.dp)
    }
}

@Composable
private fun Notice(text: String, onSendAgain: (() -> Unit)?) =
    Surface(color = MaterialTheme.colorScheme.secondaryContainer, contentColor = MaterialTheme.colorScheme.onSecondaryContainer, shape = RoundedCornerShape(20.dp)) {
        Column(Modifier.fillMaxWidth().padding(16.dp), Arrangement.spacedBy(12.dp)) {
            Text(text, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.bodyLarge)
            onSendAgain?.let { Button(it, Modifier.heightIn(min = 48.dp)) { Text("Send again") } }
        }
    }

@Composable
private fun TalkButton(ui: Ui, size: Int, onTalk: () -> Unit) {
    val loudness by animateFloatAsState(if (ui.isListening) 1.08f + (ui.level / 4_000).coerceIn(0.0, 1.0).toFloat() * 0.3f else 1f, label = "halo")
    Box(Modifier.size((size * 1.5f).dp), Alignment.Center) {
        Box(Modifier.size((size + 8).dp).scale(loudness).background(MaterialTheme.colorScheme.primary.copy(alpha = 0.22f), CircleShape))
        Box(
            Modifier.size(size.dp).clip(CircleShape).background(MaterialTheme.colorScheme.primary)
                .clickable(role = Role.Button, onClickLabel = if (ui.isListening) "send" else "talk", onClick = onTalk)
                .semantics { contentDescription = if (ui.isListening) "Finish talking" else "Talk" },
            Alignment.Center,
        ) {
            Icon(painterResource(if (ui.isListening) R.drawable.ic_send else R.drawable.ic_mic), null,
                Modifier.size((size * 0.4f).dp), tint = MaterialTheme.colorScheme.onPrimary)
        }
    }
}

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
        placeholder = { Text("Or type it") }, shape = CircleShape, maxLines = 4,
        trailingIcon = {
            if (text.isNotBlank()) FilledIconButton(send, Modifier.padding(end = 4.dp)) { Icon(painterResource(R.drawable.ic_send), "Send") }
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
    val found = PairingLink.find(link)
    val clipboard = LocalContext.current.getSystemService(android.content.ClipboardManager::class.java)
    BackHandler(link.isNotEmpty() && ui.macName != null) { onLink("") }
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(vertical = 32.dp), Arrangement.spacedBy(20.dp)) {
        Image(painterResource(R.drawable.logo), null, Modifier.size(88.dp))
        Text("Connect to your Mac", Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.SemiBold)
        ui.notice?.let { Notice(it, null) }
        listOf(
            "Turn on Tailscale on this phone and on your Mac, with the same account.",
            "On the Mac, open Aurafall's Settings › Phone, switch it on and click “Show a code”.",
            "Scan it with this phone's camera and choose “Open in the app”. Or copy the link without opening it, and paste it here.",
        ).forEachIndexed { i, step ->
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(32.dp).background(MaterialTheme.colorScheme.primaryContainer, CircleShape), Alignment.Center) {
                    Text("${i + 1}", color = MaterialTheme.colorScheme.onPrimaryContainer, style = MaterialTheme.typography.labelLarge)
                }
                Text(step, Modifier.padding(start = 16.dp), style = MaterialTheme.typography.bodyLarge)
            }
        }
        OutlinedTextField(
            link, { onLink(it); problem = null }, Modifier.fillMaxWidth(), label = { Text("Link from your Mac") }, singleLine = true, shape = RoundedCornerShape(16.dp),
            isError = problem != null || (link.isNotEmpty() && found == null),
            supportingText = {
                Text(problem ?: when {
                    link.isEmpty() -> "The code works once, for 5 minutes."
                    found == null -> "This isn't a link from Aurafall. It ends in #pair= and a code."
                    ui.macName != null -> "Connects to ${found.host} instead of ${ui.macName}. Only go on if you just made this code yourself."
                    else -> "Connects to ${found.host}. Only go on if you just made this code yourself."
                }, Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            },
        )
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            FilledTonalButton({ clipboard.primaryClip?.getItemAt(0)?.text?.let { onLink(it.toString().trim()); problem = null } },
                Modifier.weight(1f).heightIn(min = 56.dp)) { Text("Paste", style = MaterialTheme.typography.titleMedium) }
            Button({
                isConnecting = true
                scope.launch {
                    problem = found?.let { phone.pair(it) }
                    isConnecting = false
                    if (problem == null) onPaired()
                }
            }, Modifier.weight(1f).heightIn(min = 56.dp), enabled = found != null && !isConnecting) {
                Text(if (isConnecting) "Connecting" else "Connect", style = MaterialTheme.typography.titleMedium)
            }
        }
        TextButton(onHelp) { Text("Help") }
    }
}
