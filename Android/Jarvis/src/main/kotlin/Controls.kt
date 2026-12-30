package local.aurafall.phone

import android.os.SystemClock
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** One thing to choose. [value] goes back to the Mac as it came: text, a number, or true and false. */
data class Choice(val value: Any, val title: String)

/** When a change takes this phone's fingerprint or PIN first: only for switching on, or always. */
enum class OwnerCheck { ON, ALWAYS }

/** A button. [ask]: what is asked before. [form]: what is filled in before, beginning with [values]. [was]: what the Mac knows the present state by. */
class Deed(val what: String, val on: String, val title: String, val ask: String?, val isDanger: Boolean, val owner: OwnerCheck?, val form: String?, val values: Map<String, Any>, val was: String?)

/** A line on a page. What it is made of depends on [type], and a type this app doesn't know is left out. */
class SettingRow(
    val type: String, val key: String, val title: String, val detail: String?, val value: Any?, val isEnabled: Boolean, val owner: OwnerCheck?,
    val options: List<Choice>, val min: Double, val max: Double, val step: Double, val unit: String, val limit: Int, val hint: String?, val badge: String?, val deeds: List<Deed>,
) {
    fun needsOwner(new: Any) = owner == OwnerCheck.ALWAYS || owner == OwnerCheck.ON && new == true
    /** "1.2×" or "85%". */
    fun shown(number: Double) = if (unit == "%") "${Math.round(number * 100)}%" else "${(Math.round(number * 100) / 100.0).toString().removeSuffix(".0")}$unit"
    /** The nearest value there is. */
    fun snapped(number: Double) = if (step <= 0) number else (Math.round((min + Math.round((number - min) / step) * step) * 1000) / 1000.0).coerceIn(min, max)
}
class SettingSection(val title: String, val note: String?, val rows: List<SettingRow>)
class SettingPage(val id: String, val title: String, val detail: String, val sections: List<SettingSection>)

/** [shownWhen]: the answers to other fields with which this one is asked. */
class Field(val key: String, val type: String, val title: String, val hint: String?, val note: String?, val limit: Int, val options: List<Choice>, private val shownWhen: Map<String, List<Any>>) {
    fun isShown(values: Map<String, Any>) = shownWhen.all { (key, wanted) -> wanted.any { same(it, values[key] ?: false) } }
}
class Form(val title: String, val save: String, val note: String?, val fields: List<Field>)

/** All settings of the Mac at one moment. The Mac describes them, so what it adds later is shown without a new app. */
class MacSettings(val seq: Long, val tag: String, val pages: List<SettingPage>, val forms: Map<String, Form>) {
    companion object {
        private val ROWS = setOf("toggle", "choice", "slider", "time", "text", "info", "note", "item", "button")

        /** Something else than settings is a [JSONException]. */
        fun parse(json: JSONObject): MacSettings = MacSettings(json.getLong("seq"), json.getString("tag"),
            json.getJSONArray("pages").objects().map { page ->
                SettingPage(page.getString("id"), page.getString("title"), page.text("detail").orEmpty(), page.getJSONArray("sections").objects().map { s ->
                    SettingSection(s.text("title").orEmpty(), s.text("note"), s.getJSONArray("rows").objects().filter { it.optString("type") in ROWS }.map(::row))
                })
            },
            json.getJSONObject("forms").let { forms -> forms.keys().asSequence().associateWith { form(forms.getJSONObject(it)) } })

        private fun row(r: JSONObject) = SettingRow(r.getString("type"), r.text("key").orEmpty(), r.text("title").orEmpty(), r.text("detail"), r.opt("value").takeIf { it != JSONObject.NULL },
            r.optBoolean("enabled", true), owner(r), choices(r), r.optDouble("min", 0.0), r.optDouble("max", 1.0), r.optDouble("step", 0.0), r.text("unit").orEmpty(), r.optInt("limit", 1000), r.text("hint"), r.text("badge"),
            r.optJSONArray("actions")?.objects().orEmpty().map { a ->
                Deed(a.getString("do"), a.optString("on"), a.getString("title"), a.text("ask"), a.optBoolean("danger"), owner(a), a.text("form"), a.optJSONObject("values")?.map().orEmpty(), a.text("was"))
            })

        private fun form(f: JSONObject) = Form(f.getString("title"), f.getString("save"), f.text("note"), f.getJSONArray("fields").objects().map { field ->
            Field(field.getString("key"), field.getString("type"), field.getString("title"), field.text("hint"), field.text("note"), field.optInt("limit", 1000), choices(field),
                field.optJSONObject("when")?.let { w -> w.keys().asSequence().associateWith { key -> w.getJSONArray(key).let { list -> (0 until list.length()).map(list::get) } } }.orEmpty())
        })

        /** One it doesn't know is taken for the stricter. */
        private fun owner(json: JSONObject) = json.text("owner")?.let { if (it == "on") OwnerCheck.ON else OwnerCheck.ALWAYS }
        private fun choices(json: JSONObject) = json.optJSONArray("options")?.objects().orEmpty().map { Choice(it.get("value"), it.getString("title")) }
        private fun JSONArray.objects() = (0 until length()).map(::getJSONObject)
        private fun JSONObject.map(): Map<String, Any> = keys().asSequence().associateWith(::get).filterValues { it != JSONObject.NULL }
    }
}

/** JSON makes no difference between 1 and 1.0. */
fun same(a: Any?, b: Any?) = if (a is Number && b is Number) a.toDouble() == b.toDouble() else a == b

/** What the Mac said to a change. */
class Changed(val status: String, val message: String?, val now: MacSettings?) {
    companion object {
        fun parse(json: JSONObject) = Changed(json.getString("status"), json.text("message"), json.optJSONObject("page")?.let(MacSettings::parse))
    }
}

