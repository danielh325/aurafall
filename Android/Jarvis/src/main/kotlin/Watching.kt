package local.aurafall.phone

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.SurfaceTexture
import android.os.Build
import android.view.Surface
import android.view.TextureView
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalResources
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.unit.toSize
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Where the picture is, in a frame of [frame] that it fills without distortion at [scale] 1. */
data class Zoom(val scale: Float = 1f, val offset: Offset = Offset.Zero) {
    /** Zooms around [at], measured from the middle of the frame, and moves by [pan]. The picture never leaves a gap that it could fill. */
    fun by(factor: Float, at: Offset, pan: Offset, frame: Size, picture: Size): Zoom {
        val new = (scale * factor).coerceIn(1f, MOST)
        val moved = at - (at - offset) * (new / scale) + pan
        val fit = minOf(frame.width / picture.width, frame.height / picture.height)
        val x = ((picture.width * fit * new - frame.width) / 2).coerceAtLeast(0f)
        val y = ((picture.height * fit * new - frame.height) / 2).coerceAtLeast(0f)
        return Zoom(new, Offset(moved.x.coerceIn(-x, x), moved.y.coerceIn(-y, y)))
    }
    companion object { const val MOST = 6f; const val DOUBLE_TAP = 2.5f }
}

/** The Mac's screen as it changes, for as long as this is open and the phone is in use. Nothing of it is stored. */
@Composable
fun Watching(ui: Ui, phone: Phone, onTalk: () -> Unit, onBack: () -> Unit) {
    var picture by remember { mutableStateOf<Bitmap?>(null) }
    var why by remember { mutableStateOf<String?>(null) }
    var isOver by remember { mutableStateOf(false) }
    var round by remember { mutableIntStateOf(0) }
    var touchedAt by remember { mutableIntStateOf(0) }
    var showsControls by remember { mutableStateOf(true) }
    val pausedText = stringResource(R.string.still_watching)
    val busyText = stringResource(R.string.scroll_later)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val captions by phone.captions.collectAsState()
    var trouble by remember { mutableStateOf<String?>(null) }
    var troubles by remember { mutableIntStateOf(0) }
    BackHandler(onBack = onBack)
    KeepPrivate(isOver)

    // Without Tailscale it is a video; if that way fails, the pictures below take over.
    var isFilm by remember(round) { mutableStateOf(phone.films) }
    var film by remember(round) { mutableStateOf<Size?>(null) }
    var isFilmShown by remember(round) { mutableStateOf(false) }
    val lifecycleState by lifecycle.currentStateFlow.collectAsState()
    var scrolled by remember { mutableStateOf<Int?>(null) }   // what the picture is the first to show
    val wasFilm by rememberUpdatedState(isFilm)
    DisposableEffect(Unit) { onDispose { phone.stoppedWatching(wasFilm) } }
    LaunchedEffect(scrolled) { scrolled?.let { withFrameNanos { }; withFrameNanos { }; phone.sawScroll(it, isVideo = false) } }   // drawn in the first, seen by the second
    LaunchedEffect(troubles) { delay(NOTICE_MS); trouble = null }

    LaunchedEffect(round, isFilm, isOver) {
        if (!isFilm && !isOver) lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            try {
                phone.watch().collect { new ->
                    new.picture?.let { file ->
                        withContext(Dispatchers.Default) { BitmapFactory.decodeByteArray(file.file, 0, file.file.size) }?.let { picture = it; if (file.scroll != null) scrolled = file.scroll }
                    }
                    why = new.why
                    isOver = new.isOver
                }
            } finally { if (!isOver) picture = null }   // the app was left or the phone locked: nobody finds the picture here later
        }
    }
    LaunchedEffect(touchedAt, round) {   // somebody put the phone down
        delay(UNTOUCHED_MS)
        why = pausedText
        isOver = true
    }
    if (isOver) LaunchedEffect(Unit) { picture = null }

    Box(Modifier.fillMaxSize().background(Color.Black).pointerInput(Unit) {
        awaitPointerEventScope { while (true) { awaitPointerEvent(PointerEventPass.Initial); if (!isOver) touchedAt++ } }
    }) {
        val shown = picture
        val hasPicture = if (isFilm) isFilmShown else shown != null
        val glass = rememberGlass()
        Box(Modifier.fillMaxSize().then(glass.behind).background(Color.Black)) {
            val title = stringResource(R.string.screen_of, ui.macName.orEmpty())
            if (isFilm) {
                // Nobody finds the picture here once the app was left or the phone locked.
                if (!isOver && lifecycleState.isAtLeast(Lifecycle.State.STARTED)) Zoomable(film ?: Size(16f, 10f), { showsControls = !showsControls }) { moved ->
                    Box(Modifier.fillMaxSize().then(moved), Alignment.Center) {
                        val size = film ?: Size(16f, 10f)
                        Film(phone, Modifier.aspectRatio(size.width / size.height).semantics { contentDescription = title }, onSize = { film = it }, onEnd = { isFilm = false }) { new ->
                            isFilmShown = new == null
                            why = new?.why
                            isOver = new?.isOver == true
                        }
                    }
                }
            } else if (shown != null && !isOver) Zoomable(Size(shown.width.toFloat(), shown.height.toFloat()), { showsControls = !showsControls }) { moved ->
                Image(shown.asImageBitmap(), title, Modifier.fillMaxSize().then(moved), contentScale = ContentScale.Fit)
            }
        }
        Column(Modifier.align(Alignment.Center).padding(32.dp).widthIn(max = 420.dp), Arrangement.spacedBy(20.dp), Alignment.CenterHorizontally) {
            val text = why ?: if (!hasPicture) stringResource(R.string.screen_coming) else null
            if (why == null && !hasPicture) CircularProgressIndicator(color = Color.White)
            text?.let {
                Text(it, Modifier.glass(glass, RoundedCornerShape(22.dp), tint = 0.55f).padding(18.dp, 13.dp).semantics { liveRegion = LiveRegionMode.Polite },
                    color = Color.White, textAlign = TextAlign.Center, style = MaterialTheme.typography.titleMedium)
            }
            if (isOver) Button({ isOver = false; why = null; round++ }) { Text(stringResource(R.string.look_again)) }
        }
        Column(Modifier.fillMaxSize().safeDrawingPadding(), Arrangement.SpaceBetween, Alignment.CenterHorizontally) {
            Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                if (showsControls || !hasPicture) {
                    RoundGlass(glass, 48, R.drawable.ic_back, stringResource(R.string.back), onClick = onBack)
                    Spacer(Modifier.weight(1f))
                    CaptionSwitch(glass, captions, phone::showCaptions)
                }
            }
            // A question that waits for a yes is always there, whatever is hidden.
            val confirm = ui.state?.confirm
            val scrolls = showsControls && hasPicture && !isOver && confirm == null
            val texts = LocalResources.current
            val told = trouble ?: notice(ui) ?: if (!ui.isConnected || ui.isRetrying) ui.status { texts.getString(it, BuildConfig.NAME) } else ""
            Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
                if (confirm != null) Question(glass, confirm, ui.state.lang, phone)
                Box(Modifier.fillMaxWidth()) {
                    // In the middle of the screen and as far down as the button that talks, without ever touching what is at the side.
                    Column(Modifier.align(Alignment.BottomCenter).padding(horizontal = SIDE.dp).padding(bottom = 6.dp), Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
                        if (told.isNotEmpty() && (showsControls || ui.isListening)) Text(told, Modifier.widthIn(max = 300.dp).glass(glass, RoundedCornerShape(16.dp), tint = 0.7f).padding(12.dp, 6.dp),
                            color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodySmall)
                        val size by phone.captionSize.collectAsState()
                        FadingCaptions(glass, if (captions && !isOver) caption(ui) else null, ui.saying != null, ui.state?.question != null, size)
                    }
                    val step by phone.scrollSize.collectAsState()
                    Column(Modifier.align(Alignment.BottomEnd).padding(end = 4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        if (showsControls) LanguageButton(glass, phone)
                        if (scrolls) ScrollButtons(glass, isOn = ui.isConnected && ui.state?.isWorking != true) { way ->
                            if (way == null) { trouble = busyText; troubles++ } else phone.scroll(way * step.scroll) { trouble = it; troubles++ }
                        }
                        // Small and in the corner, as what the Mac shows in the middle matters more.
                        if (showsControls || ui.isListening) TalkButton(ui, phone, 40, onTalk, face = Modifier.glass(glass, CircleShape, color = if (ui.glows || ui.tapStops) MaterialTheme.colorScheme.primary else Color.Gray))
                    }
                }
            }
        }
    }
}

