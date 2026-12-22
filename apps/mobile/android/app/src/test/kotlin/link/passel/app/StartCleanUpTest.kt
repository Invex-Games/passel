package link.passel.app

import android.app.Activity
import android.net.Uri
import io.flutter.plugin.common.BinaryMessenger
import java.io.File
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner

/**
 * The app's start deletes what an earlier run left unfinished: in its cache at once, and the documents in the
 * background, since each can take a cloud drive seconds. Meanwhile the user may choose one of them to save to.
 */
@RunWith(RobolectricTestRunner::class)
class StartCleanUpTest {
    @get:Rule
    val phone = Phone()

    /** The document whose deletion is under way, and waits at [deleting]. */
    private lateinit var first: Uri

    /** The document whose turn comes after it. */
    private lateinit var second: Uri

    private lateinit var deleting: Gate

    private fun startWithTwoLeftovers() {
        phone.start()
        val left = List(2) { n ->
            val (uri, handle) = phone.saveNew("left-$n.txt")
            phone.write(handle, "Unfinis").done()
            uri
        }

        // Ended first, because a run that is closed deletes its documents too, and those aren't to wait
        val disk = phone.disk()
        phone.end()

        deleting = phone.gate()
        val deleted = mutableListOf<Uri>()
        phone.documents.deleting = { uri ->
            deleted += uri
            if (deleted.size == 1) deleting.pass()
        }
        phone.startAgain(disk)
        deleting.waitUntilReached()
        first = deleted.single()
        second = left.single { it != first }
    }

    @Test
    fun `the cache is empty before Dart can ask for anything new in it`() {
        phone.start()
        phone.write(phone.files("copyToOpen", "id" to "item1", "name" to "notes.txt").value(), "Hel").done()
        phone.write(phone.save(phone.documents.had("notes.txt", "Old")), "Ne").done()
        val left = phone.disk()
        phone.end()
        left.putBack()
        val parts = phone.context.cacheDir.walk().filter { it.isFile }.toList()
        assertEquals(2, parts.size)
        // Enough of them that deleting them in the background would take longer than the start
        parts.forEach { part -> repeat(200) { File(part.parentFile, "part-$it").createNewFile() } }

        val whenDartCanAsk = mutableListOf<Set<String>>()
        val files = PhoneFiles(
            Robolectric.buildActivity(Activity::class.java).create().get(),
            object : BinaryMessenger {
                override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
                    if (handler != null) whenDartCanAsk += phone.context.cacheDir.walk().filter { it.isFile }.map { it.name }.toSet()
                }

                override fun send(channel: String, message: ByteBuffer?) {}
                override fun send(channel: String, message: ByteBuffer?, reply: BinaryMessenger.BinaryReply?) {}
            },
        )
        files.dispose()

        assertEquals(listOf(emptySet<String>()), whenDartCanAsk)
    }

    @Test
    fun `both documents go when the user leaves them alone`() {
        startWithTwoLeftovers()
        deleting.open()
        phone.end()

        assertNull(phone.documents.read(first))
        assertNull(phone.documents.read(second))
        assertEquals(emptySet<String>(), phone.appFiles().filter { "unfinished-saves" in it }.toSet())
    }

    @Test
    fun `one that the user saves to before its turn stays, also at the next start`() {
        startWithTwoLeftovers()
        phone.documents.lent += second
        val handle = phone.save(second)
        deleting.open()
        phone.write(handle, "Whole").done()
        phone.finish(handle).done()
        // Closing the app waits for the clean-up, so its turn has come and gone
        phone.end()
        assertEquals("Whole", phone.documents.read(second))

        phone.startAgain()
        phone.end()
        assertEquals("Whole", phone.documents.read(second))
        assertNull(phone.documents.read(first))
    }

    @Test
    fun `a save to the one being deleted waits until it is gone, so that nothing new is deleted`() {
        startWithTwoLeftovers()
        phone.documents.lent += first
        val handle = phone.askWhereToSave()
        phone.choose(first)
        phone.waitUntilHeldUp()
        assertFalse(handle.isGiven)

        deleting.open()
        // The document is gone, so the save can't be finished, and says so
        val writer = handle.value<Int>()
        assertNull(phone.documents.read(first))
        phone.write(writer, "Whole").done()
        assertEquals("unwritable", phone.finish(writer).error())
    }
}