/** What is being filled in for a [deed]. */
data class Draft(val deed: Deed, val form: Form, val values: Map<String, Any>, val problem: String? = null)

data class ControlsUi(
    val settings: MacSettings? = null,
    /** Otherwise they are shown as they were, and can't be changed: what is changed later could write over something newer. */
    val isReachable: Boolean = false,
    /** The Mac's app is from before there were settings here. */
    val isTooOld: Boolean = false,
    /** Being changed: what the user has chosen, until the Mac has answered. */
    val wishes: Map<String, Any> = emptyMap(),
    val isBusy: Boolean = false,
    val message: String? = null,
    val draft: Draft? = null,
    /** Asked by the Mac before it does it, with what to do after a yes. */
    val question: Pair<String, JSONObject>? = null,
    /** This takes the owner's fingerprint or PIN. */
    val waitsForOwner: JSONObject? = null,
) {
    val canChange get() = isReachable && !isBusy
}

/** The Mac's settings on this phone. The Mac has the only real ones; this shows them and asks for changes. Runs on the main thread. */
class Controls(private val mac: () -> Mac?, private val language: () -> String, private val unanswered: () -> String, private val isLocked: () -> Boolean, private val now: () -> Long = SystemClock::elapsedRealtime) {
    private val state = MutableStateFlow(ControlsUi())
    val ui = state.asStateFlow()
    private var ownerUntil = Long.MIN_VALUE

    /** Another Mac, or none. */
    fun forget() { state.value = ControlsUi(); ownerUntil = Long.MIN_VALUE }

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

    suspend fun set(row: SettingRow, value: Any) {
        if (!state.value.canChange || same(row.value, value)) return
        state.update { it.copy(wishes = it.wishes + (row.key to value)) }
        send(JSONObject().put("set", JSONObject().put(row.key, value)), row.needsOwner(value))
    }

    suspend fun act(deed: Deed) = send(JSONObject().put("do", deed.what).put("on", deed.on).apply { deed.was?.let { put("was", it) } }, deed.owner != null)

    fun open(deed: Deed) {
        val form = state.value.settings?.forms?.get(deed.form) ?: return
        val values = deed.values.toMutableMap()
        if (form.fields.any { it.type == "moment" } && "at" !in values) values["at"] = (System.currentTimeMillis() / 60_000 + 60) * 60   // in an hour
        state.update { it.copy(draft = Draft(deed, form, values), message = null) }
    }
    fun fill(key: String, value: Any?) = state.update { it.copy(draft = it.draft?.run { copy(values = if (value == null) values - key else values + (key to value), problem = null) }) }
    fun close() = state.update { it.copy(draft = null) }

    suspend fun save() {
        val draft = state.value.draft ?: return
        send(JSONObject().put("do", draft.deed.what).put("on", draft.deed.on).put("values", JSONObject(draft.values)).apply { draft.deed.was?.let { put("was", it) } }, draft.deed.owner != null)
    }

    /** The answer to what the Mac asked back. */
    suspend fun answer(isYes: Boolean) {
        val body = state.value.question?.second ?: return
        state.update { it.copy(question = null) }
        if (isYes) send(body.put("sure", true), false)
    }

    /** Whether it is really the owner of this phone. [why]: why it couldn't be found out. */
    suspend fun ownerChecked(isOwner: Boolean, why: String?) {
        val body = state.value.waitsForOwner ?: return
        state.update { it.copy(waitsForOwner = null) }
        if (!isOwner) return state.update { it.copy(wishes = emptyMap(), message = why) }
        ownerUntil = now() + OWNER_MS
        send(body, true)
    }
    /** Whoever has the phone next may be someone else. */
    fun leave() { ownerUntil = Long.MIN_VALUE; state.update { it.copy(message = null, question = null, waitsForOwner = null, wishes = emptyMap()) } }
    fun clearMessage() = state.update { it.copy(message = null) }

    private suspend fun send(body: JSONObject, needsOwner: Boolean) {
        val source = mac() ?: return
        if (state.value.isBusy) return
        if (needsOwner && now() >= ownerUntil) return state.update { it.copy(waitsForOwner = body, message = null) }
        if (needsOwner) body.put("owner", true)
        val id = UUID.randomUUID().toString()   // the same for every try, so nothing is done twice
        state.update { it.copy(isBusy = true, message = null) }
        try {
            val answer = untilAnswered(ANSWER_MS, now, { delay(it) }) { left -> source.change(body, id, language(), isLocked(), left) }
            if (source !== mac()) return
            answer?.now?.let(::show)
            state.update {
                when (answer?.status) {
                    "ok" -> it.copy(draft = null, message = answer.message)
                    "ask" -> it.copy(question = answer.message.orEmpty() to body)
                    "owner" -> it.copy(waitsForOwner = body.apply { remove("owner") })
                    else -> (answer?.message ?: unanswered()).let { why -> if (it.draft != null) it.copy(draft = it.draft.copy(problem = why)) else it.copy(message = why) }
                }
            }
        } catch (e: Refused) {
            state.update { if (it.draft != null) it.copy(draft = it.draft.copy(problem = e.message)) else it.copy(message = e.message) }
        } finally {
            state.update { it.copy(isBusy = false, wishes = if (it.waitsForOwner == null) emptyMap() else it.wishes) }
        }
    }

    companion object {
        /** Looking at a page or an app for a new task can take the Mac a while. */
        private const val ANSWER_MS = 45_000L
        /** For so long the phone doesn't ask for the fingerprint again. */
        const val OWNER_MS = 60_000L
    }
}
