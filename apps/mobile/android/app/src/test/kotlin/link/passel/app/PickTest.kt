package link.passel.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

/** Picking a file to send, and reading it a part at a time. */
@RunWith(RobolectricTestRunner::class)
class PickTest {
    @get:Rule
    val phone = Phone()

    @Test
    fun `a picked file is described and read to its end`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Hello")
        val file = pick(uri).value<Map<String, Any?>>()

        assertEquals(uri.toString(), file["uri"])
        assertEquals("notes.txt", file["name"])
        assertEquals(5L, file["size"])
        assertEquals("text/plain", file["type"])

        val opened = phone.files("open", "uri" to file["uri"]).value<Map<String, Any?>>()
        assertEquals(5L, opened["length"])
        val handle = opened["handle"]
        assertArrayEquals("Hel".toByteArray(), read(handle, 3))
        assertArrayEquals("lo".toByteArray(), read(handle, 3))
        assertNull(read(handle, 3))
        phone.files("close", "handle" to handle).done()
        assertEquals("unreadable", phone.files("read", "handle" to handle, "most" to 3).error())
    }

    @Test
    fun `a file that has gone says so`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Hello")
        phone.documents.folder.resolve("notes.txt").delete()

        assertEquals("unreadable", phone.files("open", "uri" to uri.toString()).error())
    }

    @Test
    fun `going back from the picker picks nothing`() {
        phone.start()

        assertNull(pick(null).value<Any?>())
    }

    private fun read(handle: Any?, most: Int): ByteArray? =
        phone.files("read", "handle" to handle, "most" to most).value()

    private fun pick(uri: Uri?): Reply {
        val reply = phone.files("pick")
        waitFor("the picker") { shadowOf(phone.activity).peekNextStartedActivityForResult() != null }
        val picker = shadowOf(phone.activity).nextStartedActivityForResult
        assertEquals(Intent.ACTION_OPEN_DOCUMENT, picker.intent.action)
        shadowOf(phone.activity).receiveResult(
            picker.intent,
            if (uri == null) Activity.RESULT_CANCELED else Activity.RESULT_OK,
            uri?.let { Intent().setData(it) },
        )
        return reply
    }
}
