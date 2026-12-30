package local.aurafall.phone

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class DiaryTest {
    private val file = File.createTempFile("diary", ".txt").apply { delete(); deleteOnExit() }

    @Test fun `keeps the newest, and says the same trouble once`() {
        val diary = Diary(file) { 1_000 }
        diary.listens(true); diary.listens(true)
        repeat(3) { diary.note(Diary.Kind.BUSY) }
        diary.note(Diary.Kind.HEARD, "hello 97 %")
        assertEquals(listOf(Diary.Kind.HEARD, Diary.Kind.BUSY, Diary.Kind.ON), diary.all.map { it.kind })
        repeat(Diary.MOST + 20) { diary.note(Diary.Kind.NEARLY, "bye $it %") }
        assertEquals(Diary.MOST, diary.all.size)
        assertEquals("bye ${Diary.MOST + 19} %", diary.all.first().detail)
        Thread.sleep(200)
        assertEquals(diary.all.map { it.detail }, Diary(file).all.map { it.detail })
        assertTrue(diary.text("About") { it.name }.startsWith("About\n"))
        diary.clear()
        assertTrue(diary.all.isEmpty())
    }

    @Test fun `a broken file is no problem`() {
        file.writeText("nonsense\n12\tNOTHING\tx\n5\tHEARD\thello")
        assertEquals(listOf("hello"), Diary(file).all.map { it.detail })
    }
}
