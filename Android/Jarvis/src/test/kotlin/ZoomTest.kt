package local.aurafall.phone

import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ZoomTest {
    private val frame = Size(1080f, 2400f)
    private val picture = Size(1600f, 1000f)   // 1080 x 675 when it fits

    @Test fun `what is under the fingers stays there`() {
        val at = Offset(200f, 0f)
        val zoomed = Zoom().by(3f, at, Offset.Zero, frame, picture)
        assertEquals(3f, zoomed.scale, 0.001f)
        // The point of the picture that was at 200 is still there: (200 - offset) / scale.
        assertEquals(200f, (at.x - zoomed.offset.x) / zoomed.scale, 0.01f)
    }

    @Test fun `it neither leaves the frame nor gets too small or large`() {
        assertEquals(Zoom(), Zoom().by(0.2f, Offset(300f, 300f), Offset(500f, 500f), frame, picture))
        assertEquals(Zoom.MOST, Zoom(5f).by(9f, Offset.Zero, Offset.Zero, frame, picture).scale, 0f)
        val far = Zoom(2f).by(1f, Offset.Zero, Offset(9_999f, 9_999f), frame, picture)
        assertEquals(540f, far.offset.x, 0.5f)   // half of what is wider than the frame
        assertEquals(0f, far.offset.y, 0f)       // still lower than the frame, so it stays in the middle
        assertTrue(far.by(0.1f, Offset.Zero, Offset.Zero, frame, picture).offset == Offset.Zero)
    }
}