/** What there is to tell, for as long as it takes to read. */
@Composable
private fun notice(ui: Ui): String? {
    var notice by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(ui.notice) {
        notice = ui.notice
        delay(NOTICE_MS)
        notice = null
    }
    return notice
}

/** Only for a Mac that can't tell languages apart. */
@Composable
private fun LanguageButton(glass: Glass, phone: Phone) {
    val spoken by phone.language.collectAsState()
    val isAuto by phone.isLanguageAuto.collectAsState()
    if (isAuto) return
    val choose = stringResource(R.string.language) + ": " + stringResource(spoken.title)
    Box(Modifier.padding(bottom = 8.dp).size(40.dp).glass(glass, CircleShape).clickable(role = Role.Button) { phone.speak(spoken.next) }.semantics { contentDescription = choose }, Alignment.Center) {
        Text(spoken.short, Modifier.clearAndSetSemantics {}, color = Color.White, fontWeight = FontWeight.SemiBold, maxLines = 1, softWrap = false, style = MaterialTheme.typography.labelLarge)
    }
}

/** The captions until some time after the last word, or until they can have been read. A question stays, and so does what somebody has opened. "CC" off and on brings them back. */
@Composable
private fun FadingCaptions(glass: Glass, caption: Caption?, isSaying: Boolean, isQuestion: Boolean, size: LiveSize) {
    var isGone by remember { mutableStateOf(false) }
    var isOpen by remember { mutableStateOf(false) }
    var heard by remember { mutableStateOf(false) }
    var last by remember { mutableStateOf<Caption?>(null) }
    LaunchedEffect(caption?.text) { heard = false; isOpen = false }
    LaunchedEffect(caption?.text, isSaying, isQuestion, isOpen) {
        if (caption == null) return@LaunchedEffect
        isGone = false
        if (isSaying) heard = true
        if (isSaying || isQuestion || isOpen) return@LaunchedEffect
        delay(lingers(caption.text, heard))
        isGone = true
    }
    if (caption != null) last = caption   // what fades out is still there
    AnimatedVisibility(caption != null && !isGone, enter = fadeIn(), exit = fadeOut(tween(if (isGone) FADE_MS else 150))) { last?.let { Captions(glass, it, isOpen, size) { isOpen = !isOpen } } }
}

