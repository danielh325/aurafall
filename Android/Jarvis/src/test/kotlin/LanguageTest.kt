package local.aurafall.phone

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The app's texts, as unit tests have no Android to look them up. */
object Texts {
    fun read(folder: String): Map<String, String> {
        val all = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(File("src/main/res/$folder/strings.xml")).getElementsByTagName("string")
        return (0 until all.length).associate { all.item(it).run { attributes.getNamedItem("name").nodeValue to textContent.replace("\\'", "'") } }
    }

    val english: (Int) -> String = { id -> read("values").getValue(R.string::class.java.fields.first { it.getInt(null) == id }.name) }
}

class LanguageTest {
    @Test fun `texts call the Mac's app by this build's name`() {
        for (folder in listOf("values", "values-zh")) assertEquals(setOf("help_about_text"), Texts.read(folder).filterValues { "Aurafall" in it }.keys)
    }

    @Test fun `every text is there in both languages, with the same places to fill in`() {
        val english = Texts.read("values")
        val chinese = Texts.read("values-zh")
        assertEquals(english.keys, chinese.keys)
        for ((name, text) in english) assertEquals(name, places(text), places(chinese.getValue(name)))
        val untranslated = english.filter { (name, text) -> text == chinese[name] }.keys
        assertTrue("$untranslated", untranslated.isEmpty())
    }
    private fun places(text: String) = Regex("%\\d[$]s").findAll(text).map { it.value }.toSortedSet()

    @Test fun `the state's language is that of the reply, and English if the Mac doesn't say`() {
        fun lang(json: String) = MacState.parse("""{"seq":1,"phase":"idle"$json}""").lang
        assertEquals(Lang.ZH, lang(""","lang":"zh""""))
        assertEquals(Lang.EN, lang(""","lang":"en""""))
        listOf("", ""","lang":null""", ""","lang":"fr"""", ""","lang":7""").forEach { assertEquals(it, Lang.EN, lang(it)) }
    }

    @Test fun `starts with the phone's language`() {
        assertEquals(Lang.ZH, Lang.of("zh"))
        listOf("en", "de", "", null).forEach { assertEquals(Lang.EN, Lang.of(it)) }
    }

    @Test fun `each language is offered in its own words`() {
        assertEquals(listOf("中文", "English"), Lang.entries.map { it.ownName })
        for (lang in Lang.entries) assertEquals(lang, Lang.of(lang.locale))
    }

    @Test fun `tells which voice a sentence needs`() {
        listOf("已停止。", "打开 Chrome", "OK，好了").forEach { assertEquals(it, Lang.ZH, Lang.written(it)) }
        listOf("Stopped.", "“Café” — done…", "", "12:30").forEach { assertEquals(it, Lang.EN, Lang.written(it)) }
    }

    @Test fun `only clear Chinese words count as yes or no`() {
        listOf("是", "是的", "好", "好的", "可以", "确认", "同意", "继续", "发送", "批准", "好的。", " 可 以 ！", "“确认”").forEach { assertEquals(it, true, yesOrNo(it)) }
        listOf("不", "不是", "不要", "不行", "不可以", "取消", "算了", "别发", "停", "停下", "停止", "停一下", "不要！", "不，可以", "停。").forEach { assertEquals(it, false, yesOrNo(it)) }
        listOf("不好的", "好像不对", "可以但是换个标题", "可以，但是…", "可以吗", "是不是", "好的好的", "确认一下", "不同意", "不确认", "不发送", "先别发送", "继续说", "好吧",
            "发送给小王", "是，不要", "嗯", "。").forEach { assertNull(it, yesOrNo(it)) }
    }

    @Test fun `says replies and questions in the Mac's language`() {
        val narrator = Narrator().apply { next(MacState(1, "idle")); sent() }
        val confirm = Confirm("c1", "把这封邮件发给小王。")
        assertEquals(Line("把这封邮件发给小王？请说“可以”或“取消”。", "q1", Lang.ZH),
            narrator.next(MacState(2, "confirming", confirm = confirm, reply = "可以继续吗？", speech = "q1", lang = Lang.ZH)))
        assertEquals(Line("已发送。", lang = Lang.ZH), narrator.next(MacState(3, "idle", reply = "已发送。", lang = Lang.ZH)))
        narrator.sent()
        assertEquals(Line("Claude isn't signed in."), narrator.next(MacState(4, "error", label = "Claude isn't signed in.", lang = Lang.ZH)))   // labels are English
    }

    @Test fun `this app's own links work like the original ones`() {
        val link = PairingLink("my-mac.tail1234.ts.net", "Ab3dE6gH9k")
        assertEquals(link, PairingLink.find("${BuildConfig.SCHEME}://pair?host=my-mac.tail1234.ts.net&code=Ab3dE6gH9k", debug = false))
        assertEquals(link, PairingLink.find("aurafall://pair?host=my-mac.tail1234.ts.net&code=Ab3dE6gH9k", debug = false))
        assertNull(PairingLink.find("${BuildConfig.SCHEME}://pair?host=evil.com&code=Ab3dE6gH9k", debug = false))
    }

    @Test fun `knows a goodbye in every language`() {
        for (bye in listOf("Bye.", "Bye bye!", "Goodbye, Jarvis.", "Okay, bye", "拜拜", "拜拜！", "再见。", "好的，拜拜啦", "拜拜，贾维斯")) assertTrue(bye, isGoodbye(bye))
        for (other in listOf("Say bye to Maya", "Buy milk", "By the way", "跟小明说拜拜", "再见面的时候提醒我", "拜托", "Jarvis", "", null)) assertEquals(other, false, isGoodbye(other))
    }

    @Test fun `offers only Mandarin and English and migrates old language codes`() {
        assertEquals(listOf(Lang.EN, Lang.ZH), Lang.entries.map { it.next })
        assertEquals(Lang.ZH, Lang.of("yue"))
        for ((tag, lang) in mapOf("zh-CN" to Lang.ZH, "zh-TW" to Lang.ZH, "zh-HK" to Lang.ZH, "yue-Hans-CN" to Lang.ZH, "en-HK" to Lang.EN)) {
            assertEquals(tag, lang, Lang.of(java.util.Locale.forLanguageTag(tag)))
        }
        assertEquals(Lang.ZH, Lang.written("已停止。"))
        assertEquals(Lang.EN, Lang.written("Stopped."))
    }
}
