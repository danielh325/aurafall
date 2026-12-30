package local.aurafall.phone

import android.annotation.SuppressLint
import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.provider.Settings
import android.text.TextUtils
import android.util.Log
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.abs

/**
 * The bar over other apps while "Hey Jarvis" is on: small when it only waits for the name, wide while it listens. A tap begins or ends the conversation, holding
 * it talks for as long as it is held, and it can be dragged. Android keeps it off the lock screen.
 */
@SuppressLint("ClickableViewAccessibility", "ViewConstructor")   // a click does what a tap does
class FloatingBar(private val context: Context, private val phone: Phone) {
    private val windows = context.getSystemService(WindowManager::class.java)
    private val prefs = context.getSharedPreferences("bar", Context.MODE_PRIVATE)
    private val density = context.resources.displayMetrics.density
    private fun dp(value: Int) = (value * density).toInt()

    private val place = WindowManager.LayoutParams(
        WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE, PixelFormat.TRANSLUCENT).apply {
        gravity = Gravity.TOP or Gravity.CENTER_HORIZONTAL   // so that it grows to both sides
        x = prefs.getInt("x", 0)
        y = prefs.getInt("y", dp(8))
        title = context.words(R.string.app_name)
    }
    private val glass = GradientDrawable().apply { cornerRadius = dp(26).toFloat() }
    private val text = TextView(context).apply {
        setTextColor(Color.WHITE)
        textSize = 15f
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        maxWidth = dp(230)
        setPadding(dp(10), 0, dp(6), 0)
    }
    private val icon = ImageView(context).apply {
        setImageResource(R.drawable.ic_name)
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private val bar = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        gravity = Gravity.CENTER
        background = glass
        minimumHeight = dp(52)
        minimumWidth = dp(52)
        setPadding(dp(14), 0, dp(14), 0)
        addView(icon, LinearLayout.LayoutParams(dp(24), dp(24)))
        addView(text)
        isClickable = true
        setOnClickListener { phone.tap() }
        setOnTouchListener(Finger())
    }
    private var isShown = false
    private var stops = false

    /** Null takes it away. */
    fun show(ui: Ui?) {
        if (ui == null || !Settings.canDrawOverlays(context)) return hide()
        val isOn = ui.glows
        val status = ui.status { context.words(it, BuildConfig.NAME) }
        val showsText = status.isNotEmpty()
        text.visibility = if (showsText) View.VISIBLE else View.GONE
        if (text.text != status) text.text = status
        bar.alpha = if (isOn || showsText) 1f else 0.72f
        glass.setColor(if (isOn) 0xF0231713.toInt() else 0xD9404040.toInt())
        // Glows while it listens, and more the louder somebody speaks.
        val glow = if (ui.isListening) 2 + (ui.level / 1_000).coerceIn(0.0, 3.0).toInt() else 2
        glass.setStroke(dp(if (isOn) glow else 1), if (isOn) CORAL else 0x55FFFFFF)
        if (stops != ui.tapStops) { stops = ui.tapStops; icon.setImageResource(if (stops) R.drawable.ic_stop else R.drawable.ic_name) }
        icon.imageTintList = ColorStateList.valueOf(if (isOn) CORAL else Color.LTGRAY)
        bar.contentDescription = "$status. " + context.words(if (ui.tapStops) R.string.stop_everything else if (ui.isActive) R.string.end_talk else R.string.begin_talk)
        if (!isShown) try {
            windows.addView(bar, place)
            isShown = true
        } catch (e: RuntimeException) { Log.w("Aurafall", "No floating bar", e) }   // some phones say it is allowed and refuse all the same
    }

    private fun hide() {
        if (!isShown) return
        isShown = false
        windows.removeView(bar)
    }

    private inner class Finger : View.OnTouchListener {
        private val slop = ViewConfiguration.get(context).scaledTouchSlop
        private var downX = 0f
        private var downY = 0f
        private var fromX = 0
        private var fromY = 0
        private var isDragged = false
        private var isHeld = false
        private var hasStarted = false
        private val hold = Runnable {
            isHeld = true
            bar.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            hasStarted = phone.touch()
        }

        override fun onTouch(view: View, event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.rawX; downY = event.rawY
                    fromX = place.x; fromY = place.y
                    isDragged = false; isHeld = false
                    bar.postDelayed(hold, HOLD_MS)
                }
                MotionEvent.ACTION_MOVE -> {
                    val x = event.rawX - downX
                    val y = event.rawY - downY
                    if (!isHeld && (isDragged || abs(x) > slop || abs(y) > slop)) {
                        isDragged = true
                        bar.removeCallbacks(hold)
                        val screen = windows.currentBounds()
                        val side = (screen.first - bar.width) / 2
                        place.x = (fromX + x.toInt()).coerceIn(-side.coerceAtLeast(0), side.coerceAtLeast(0))
                        place.y = (fromY + y.toInt()).coerceIn(0, (screen.second - bar.height * 2).coerceAtLeast(0))
                        if (isShown) windows.updateViewLayout(bar, place)
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    bar.removeCallbacks(hold)
                    when {
                        isHeld -> phone.letGo(hasStarted, wasHeld = true)
                        isDragged -> prefs.edit().putInt("x", place.x).putInt("y", place.y).apply()
                        event.actionMasked == MotionEvent.ACTION_UP -> bar.performClick()
                    }
                }
            }
            return true
        }
    }

    private fun WindowManager.currentBounds(): Pair<Int, Int> = context.resources.displayMetrics.let { it.widthPixels to it.heightPixels }

    private companion object { val CORAL = 0xFFFF8A5C.toInt() }
}