/** Up and down for the Mac's active window, just above the button that talks. Dimmed while the Mac works: then a tap gives null, as what the Mac is about to click would move away. */
@Composable
private fun ScrollButtons(glass: Glass, isOn: Boolean, onScroll: (way: Int?) -> Unit) = Column(Modifier.alpha(if (isOn) 1f else 0.4f), Arrangement.spacedBy(8.dp)) {
    RoundGlass(glass, 48, R.drawable.ic_up, stringResource(R.string.scroll_up), tint = 0.7f) { onScroll(if (isOn) -1 else null) }
    RoundGlass(glass, 48, R.drawable.ic_down, stringResource(R.string.scroll_down), tint = 0.7f) { onScroll(if (isOn) 1 else null) }
}

@Composable
private fun CaptionSwitch(glass: Glass, isOn: Boolean, onChange: (Boolean) -> Unit) {
    val title = stringResource(R.string.captions)
    Box(Modifier.size(48.dp).glass(glass, CircleShape, color = if (isOn) MaterialTheme.colorScheme.primary else null).toggleable(isOn, role = Role.Switch, onValueChange = onChange)
        .semantics { contentDescription = title }, Alignment.Center) {
        Text("CC", Modifier.clearAndSetSemantics { }, color = Color.White, fontWeight = FontWeight.Bold, style = MaterialTheme.typography.labelLarge)
    }
}

