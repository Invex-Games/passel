package link.passel.app

import android.net.Uri
import android.system.ErrnoException
import android.system.OsConstants
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** Saving to a new document, which Android's picker makes: it is whole, or it is gone. */
@RunWith(RobolectricTestRunner::class)
class SaveTest {
    @get:Rule
    val phone = Phone()

    @Test
    fun `a finished save is whole, and stays at the next start`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.write(handle, "Hello, ").done()
        phone.write(handle, "phone").done()
        phone.finish(handle).done()

        assertEquals("Hello, phone", phone.documents.read(uri))
        assertNothingIsLeftToDo()

        phone.startAgain()
        assertStaysAfterCleanUp(uri, "Hello, phone")
    }

    @Test
    fun `an empty file is saved too, and stays at the next start`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.finish(handle).done()

        assertEquals("", phone.documents.read(uri))

        phone.startAgain()
        assertStaysAfterCleanUp(uri, "")
    }

    @Test
    fun `a save cancelled before anything arrived leaves nothing`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.discard(handle).done()

        assertNull(phone.documents.read(uri))
        assertNothingIsLeftToDo()
    }

    @Test
    fun `a save cancelled part-way leaves nothing`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.write(handle, "Hel").done()
        phone.discard(handle).done()

        assertNull(phone.documents.read(uri))
        assertNothingIsLeftToDo()
    }

    @Test
    fun `a document made up to two seconds before the picker was asked for is still a new one`() {
        // Some file systems keep the time of a change to two seconds only, and round it down
        phone.start()
        val handle = phone.askWhereToSave()
        val uri = phone.documents.made("notes.txt")
        phone.documents.changed.computeIfPresent("notes.txt") { _, now -> now - 1900 }
        phone.choose(uri)
        phone.discard(handle.value()).done()

        assertNull(phone.documents.read(uri))
    }

    @Test
    fun `a full disk says so, and leaves nothing`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.watch(uri, object : Watch() {
            // As Android's streams report it
            override fun written() = throw IOException(ErrnoException("write", OsConstants.ENOSPC))
        })

        assertEquals("no-space", phone.write(handle, "Hello").error())
        phone.discard(handle).done()
        assertNull(phone.documents.read(uri))
        assertNothingIsLeftToDo()
    }

    @Test
    fun `a document that can't be closed isn't whole, and leaves nothing`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.watch(uri, object : Watch() {
            override fun closed() = throw IOException("The drive went away")
        })
        phone.write(handle, "Hello").done()

        assertEquals("unwritable", phone.finish(handle).error())
        phone.discard(handle).done()
        assertNull(phone.documents.read(uri))
        assertNothingIsLeftToDo()
    }

    @Test
    fun `closing the app during a save leaves nothing`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.write(handle, "Hel").done()
        phone.end()

        assertNull(phone.documents.read(uri))
        assertNothingIsLeftToDo()
    }

    @Test
    fun `a save cut short before anything arrived is deleted at the next start`() {
        phone.start()
        val (uri, _) = phone.saveNew()
        phone.startAgain()

        phone.documents.waitUntilGone(uri)
        waitFor("the clean-up to end") { phone.appFiles().none(::isNote) }
    }

    @Test
    fun `a save cut short part-way is deleted at the next start`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.write(handle, "Hel").done()
        phone.startAgain()

        phone.documents.waitUntilGone(uri)
        waitFor("the clean-up to end") { phone.appFiles().none(::isNote) }
    }

    @Test
    fun `two saves to one document, both cut short, are cleaned up together`() {
        phone.start()
        val (uri, _) = phone.saveNew()
        phone.save(uri)
        assertEquals(2, phone.appFiles().count(::isNote))
        phone.startAgain()

        phone.documents.waitUntilGone(uri)
        waitFor("the clean-up to end") { phone.appFiles().none(::isNote) }
    }

    @Test
    fun `a document that was closed when the app ended is whole, and stays`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        lateinit var whenClosed: Phone.Disk
        phone.watch(uri, object : Watch() {
            override fun closed() {
                whenClosed = phone.disk()
            }
        })
        phone.write(handle, "Hello").done()
        phone.finish(handle).done()

        phone.startAgain(whenClosed)
        assertStaysAfterCleanUp(uri, "Hello")
    }

    @Test
    fun `a cancel that comes while the last of the file is written doesn't take it away`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        val closing = phone.gate()
        phone.watch(uri, object : Watch() {
            override fun closed() = closing.pass()
        })
        phone.write(handle, "Hello").done()
        val finish = phone.finish(handle)
        closing.waitUntilReached()
        val discard = phone.discard(handle)
        phone.waitUntilHeldUp()
        closing.open()

        finish.done()
        discard.done()
        assertEquals("Hello", phone.documents.read(uri))
    }

    @Test
    fun `when the app ended while its picker was open, the document the picker made goes`() {
        phone.start()
        phone.askWhereToSave()
        phone.startAgain()
        val uri = phone.documents.made("notes.txt")
        phone.choose(uri)

        phone.documents.waitUntilGone(uri)
    }

    @Test
    fun `when the app ended while its picker was open, a file the user already had stays`() {
        phone.start()
        phone.askWhereToSave()
        phone.startAgain()
        val uri = phone.documents.had("notes.txt", "")
        phone.choose(uri)

        // Closing the app waits for what it was doing
        phone.end()
        assertEquals("", phone.documents.read(uri))
    }

    @Test
    fun `going back from the picker saves nothing`() {
        phone.start()
        val handle = phone.askWhereToSave()
        phone.choose(null)

        assertNull(handle.value<Int?>())
        assertNothingIsLeftToDo()
    }

    @Test
    fun `one picker at a time`() {
        phone.start()
        val first = phone.askWhereToSave()

        assertEquals("busy", phone.files("save", "name" to "other.txt").error())

        phone.choose(null)
        first.done()
        phone.saveNew("other.txt")
    }

    /** No note for the next start, and no permission for a document that is no longer the app's concern. */
    private fun assertNothingIsLeftToDo() {
        assertEquals(emptyList<String>(), phone.appFiles().filter(::isNote))
        assertEquals(emptyList<Uri>(), phone.context.contentResolver.persistedUriPermissions.map { it.uri })
    }

    private fun assertStaysAfterCleanUp(uri: Uri, content: String) {
        // Closing the app waits for what its start had to clean up
        phone.end()
        assertEquals(content, phone.documents.read(uri))
    }

    private fun isNote(path: String) = "unfinished-saves" in path
}
