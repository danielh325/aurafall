package local.aurafall.phone

import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.os.Build
import android.os.LocaleList
import java.util.Locale
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

/** The languages the Mac understands and answers in. English is what it assumes when nobody says otherwise. */
enum class Lang(val code: String) {
    ZH("zh"), EN("en");

    val isChinese get() = this == ZH
    val next get() = entries[(ordinal + 1) % entries.size]

    companion object {
        fun of(code: String?) = if (code == "zh" || code == "yue") ZH else EN
        fun of(locale: Locale) = of(locale.language)

        /** For messages the Mac sent without a language code. */
        fun written(text: String) =
            if (text.any { Character.UnicodeScript.of(it.code) == Character.UnicodeScript.HAN }) ZH else EN
    }
}

/** The language the user speaks. Until they choose, it's the one of the app's own texts, see [AppLanguage]. */
class SpokenLanguage(context: Context) {
    private val prefs = context.getSharedPreferences("language", Context.MODE_PRIVATE)
    private val saved = prefs.getString("spoken", null)
    private val chosen = MutableStateFlow(saved?.let(Lang::of) ?: AppLanguage.of(context))
    val flow = chosen.asStateFlow()

    private val auto = MutableStateFlow(saved == "yue" || prefs.getBoolean("auto", true))

    init {
        if (saved == "yue") prefs.edit().putString("spoken", Lang.ZH.code).putBoolean("auto", true).apply()
    }

    /** The Mac works out which language it is, if it can. [flow] is then the last one spoken. */
    val isAuto = auto.asStateFlow()

    /** For a Mac that has to be told each time. Another one will work it out by itself again. */
    fun speak(lang: Lang) {
        prefs.edit().putString("spoken", lang.code).apply()
        chosen.value = lang
    }

    /** From now on, on any Mac. Null leaves it to the Mac. */
    fun choose(lang: Lang?) {
        prefs.edit().putBoolean("auto", lang == null).apply { if (lang != null) putString("spoken", lang.code) }.apply()
        auto.value = lang == null
        if (lang != null) chosen.value = lang
    }

    /** What the Mac answered in tells what was spoken. */
    fun heard(lang: Lang) { if (auto.value) chosen.value = lang }

    /** The app has another language now. That is what counts until something was said, unless the user has chosen what they speak. */
    fun follow(lang: Lang) { if (auto.value) speak(lang) }
}

/** The language of the app's own texts: the phone's, or the one the user chose here. Newer Androids keep it and also show it in their own settings. */
object AppLanguage {
    private const val KEY = "interface"
    private fun prefs(context: Context) = context.getSharedPreferences("language", Context.MODE_PRIVATE)

    /** Null: the same as the phone's. */
    fun chosen(context: Context): Lang? =
        if (Build.VERSION.SDK_INT >= 33) context.getSystemService(LocaleManager::class.java).applicationLocales.takeIf { !it.isEmpty }?.let { Lang.of(it[0]) }
        else prefs(context).getString(KEY, null)?.let(Lang::of)

    /** The one the texts are in now. */
    fun of(context: Context): Lang = chosen(context) ?: Lang.of(phones())
    private fun phones(): Locale = Resources.getSystem().configuration.locales[0] ?: Locale.getDefault()

    /** The screen is made anew by Android itself, or by its activity on older ones. */
    fun choose(context: Context, lang: Lang?) {
        if (Build.VERSION.SDK_INT >= 33) context.getSystemService(LocaleManager::class.java).applicationLocales = lang?.let { LocaleList(it.locale) } ?: LocaleList.getEmptyLocaleList()
        else prefs(context).edit().apply { if (lang == null) remove(KEY) else putString(KEY, lang.code) }.commit()
    }

    /** With the texts in the chosen language, where Android doesn't see to that. */
    fun wrap(context: Context): Context {
        if (Build.VERSION.SDK_INT >= 33) return context
        val lang = chosen(context) ?: return context
        return context.createConfigurationContext(Configuration(context.resources.configuration).apply { setLocale(lang.locale) })
    }
}

/** One of the app's texts, for whatever isn't drawn by Compose. */
fun Context.words(id: Int, vararg values: Any): String = AppLanguage.wrap(this).getString(id, *values)

val Lang.locale: Locale get() = if (isChinese) Locale.SIMPLIFIED_CHINESE else Locale.ENGLISH

/** On the switch, spoken by TalkBack, and on the notification's button. */
val Lang.short get() = when (this) { Lang.ZH -> "普"; Lang.EN -> "EN" }
val Lang.title get() = when (this) { Lang.ZH -> R.string.chinese; Lang.EN -> R.string.english }
val Lang.speak get() = when (this) { Lang.ZH -> R.string.speak_chinese; Lang.EN -> R.string.speak_english }

/** In itself, so that whoever ends up in the wrong one finds the way back. */
val Lang.ownName get() = if (isChinese) "中文" else "English"