/** A few lines that follow what is being said. A tap opens them, so that a long reply can be read, and closes them again. */
@Composable
private fun Captions(glass: Glass, caption: Caption, isOpen: Boolean, size: LiveSize, onOpen: () -> Unit) {
    var layout by remember { mutableStateOf<TextLayoutResult?>(null) }
    val scroll = rememberScrollState()
    val screen = LocalConfiguration.current
    val isLow = screen.screenHeightDp < 480
    val style = MaterialTheme.typography.bodyLarge.copy(fontSize = size.text.sp, lineHeight = (size.text * 1.4f).sp)
    val line = with(LocalDensity.current) { style.lineHeight.toDp() }
    val now = caption.now
    // A long sentence gets more lines, so that all of it can be read while it is said.
    val needed = layout?.takeIf { now != null && it.layoutInput.text.length > now.last }?.let { it.getLineForOffset(now!!.last) - it.getLineForOffset(now.first) + 1 } ?: 0
    val most = if (isOpen) (screen.screenHeightDp * 0.45f).dp else line * needed.coerceIn(if (isLow) 2 else 3, if (isLow) 3 else 6)
    LaunchedEffect(now, layout, isOpen) {
        val shown = layout ?: return@LaunchedEffect
        if (!isOpen && now == null) scroll.animateScrollTo(0)   // to be read from the beginning
        else if (!isOpen && now != null && shown.layoutInput.text.length > now.last) scroll.animateScrollTo(shown.getLineTop(shown.getLineForOffset(now.first)).toInt())
    }
    val words = buildAnnotatedString {
        append(caption.text)
        if (now != null) {   // what isn't being said steps back
            val dim = SpanStyle(Color.White.copy(alpha = 0.7f))
            addStyle(dim, 0, now.first)
            addStyle(dim, now.last + 1, caption.text.length)
        }
    }
    val action = stringResource(if (isOpen) R.string.captions_less else R.string.captions_more)
    Box(Modifier.widthIn(max = 640.dp).glass(glass, RoundedCornerShape(16.dp), tint = 0.82f).clickable(onClickLabel = action, onClick = onOpen).padding(14.dp, 10.dp)) {
        Text(words, Modifier.heightIn(max = most).verticalScroll(scroll), color = Color.White, style = style, onTextLayout = { layout = it })
    }
}

/** What waits for a yes. Its buttons are solid, as they have to be read on anything. */
@Composable
private fun Question(glass: Glass, confirm: Confirm, lang: Lang, phone: Phone) = Column(
    Modifier.widthIn(max = 520.dp).fillMaxWidth().padding(horizontal = 16.dp).glass(glass, RoundedCornerShape(28.dp), tint = 0.55f).padding(20.dp), Arrangement.spacedBy(16.dp),
) {
    Text(Narrator.question(confirm, lang), Modifier.heightIn(max = 180.dp).verticalScroll(rememberScrollState()), color = Color.White, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
    confirm.secondsLeft?.let { Text(stringResource(R.string.goes_ahead, it), color = Color.White, style = MaterialTheme.typography.bodyLarge) }
    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Button({ phone.decide(confirm, false) }, Modifier.weight(1f).heightIn(min = 54.dp), colors = ButtonDefaults.buttonColors(Color(0xFFF3E7E1), Color(0xFF241A16))) { Text(stringResource(R.string.no), style = MaterialTheme.typography.titleMedium) }
        Button({ phone.decide(confirm, true) }, Modifier.weight(1f).heightIn(min = 54.dp), enabled = isSeen(confirm)) { Text(stringResource(R.string.yes), style = MaterialTheme.typography.titleMedium) }
    }
}

@Composable
private fun RoundGlass(glass: Glass, size: Int, icon: Int, title: String, tint: Float = 0.45f, onClick: () -> Unit) =
    Box(Modifier.size(size.dp).glass(glass, CircleShape, tint).clickable(onClickLabel = title, role = Role.Button, onClick = onClick), Alignment.Center) {
        Icon(painterResource(icon), title, Modifier.size((size * 0.46f).dp), tint = Color.White)
    }

