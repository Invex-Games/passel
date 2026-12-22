package link.passel.app

import android.content.Intent
import android.net.Uri
import java.io.File
import java.io.IOException
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * A document that isn't whole is to be deleted, but the app that has it doesn't do so, as when a cloud drive can't be
 * reached. Passel tries again at its next starts, for as long as the document is certainly still what it left there.
 */
@RunWith(RobolectricTestRunner::class)
class FailedDeletionTest {
    @get:Rule
    val phone = Phone()

    /** How often Passel has asked for a document to be deleted. */
    private val asks = AtomicInteger()
    private val asked get() = asks.get()

    // How a deletion can fail: Android passes some exceptions on, and answers false for the others
    private val unreachable = { throw IllegalStateException("The drive can't be reached") }
    private val answersFalse = { throw IOException("The drive can't be reached") }

    @Test
    fun `a new document whose deletion fails at the start goes at the next one`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        startAndCleanUp()
        assertIsKeptForLater(uri, "Hel")

        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `a replaced document whose deletion fails at the start goes at the next one`() {
        val uri = cutShortReplacing()
        refuse(times = 1, unreachable)
        startAndCleanUp()
        assertIsKeptForLater(uri, "New")

        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `a new document whose deletion fails while the app runs goes at the next start`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.write(handle, "Hel").done()
        refuse(times = 1, unreachable)
        phone.discard(handle).done()
        assertIsKeptForLater(uri, "Hel")

        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `a replaced document whose deletion fails while the app runs goes at the next start`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "The old file")
        val handle = phone.save(uri)
        phone.watch(uri, object : Watch() {
            override fun written() = throw IOException("The drive went away")
        })
        phone.write(handle, "New").done()
        assertEquals("unwritable", phone.finish(handle).error())
        refuse(times = 1, unreachable)
        phone.discard(handle).done()
        assertIsKeptForLater(uri, "New")

        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `a new document that can be neither closed nor deleted goes at the next start`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        failToClose(uri, handle)

        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `a replaced document that can be neither closed nor deleted goes at the next start`() {
        phone.start()
        val uri = phone.documents.had("notes.txt", "Old")
        failToClose(uri, phone.save(uri))

        startAndCleanUp()
        assertIsDeleted(uri)
    }

    /** Just before a document is closed its note goes, so that the next start wouldn't delete a whole one. */
    private fun failToClose(uri: Uri, handle: Int) {
        phone.watch(uri, object : Watch() {
            override fun closed() {
                assertEquals(emptyList<String>(), notes())
                throw IOException("The drive went away")
            }
        })
        phone.write(handle, "Hello").done()
        assertEquals("unwritable", phone.finish(handle).error())
        refuse(times = 1, unreachable)
        phone.discard(handle).done()
        assertIsKeptForLater(uri, "Hello")
    }

    @Test
    fun `closing the app while the drive is away leaves the document for the next start`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.write(handle, "Hel").done()
        refuse(times = 1, unreachable)
        phone.end()
        assertIsKeptForLater(uri, "Hel")

        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `a deletion that Android only answers false for has failed too`() {
        val uri = cutShort()
        refuse(times = 2, answersFalse)
        startAndCleanUp()
        startAndCleanUp()
        assertIsKeptForLater(uri, "Hel")

        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `a document that can never be deleted is given up in the end`() {
        val uri = cutShort()
        refuse(times = Int.MAX_VALUE, unreachable)
        repeat(49) { startAndCleanUp() }
        assertIsKeptForLater(uri, "Hel")

        startAndCleanUp()
        assertIsLeftAlone(uri, "Hel")
        assertEquals(50, asked)

        startAndCleanUp()
        assertEquals(50, asked)
    }

    @Test
    fun `a document that is gone needs no more tries`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        startAndCleanUp()
        phone.documents.removed(uri)

        startAndCleanUp()
        assertIsDeleted(uri)
        assertEquals(1, asked)
    }

    @Test
    fun `a document that has another size since is the user's`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        startAndCleanUp()
        val then = phone.documents.changed["notes.txt"]
        phone.documents.had("notes.txt", "Hello, phone", changed = then)

