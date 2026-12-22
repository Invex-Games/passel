package link.passel.app

import android.content.Intent
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

/** The copies in the app's cache that other apps open: only the one the user wanted last is kept. */
@RunWith(RobolectricTestRunner::class)
class OpenCopyTest {
    @get:Rule
    val phone = Phone()

    @Test
    fun `another app may read the copy, and nothing more`() {
        assumeFilesCanBeLent()
        phone.start()
        copy("item1", "notes.txt", "Hello")
        assertEquals("opened", view("item1", "notes.txt"))

        val intent = shadowOf(phone.activity).nextStartedActivity
        assertEquals(Intent.ACTION_VIEW, intent.action)
        assertEquals("text/plain", intent.type)
        assertEquals(Intent.FLAG_GRANT_READ_URI_PERMISSION, intent.flags)
        assertEquals("content", intent.data!!.scheme)
        assertEquals("link.passel.app.opened", intent.data!!.authority)
        val content = phone.context.contentResolver.openInputStream(intent.data!!)!!.use { it.readBytes() }
        assertEquals("Hello", String(content))
    }

    @Test
    fun `a copy isn't there before it is whole`() {
        phone.start()
        val handle = startCopy("item1", "notes.txt")
        phone.write(handle, "Hel").done()
        assertEquals("missing", view("item1", "notes.txt"))
        assertNull(shadowOf(phone.activity).nextStartedActivity)

        phone.discard(handle).done()
        assertEquals("missing", view("item1", "notes.txt"))
        assertEquals(emptySet<String>(), phone.appFiles())
    }

    @Test
    fun `a new copy takes the place of the others`() {
        phone.start()
        copy("item1", "one.txt", "1")
        copy("item2", "two.txt", "2")

        assertFalse(isThere("item1", "one.txt"))
        assertTrue(isThere("item2", "two.txt"))
        assertEquals(1, phone.appFiles().size)
    }

    @Test
    fun `a copy still being written stays when another starts`() {
        phone.start()
        val one = startCopy("item1", "one.txt")
        phone.write(one, "1").done()
        copy("item2", "two.txt", "2")
        phone.finish(one).done()

        assertTrue(isThere("item1", "one.txt"))
    }

    @Test
    fun `a copy given up late doesn't take away the one that followed it`() {
        phone.start()
        val late = startCopy("item1", "notes.txt")
        phone.write(late, "Hel").done()
        copy("item1", "notes.txt", "Hello")
        phone.discard(late).done()

        assertTrue(isThere("item1", "notes.txt"))
        assertEquals(1, phone.appFiles().size)
    }

    @Test
    fun `forgetting one copy leaves the others`() {
        phone.start()
        // Both on their way at once: a new copy takes the finished ones away
        val one = startCopy("item1", "one.txt")
        val two = startCopy("item2", "two.txt")
        for (handle in listOf(one, two)) {
            phone.write(handle, "Hello").done()
            phone.finish(handle).done()
        }
        phone.files("forgetCopy", "id" to "item1").done()

        assertFalse(isThere("item1", "one.txt"))
        assertTrue(isThere("item2", "two.txt"))
        assertEquals(1, phone.appFiles().size)

        // One there is no copy of is no trouble
        phone.files("forgetCopy", "id" to "item1").done()
        assertTrue(isThere("item2", "two.txt"))
    }

    @Test
    fun `forgetting the copies leaves none`() {
        phone.start()
        copy("item1", "notes.txt", "Hello")
        phone.files("forgetOpened").done()

        assertFalse(isThere("item1", "notes.txt"))
        assertEquals(emptySet<String>(), phone.appFiles())
    }

    @Test
    fun `a copy goes when the app starts again`() {
        phone.start()
        copy("item1", "notes.txt", "Hello")
        assertEquals(1, phone.appFiles().size)
        phone.startAgain()

        assertEquals(emptySet<String>(), phone.appFiles())
    }

    @Test
    fun `an id can't name a folder elsewhere`() {
        phone.start()
        val secret = File(phone.context.cacheDir, "notes.txt").apply { writeText("Not for others") }

        for (id in listOf("", ".", "..", "../replacements", "a/../..", "a\\b", secret.parent!!)) {
            assertEquals("copying to '$id'", "unwritable", phone.files("copyToOpen", "id" to id, "name" to "x").error())
            assertEquals("opening from '$id'", "no-app", view(id, "notes.txt"))
            assertEquals("forgetting '$id'", "unwritable", phone.files("forgetCopy", "id" to id).error())
        }

        assertNull(shadowOf(phone.activity).nextStartedActivity)
        assertEquals("Not for others", secret.readText())
        assertEquals(setOf("notes.txt"), phone.appFiles())
    }

    @Test
    fun `an Android app isn't handed to the installer`() {
        phone.start()

        assertEquals("android-app", view("item1", "game.apk"))
        assertNull(shadowOf(phone.activity).nextStartedActivity)
    }

    @Test
    fun `a file of no known type always gets the chooser`() {
        assumeFilesCanBeLent()
        phone.start()
        copy("item1", "data", "?")
        assertEquals("opened", view("item1", "data", "application/octet-stream"))

        assertEquals(Intent.ACTION_CHOOSER, shadowOf(phone.activity).nextStartedActivity.action)
    }

    private fun startCopy(id: String, name: String): Int = phone.files("copyToOpen", "id" to id, "name" to name).value()

    private fun copy(id: String, name: String, content: String) {
        val handle = startCopy(id, name)
        phone.write(handle, content).done()
        phone.finish(handle).done()
    }

    private fun view(id: String, name: String, mediaType: String = "text/plain"): String =
        phone.files("view", "id" to id, "name" to name, "mediaType" to mediaType).value()

    /** Whether there is a copy to open, however opening it goes. */
    private fun isThere(id: String, name: String) = view(id, name) != "missing"

    private fun assumeFilesCanBeLent() = assumeTrue(
        "AndroidX's FileProvider compares paths with '/' only, so on Windows it lends nothing",
        File.separatorChar == '/',
    )
}