/** Shows something as large as [size] that can be zoomed and moved with two fingers. */
@Composable
private fun Zoomable(size: Size, onTap: () -> Unit, content: @Composable (Modifier) -> Unit) {
    var zoom by remember { mutableStateOf(Zoom()) }
    var frame by remember { mutableStateOf(Size.Zero) }
    val tapped by rememberUpdatedState(onTap)
    Box(Modifier.fillMaxSize().clipToBounds().onSizeChanged { frame = it.toSize(); zoom = zoom.by(1f, Offset.Zero, Offset.Zero, frame, size) }
        .pointerInput(size) { detectTransformGestures { at, pan, factor, _ -> zoom = zoom.by(factor, at - Offset(frame.width / 2, frame.height / 2), pan, frame, size) } }
        .pointerInput(size) {
            detectTapGestures(onTap = { tapped() }, onDoubleTap = { at ->
                zoom = if (zoom.scale > 1.05f) Zoom() else zoom.by(Zoom.DOUBLE_TAP, at - Offset(frame.width / 2, frame.height / 2), Offset.Zero, frame, size)
            })
        }) {
        content(Modifier.graphicsLayer { scaleX = zoom.scale; scaleY = zoom.scale; translationX = zoom.offset.x; translationY = zoom.offset.y })
    }
}

private class Scrolled { @Volatile var id: Int? = null }

/** The Mac's screen as video, for as long as this is shown. [onChange] hears why there is no picture, null once there is one; [onEnd], that it doesn't come this way any more. */
@Composable
private fun Film(phone: Phone, modifier: Modifier, onSize: (Size) -> Unit, onEnd: () -> Unit, onChange: (Watched?) -> Unit) {
    val changed by rememberUpdatedState(onChange)
    val ended by rememberUpdatedState(onEnd)
    val sized by rememberUpdatedState(onSize)
    AndroidView({ context ->
        TextureView(context).apply {
            surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                private val scrolled = Scrolled()
                private var scope = MainScope()
                override fun onSurfaceTextureAvailable(texture: SurfaceTexture, width: Int, height: Int) {
                    scope = MainScope()
                    scope.launch {
                        val surface = Surface(texture)
                        val player = Player(surface) { w, h -> post { sized(Size(w.toFloat(), h.toFloat())) } }
                        var isOver = false
                        try { phone.film(player, { scrolled.id = it }) { isOver = it?.isOver == true; changed(it) } } finally {   // first the decoder lets go of the surface, then it can go
                            player.close()
                            surface.release()
                            if (!isActive) texture.release()
                        }
                        if (!isOver) ended()
                    }
                }
                override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
                    scope.cancel()
                    return false
                }
                override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, width: Int, height: Int) { }
                override fun onSurfaceTextureUpdated(texture: SurfaceTexture) { scrolled.id?.let { scrolled.id = null; phone.sawScroll(it, isVideo = true) } }
            }
        }
    }, modifier)
}

/** The phone stays on until it is over, and the list of recent apps doesn't show the Mac's screen. */
@Composable
private fun KeepPrivate(isOver: Boolean) {
    val view = LocalView.current
    val activity = LocalActivity.current
    DisposableEffect(isOver) {
        view.keepScreenOn = !isOver
        onDispose { view.keepScreenOn = false }
    }
    DisposableEffect(Unit) {
        if (Build.VERSION.SDK_INT >= 33) activity?.setRecentsScreenshotEnabled(false) else activity?.window?.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        onDispose {
            if (Build.VERSION.SDK_INT >= 33) activity?.setRecentsScreenshotEnabled(true) else activity?.window?.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }
}

private const val UNTOUCHED_MS = 600_000L
private const val NOTICE_MS = 7_000L
private const val FADE_MS = 900
/** As wide as the buttons at the side with some room, in dp. On the other side as well, so that the captions are in the middle. */
private const val SIDE = 68
