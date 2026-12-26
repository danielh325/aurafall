package local.aurafall.phone

import android.content.Context
import java.util.Locale
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

/** The languages the Mac understands and answers in. English is what it assumes when nobody says otherwise. */
enum class Lang(val code: String) {
    EN("en"), ZH("zh");

    val other get() = if (this == EN) ZH else EN

    companion object {
        fun of(code: String?) = entries.firstOrNull { it.code == code } ?: EN
        /** For sentences that come without their language. */
        fun written(text: String) = if (text.any { Character.UnicodeScript.of(it.code) == Character.UnicodeScript.HAN }) ZH else EN
    }
}

/** The language the user speaks. Until they choose, it's the phone's. */
class SpokenLanguage(context: Context) {
    private val prefs = context.getSharedPreferences("language", Context.MODE_PRIVATE)
    private val chosen = MutableStateFlow(Lang.of(prefs.getString("spoken", null) ?: Locale.getDefault().language))
    val flow = chosen.asStateFlow()

    fun choose(lang: Lang) {
        prefs.edit().putString("spoken", lang.code).apply()
        chosen.value = lang
    }
}