        assertIsLeftAloneAtTheStart(uri, "Hello, phone")
    }

    @Test
    fun `a document that changed since is the user's, also when its size is the same`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        startAndCleanUp()
        val then = phone.documents.changed["notes.txt"]!!
        phone.documents.had("notes.txt", "Bye", changed = then + 1)

        assertIsLeftAloneAtTheStart(uri, "Bye")
    }

    @Test
    fun `a replaced document that changed since is the user's`() {
        val uri = cutShortReplacing()
        refuse(times = 1, unreachable)
        startAndCleanUp()
        phone.documents.had("notes.txt", "The whole new file", changed = System.currentTimeMillis())

        assertIsLeftAloneAtTheStart(uri, "The whole new file")
    }

    @Test
    fun `a document that changed while its deletion was still failing is the user's`() {
        val uri = cutShort()
        refuse(times = 1) {
            // A cloud drive can take minutes to give up, and the user doesn't wait
            phone.documents.had("notes.txt", "The user's", changed = System.currentTimeMillis() + 60_000)
            unreachable()
        }
        startAndCleanUp()

        assertIsLeftAloneAtTheStart(uri, "The user's")
    }

    @Test
    fun `a document whose last change isn't told is left alone after the first try`() {
        for (untold in listOf(null, 0L)) {
            val uri = cutShort()
            phone.documents.had("notes.txt", "Hel", changed = untold)
            refuse(times = 1, unreachable)
            assertIsLeftAloneAtTheStart(uri, "Hel")
        }
    }

    @Test
    fun `a document whose size isn't told is left alone after the first try`() {
        val uri = cutShort()
        phone.documents.tellsSize = false
        refuse(times = 1, unreachable)
        startAndCleanUp()
        assertIsLeftAlone(uri, "Hel")
    }

    @Test
    fun `a document that nothing can be asked about is still deleted at the first try`() {
        val uri = cutShort()
        phone.documents.describing = { unreachable() }
        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `a drive that can't be asked about a document it kept once is tried again later`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        startAndCleanUp()

        phone.documents.describing = { unreachable() }
        startAndCleanUp()
        assertIsKeptForLater(uri, "Hel")
        assertEquals("What can't be told to be the same isn't deleted", 1, asked)

        phone.documents.describing = {}
        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `a drive whose app isn't there for a while is tried again later`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        startAndCleanUp()

        phone.documents.goAway()
        startAndCleanUp()
        phone.documents.comeBack()
        assertIsKeptForLater(uri, "Hel")

        startAndCleanUp()
        assertIsDeleted(uri)
    }

    @Test
    fun `one that the user saves to again in the same run is no longer to be deleted`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.write(handle, "Hel").done()
        refuse(times = 1, unreachable)
        phone.discard(handle).done()
        assertIsKeptForLater(uri, "Hel")

        assertSavedAgainStays(uri)
    }

    @Test
    fun `one that the user saves to again after a start is no longer to be deleted`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        phone.startAgain()
        waitFor("the deletion to fail") { asked == 1 }

        phone.documents.lent += uri
        assertSavedAgainStays(uri)
    }

    @Test
    fun `one that the user chose again but didn't save to is theirs, and its permission goes`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        phone.startAgain()
        waitFor("the deletion to fail") { asked == 1 }
        phone.documents.lent += uri
        // Android ends the app before the new file is whole
        phone.write(phone.save(uri), "Who").done()
        assertEquals(emptyList<String>(), notes())
        val left = phone.disk()
        phone.end()

        phone.startAgain(left)
        phone.end()
        assertIsLeftAlone(uri, "Hel")
        assertEquals(1, asked)
    }

    @Test
    fun `one that the user saves to again is deleted when that save is cut short too`() {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.write(handle, "Hel").done()
        refuse(times = 1, unreachable)
        phone.discard(handle).done()

        val again = phone.save(uri)
        lateinit var overwriting: Phone.Disk
        phone.watch(uri, object : Watch() {
            override fun written() {
                overwriting = phone.disk()
            }
        })
        phone.write(again, "Whole").done()
        phone.finish(again).done()
        phone.end()

        phone.startAgain(overwriting)
        phone.end()
        assertIsDeleted(uri)
    }

    @Test
    fun `without its permission the document is left alone`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        startAndCleanUp()
        takeBackPermission(uri)

        startAndCleanUp()
        assertIsLeftAlone(uri, "Hel")
        assertEquals(1, asked)
    }

    @Test
    fun `without its permission the document is left alone at the first try too`() {
        val uri = cutShort()
        takeBackPermission(uri)

        startAndCleanUp()
        assertIsLeftAlone(uri, "Hel")
    }

    @Test
    fun `a note that an older version left is good for one try`() {
        val uri = leaveOldNote()
        startAndCleanUp()
        assertIsDeleted(uri)

        assertEquals(uri, leaveOldNote())
        refuse(times = 1, unreachable)
        assertIsLeftAloneAtTheStart(uri, "Hel")
    }

    /** A save cut short in a version that took no permission to read, and tried only once. */
    private fun leaveOldNote(): Uri {
        val uri = phone.documents.had("notes.txt", "Hel")
        val folder = File(phone.context.noBackupFilesDir, "unfinished-saves").apply { mkdirs() }
        File(folder, "0f8fad5b-d9cb-469f-a165-70867728950e").writeText(uri.toString())
        ShadowPermissions.lend(uri)
        phone.context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        return uri
    }

    @Test
    fun `a permission that no note is for goes at the start, and the others stay`() {
        val uri = cutShort()
        refuse(times = 1, unreachable)
        startAndCleanUp()
        val saved = phone.documents.had("saved.txt", "Whole")
        phone.context.contentResolver.takePersistableUriPermission(saved, Intent.FLAG_GRANT_WRITE_URI_PERMISSION)

        refuse(times = 1, unreachable)
        startAndCleanUp()
        assertEquals("Whole", phone.documents.read(saved))
        assertIsKeptForLater(uri, "Hel")
    }

    /** A save to a new document that Android's end of the app cuts short. The app isn't running afterwards. */
    private fun cutShort(): Uri {
        phone.start()
        val (uri, handle) = phone.saveNew()
        phone.write(handle, "Hel").done()
        endAt(phone.disk())
        return uri
    }

    /** The same while a document of the user's is overwritten with the whole new file. */
    private fun cutShortReplacing(): Uri {
        phone.start()
        val uri = phone.documents.had("notes.txt", "The old file")
        val handle = phone.save(uri)
        lateinit var overwriting: Phone.Disk
        phone.watch(uri, object : Watch() {
            override fun written() {
                overwriting = phone.disk()
            }
        })
        phone.write(handle, "New").done()
        phone.finish(handle).done()
        endAt(overwriting)
        return uri
    }

    /** Android ended the app when the disk was as in [left]. */
    private fun endAt(left: Phone.Disk) {
        phone.end()
        left.putBack()
        phone.documents.lent.clear()
    }

    /** The next [times] deletions fail as [how] does. */
    private fun refuse(times: Int, how: () -> Unit) {
        asks.set(0)
        phone.documents.deleting = { if (asks.incrementAndGet() <= times) how() }
    }

    /** The app starts, and has done what it could when it is closed. */
    private fun startAndCleanUp() {
        phone.startAgain()
        phone.end()
    }

    /** As Android does when the user clears it, or the drive's app is installed anew. */
    private fun takeBackPermission(uri: Uri) = phone.context.contentResolver.releasePersistableUriPermission(
        uri, Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
    )

    private fun assertSavedAgainStays(uri: Uri) {
        val handle = phone.save(uri)
        assertEquals("The new save has no note before it overwrites", emptyList<String>(), notes())
        phone.write(handle, "Whole").done()
        phone.finish(handle).done()
        phone.end()
        assertIsLeftAlone(uri, "Whole")

        startAndCleanUp()
        assertIsLeftAlone(uri, "Whole")
        assertEquals(1, asked)
    }

    /** The next start neither deletes the document nor asks for it, and then forgets it. */
    private fun assertIsLeftAloneAtTheStart(uri: Uri, content: String) {
        startAndCleanUp()
        assertIsLeftAlone(uri, content)
        assertEquals(1, asked)
    }

    private fun assertIsDeleted(uri: Uri) {
        assertNull(phone.documents.read(uri))
        assertEquals(emptyList<String>(), notes())
        assertEquals(emptyList<Uri>(), permissions())
    }

    /** There is no note of it any more, and no permission. */
    private fun assertIsLeftAlone(uri: Uri, content: String) {
        assertEquals(content, phone.documents.read(uri))
        assertEquals(emptyList<String>(), notes())
        assertEquals(emptyList<Uri>(), permissions())
    }

    private fun assertIsKeptForLater(uri: Uri, content: String) {
        assertEquals(content, phone.documents.read(uri))
        assertEquals(1, notes().size)
        assertEquals(listOf(uri), permissions())
    }

    private fun notes() = phone.appFiles().filter { "unfinished-saves" in it }

    private fun permissions() = phone.context.contentResolver.persistedUriPermissions.map { it.uri }
}
