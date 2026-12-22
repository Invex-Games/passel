package link.passel.app

import android.net.Uri
import java.io.FileNotFoundException
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Saving over a file the user already has: it stays as it is until the new one is whole and fits. */
@RunWith(RobolectricTestRunner::class)
@Config(shadows = [ShadowStorage::class])
class ReplaceTest {
    @get:Rule
    val phone = Phone()

    @Test
    fun `the old file is untouched until the new one is whole, and then is the new one exactly`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "The old and longer file")
        val handle = phone.save(uri)
        phone.write(handle, "The ").done()
        phone.write(handle, "new").done()
        assertUntouched(uri, "The old and longer file")

        phone.finish(handle).done()
        assertEquals("The new", phone.documents.read(uri))
        assertNothingIsLeft()

        phone.startAgain()
        assertStaysAfterCleanUp(uri, "The new")
    }

    @Test
    fun `an empty file can replace one`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        phone.finish(phone.save(uri)).done()

        assertEquals("", phone.documents.read(uri))
        assertNothingIsLeft()
    }

    @Test
    fun `a cancelled save leaves the old file alone`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        val handle = phone.save(uri)
        phone.write(handle, "Ne").done()
        phone.discard(handle).done()

        assertUntouched(uri, "Old")
        assertNothingIsLeft()
    }

    @Test
    fun `an empty file the user had is theirs too`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "")
        phone.discard(phone.save(uri)).done()
        assertUntouched(uri, "")

        val handle = phone.save(uri)
        phone.write(handle, "New").done()
        assertUntouched(uri, "")
        phone.finish(handle).done()
        assertEquals("New", phone.documents.read(uri))
    }

    @Test
    fun `an empty file whose time isn't told may be the user's, and stays`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "", changed = null)
        phone.discard(phone.save(uri)).done()

        assertUntouched(uri, "")
    }

    @Test
    fun `closing the app before the new file is whole leaves the old one alone`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        phone.write(phone.save(uri), "Ne").done()
        phone.end()

        assertUntouched(uri, "Old")
        assertNothingIsLeft()
    }

    @Test
    fun `a save cut short before the new file is whole leaves the old one alone`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        phone.write(phone.save(uri), "Ne").done()
        assertEquals(1, phone.appFiles().count(::isPart))
        phone.startAgain()

        assertEquals(0, phone.appFiles().count(::isPart))
        phone.end()
        assertUntouched(uri, "Old")
    }

    @Test
    fun `a save cut short just before the old file is overwritten leaves it alone`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        val handle = phone.save(uri)
        lateinit var beforeOverwriting: Phone.Disk
        phone.watch(uri, object : Watch() {
            override fun opening() {
                beforeOverwriting = phone.disk()
            }
        })
        phone.write(handle, "New").done()
        phone.finish(handle).done()

        phone.startAgain(beforeOverwriting)
        assertStaysAfterCleanUp(uri, "Old")
    }

    @Test
    fun `a save cut short while the old file is overwritten is deleted at the next start`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        val handle = phone.save(uri)
        lateinit var overwriting: Phone.Disk
        phone.watch(uri, object : Watch() {
            override fun written() {
                overwriting = phone.disk()
            }
        })
        phone.write(handle, "New").done()
        phone.finish(handle).done()

        phone.startAgain(overwriting)
        phone.documents.waitUntilGone(uri)
        waitFor("the clean-up to end") { phone.appFiles().none(::isNote) }
    }

    @Test
    fun `a file that was closed when the app ended is whole, and stays`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        val handle = phone.save(uri)
        lateinit var whenClosed: Phone.Disk
        phone.watch(uri, object : Watch() {
            override fun closed() {
                whenClosed = phone.disk()
            }
        })
        phone.write(handle, "New").done()
        phone.finish(handle).done()

        phone.startAgain(whenClosed)
        assertStaysAfterCleanUp(uri, "New")
    }

    @Test
    fun `when the old file can't be opened to overwrite it, it stays`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        val handle = phone.save(uri)
        phone.watch(uri, object : Watch() {
            override fun opening() = throw FileNotFoundException("The drive went away")
        })
        phone.write(handle, "New").done()

        assertEquals("unwritable", phone.finish(handle).error())
        phone.discard(handle).done()
        assertUntouched(uri, "Old")
        assertNothingIsLeft()
    }

    @Test
    fun `when overwriting fails half-way, what was written goes`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        val handle = phone.save(uri)
        phone.watch(uri, object : Watch() {
            override fun written() = throw IOException("The drive went away")
        })
        phone.write(handle, "New").done()

        assertEquals("unwritable", phone.finish(handle).error())
        phone.discard(handle).done()
        assertNull(phone.documents.read(uri))
        assertNothingIsLeft()
    }

    @Test
    fun `a new file that doesn't fit leaves the old one alone`() {
        // The old file's own block makes room for one of the new one's three
        ShadowStorage.free = 1
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        val handle = phone.save(uri)
        phone.write(handle, "n".repeat(2 * ShadowStorage.BLOCK.toInt() + 1)).done()

        assertEquals("no-space", phone.finish(handle).error())
        phone.discard(handle).done()
        assertUntouched(uri, "Old")
        assertNothingIsLeft()
    }

    @Test
    fun `a new file that only just fits replaces the old one`() {
        ShadowStorage.free = 1
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        val handle = phone.save(uri)
        val new = "n".repeat(2 * ShadowStorage.BLOCK.toInt())
        phone.write(handle, new).done()
        phone.finish(handle).done()

        assertEquals(new, phone.documents.read(uri))
    }

    @Test
    fun `a cloud drive isn't asked for its file only to learn whether the new one fits`() {
        ShadowStorage.free = 0
        phone.start()
        val uri = phone.drive.had("notes.txt", "Old")
        val handle = phone.save(uri)
        phone.write(handle, "New").done()
        phone.finish(handle).done()

        assertEquals("New", phone.drive.read(uri))
        assertEquals(listOf("notes.txt" to "wt"), phone.drive.opened)
    }

    private fun assertUntouched(uri: Uri, content: String) {
        assertEquals(content, phone.documents.read(uri))
        assertTrue("The document was opened to write", phone.documents.opened.none { (_, mode) -> mode != "r" })
    }

    private fun assertStaysAfterCleanUp(uri: Uri, content: String) {
        // Closing the app waits for what its start had to clean up
        phone.end()
        assertEquals(content, phone.documents.read(uri))
    }

    /** Neither a part of the new file nor a note for the next start. */
    private fun assertNothingIsLeft() =
        assertEquals(emptyList<String>(), phone.appFiles().filter { isPart(it) || isNote(it) })

    private fun isPart(path: String) = "replacements" in path
    private fun isNote(path: String) = "unfinished-saves" in path
}
