package local.aurafall.phone

import java.io.IOException
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** A line on a page. A [type] this app doesn't know is left out. */
class SettingRow(val type: String, val title: String, val detail: String?, val value: Any?, val badge: String?)
class SettingSection(val title: String, val note: String?, val rows: List<SettingRow>)
class SettingPage(val id: String, val title: String, val detail: String, val sections: List<SettingSection>)

/** All settings of the Mac at one moment. The Mac describes them, so what it adds later is shown without a new app. */
class MacSettings(val seq: Long, val tag: String, val pages: List<SettingPage>) {
    companion object {
        private val ROWS = setOf("info", "note", "item")

        /** Something else than settings is a [JSONException]. */
        fun parse(json: JSONObject): MacSettings = MacSettings(json.getLong("seq"), json.getString("tag"),
            json.getJSONArray("pages").objects().map { page ->
                SettingPage(page.getString("id"), page.getString("title"), page.text("detail").orEmpty(), page.getJSONArray("sections").objects().map { s ->
                    SettingSection(s.text("title").orEmpty(), s.text("note"), s.getJSONArray("rows").objects().filter { it.optString("type") in ROWS }.map(::row))
                })
            })

        private fun row(r: JSONObject) = SettingRow(r.getString("type"), r.text("title").orEmpty(), r.text("detail"), r.opt("value").takeIf { it != JSONObject.NULL }, r.text("badge"))
        private fun JSONArray.objects() = (0 until length()).map(::getJSONObject)
    }
}

data class ControlsUi(
    val settings: MacSettings? = null,
    /** Otherwise they are shown as they were. */
    val isReachable: Boolean = false,
    /** The Mac's app is from before there were settings here. */
    val isTooOld: Boolean = false,
    val message: String? = null,
)

/** The Mac's settings on this phone. The Mac has the only real ones; this shows them. Runs on the main thread. */
class Controls(private val mac: () -> Mac?, private val language: () -> String) {
    private val state = MutableStateFlow(ControlsUi())
    val ui = state.asStateFlow()

    /** Another Mac, or none. */
    fun forget() { state.value = ControlsUi() }

    /** Keeps up with the Mac for as long as somebody looks. */
    suspend fun follow() {
        var wait = 500L
        var tag: String? = null   // the first answer comes at once, and shows that the Mac is there
        while (true) {
            val source = mac() ?: return
            try {
                val new = source.settings(tag, language())
                if (source !== mac()) return
                new?.let(::show)
                tag = state.value.settings?.tag
                state.update { it.copy(isReachable = true, isTooOld = false) }
                wait = 500
            } catch (e: Refused) {
                state.update { it.copy(isReachable = false, isTooOld = e.status == 404, message = if (e.status == 404) null else e.message) }
                return
            } catch (_: IOException) {
                tag = null
                state.update { it.copy(isReachable = false) }
                delay(wait)
                wait = (wait * 2).coerceAtMost(8_000)
            }
        }
    }

    /** Answers can overtake each other; the newest counts. */
    private fun show(new: MacSettings) = state.update { if (new.seq > (it.settings?.seq ?: 0)) it.copy(settings = new) else it }
}
