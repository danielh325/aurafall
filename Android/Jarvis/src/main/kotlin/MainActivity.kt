package local.aurafall.phone

import android.Manifest
import android.content.Intent
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue

class MainActivity : ComponentActivity() {
    private var link by mutableStateOf("")
    private var isVisible = false

    /** Whatever the answer: without the microphone, typing still works. */
    private val permissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        startTalking()
        if (!phone.canRecord) phone.press()   // says what's missing
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) read(intent) else link = savedInstanceState.getString(LINK).orEmpty()
        setContent {
            val ui by phone.ui.collectAsState()
            AurafallTheme {
                Aurafall(ui, phone, link, onLink = { link = it }, onPaired = ::askThenStart,
                    onTalk = { if (phone.canRecord) phone.press() else askThenStart() }, onTurnOff = {
                    TalkService.turnOff(this)
                    finish()
                })
            }
        }
    }

    override fun onSaveInstanceState(state: Bundle) {
        super.onSaveInstanceState(state)
        state.putString(LINK, link)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        read(intent)
    }

    override fun onStart() {
        super.onStart()
        isVisible = true
        startTalking()
    }

    override fun onStop() {
        isVisible = false
        super.onStop()
    }

    /** A link only fills in the field: any web page can open one, so connecting takes a tap. */
    private fun read(intent: Intent) {
        val text = if (intent.action == Intent.ACTION_SEND) intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString() else intent.dataString
        if (text != null && PairingLink.find(text)?.let(phone::isUsed) != true) link = text
    }

    private fun askThenStart() {
        link = ""
        permissions.launch(listOfNotNull(Manifest.permission.RECORD_AUDIO,
            if (Build.VERSION.SDK_INT >= 33) Manifest.permission.POST_NOTIFICATIONS else null).toTypedArray())
    }

    private fun startTalking() { if (isVisible && phone.ui.value.macName != null) TalkService.start(this) }

    private companion object { const val LINK = "link" }
}
