package local.aurafall.phone

import android.os.Build
import android.os.PowerManager
import androidx.compose.foundation.border
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.BlurEffect
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.TileMode
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.layer.GraphicsLayer
import androidx.compose.ui.graphics.layer.drawLayer
import androidx.compose.ui.graphics.rememberGraphicsLayer
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInRoot
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp

/** What lies behind glass: a drawing of it is kept, so that each piece can show its own part blurred. */
@Stable
class Glass(internal val layer: GraphicsLayer, internal val canBlur: Boolean) {
    internal var at by mutableStateOf(Offset.Zero)
    /** For whatever the glass lies on. */
    val behind = Modifier.onGloballyPositioned { at = it.positionInRoot() }.drawWithContent {
        layer.record { this@drawWithContent.drawContent() }
        drawLayer(layer)
    }
}

/** Android can only blur from version 12 on, and it costs power, so without it the glass is just darker. */
@Composable
fun rememberGlass(): Glass {
    val layer = rememberGraphicsLayer()
    val saves = LocalContext.current.getSystemService(PowerManager::class.java).isPowerSaveMode
    return remember(layer, saves) { Glass(layer, Build.VERSION.SDK_INT >= 31 && !saves) }
}

/**
 * A piece of clear, curved glass: what is behind it blurred, a little darker by [tint] so that white text can be read on anything, brighter at the top, and with a rim
 * that catches the light. [color] fills it, for something that is on.
 */
fun Modifier.glass(glass: Glass, shape: Shape, tint: Float = 0.45f, color: Color? = null): Modifier = composed {
    var at by remember { mutableStateOf(Offset.Zero) }
    val blurred = rememberGraphicsLayer()
    val dark = if (glass.canBlur) tint else (tint + 0.2f).coerceAtMost(maxOf(0.75f, tint))
    onGloballyPositioned { at = it.positionInRoot() }
        .clip(shape)
        .drawBehind {
            if (glass.canBlur) {
                val radius = 18.dp.toPx()
                blurred.renderEffect = BlurEffect(radius, radius, TileMode.Clamp)
                blurred.record { translate(glass.at.x - at.x, glass.at.y - at.y) { drawLayer(glass.layer) } }
                drawLayer(blurred)
            }
            drawRect(Color.Black, alpha = dark)
            color?.let { drawRect(it, alpha = 0.85f) }
            drawRect(Brush.verticalGradient(listOf(Color.White.copy(alpha = 0.20f), Color.White.copy(alpha = 0.06f))))
        }
        .border(1.dp, Brush.linearGradient(listOf(Color.White.copy(alpha = 0.65f), Color.White.copy(alpha = 0.12f), Color.White.copy(alpha = 0.35f))), shape)
}
