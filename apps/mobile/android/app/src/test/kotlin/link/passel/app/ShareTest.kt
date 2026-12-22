package link.passel.app

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Bundle
import android.os.Parcel
import android.os.Parcelable
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** What other apps share to Passel: any app can send any intent. */
@RunWith(RobolectricTestRunner::class)
class ShareTest {
    @get:Rule
    val phone = Phone()

    @Test
    fun `text comes with its subject, and once`() {
        phone.start(text("https://example.com").putExtra(Intent.EXTRA_SUBJECT, "Example"))

        assertEquals(mapOf("text" to "https://example.com", "subject" to "Example"), phone.takeShare())
        assertNull(phone.takeShare())
    }

    @Test
    fun `nothing is shared by a start of its own, or a blank text`() {
        phone.start()
        assertNull(phone.takeShare())
        phone.end()

        phone.start(text("  "))
        assertNull(phone.takeShare())
    }

    @Test
    fun `an activity from recents or restored doesn't share again`() {
        phone.start(text("Hello").addFlags(Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY))
        assertNull(phone.takeShare())
        phone.end()

        phone.start(text("Hello"), saved = Bundle())
        assertNull(phone.takeShare())
    }

    @Test
    fun `a share while the app runs tells Dart, and the newest wins`() {
        phone.start()
        phone.share(text("One").putExtra(Intent.EXTRA_SUBJECT, "First"))
        phone.share(text("Two"))
        // Not a share, so it takes nothing away
        phone.share(Intent(Intent.ACTION_MAIN))

        val told = "link.passel.app/share" to "shared"
        assertEquals(listOf(told, told), phone.engine.callsToDart)
        assertEquals(mapOf("text" to "Two", "subject" to null), phone.takeShare())
    }

    @Test
    fun `files are described, and those that can't be are counted`() {
        phone.start(files(phone.documents.had("a.txt", "One"), null, Uri.parse("file:///sdcard/b.txt")))
        val share = phone.takeShare()!!

        val file = (share["files"] as List<*>).single() as Map<*, *>
        assertEquals("a.txt", file["name"])
        assertEquals(3L, file["size"])
        assertEquals("text/plain", file["type"])
        assertEquals("txt", file["extension"])
        assertEquals(1, share["unreadable"])
    }

    @Test
    fun `a path is refused, and so is a file of Passel's own`() {
        phone.start()
        val own = phone.context.packageManager
            .getPackageInfo(phone.context.packageName, PackageManager.GET_PROVIDERS)
            .providers!!.flatMap { it.authority.split(';') }
        assertTrue("The app's file provider is missing: $own", "link.passel.app.opened" in own)
        val refused = own.map { "content://$it/opened/item1/notes.txt" } + listOf(
            "content://0@link.passel.app.opened/opened/item1/notes.txt",
            "content:/opened/item1/notes.txt",
            "file://${phone.context.dataDir}/shared_prefs/FlutterSecureStorage.xml",
            "${phone.context.dataDir}/shared_prefs/FlutterSecureStorage.xml",
        )

        for (uri in refused) {
            phone.share(file(Uri.parse(uri)))
            assertEquals(uri, mapOf("files" to emptyList<Any>(), "unreadable" to 1), phone.takeShare())
        }
    }

    @Test
    fun `files win over a caption`() {
        phone.start(file(phone.documents.had("a.jpg", "?")).setType("image/jpeg").putExtra(Intent.EXTRA_TEXT, "Look"))

        assertEquals(listOf("a.jpg"), names(phone.takeShare()))
    }

    @Test
    fun `plain text wins over a picture sent along with it`() {
        val text = mapOf("text" to "https://example.com", "subject" to null)
        val picture = phone.documents.had("preview.png", "?")
        val unknown = phone.documents.had("preview", "?")

        phone.start()
        phone.share(text("https://example.com").putExtra(Intent.EXTRA_STREAM, picture))
        assertEquals(text, phone.takeShare())
        phone.share(text("https://example.com").putExtra(Intent.EXTRA_STREAM, unknown))
        assertEquals(text, phone.takeShare())
    }

    @Test
    fun `a file that isn't a picture wins over plain text`() {
        phone.start(text("Minutes").putExtra(Intent.EXTRA_STREAM, phone.documents.had("minutes.pdf", "?")))

        assertEquals(listOf("minutes.pdf"), names(phone.takeShare()))
    }

    @Test
    fun `extras that can't be read share nothing, and stop nothing`() {
        phone.start(unreadable())
        assertNull(phone.takeShare())

        phone.share(unreadable())
        assertNull(phone.takeShare())

        phone.share(text("Hello"))
        assertEquals("Hello", phone.takeShare()!!["text"])
    }

    private fun text(text: String) = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)

    private fun file(uri: Uri) = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_STREAM, uri)

    private fun files(vararg uris: Uri?) = Intent(Intent.ACTION_SEND_MULTIPLE).setType("*/*")
        .putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(*uris))

    private fun names(share: Map<String, Any?>?) = (share!!["files"] as List<*>).map { (it as Map<*, *>)["name"] }

    /** An intent as it arrives from an app that put an object of a class only it has where the file should be. */
    private fun unreadable(): Intent {
        val sent = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_STREAM, OnlyTheSenderHasThis())
        val parcel = Parcel.obtain()
        sent.writeToParcel(parcel, 0)
        parcel.setDataPosition(0)
        return Intent.CREATOR.createFromParcel(parcel).also {
            parcel.recycle()
            // Android's own classes, without the test's
            it.setExtrasClassLoader(object : ClassLoader(Intent::class.java.classLoader) {
                override fun loadClass(name: String, resolve: Boolean): Class<*> {
                    if (name == OnlyTheSenderHasThis::class.java.name) throw ClassNotFoundException(name)
                    return super.loadClass(name, resolve)
                }
            })
        }
    }

    class OnlyTheSenderHasThis : Parcelable {
        override fun describeContents() = 0
        override fun writeToParcel(dest: Parcel, flags: Int) {}

        companion object {
            @JvmField
            val CREATOR = object : Parcelable.Creator<OnlyTheSenderHasThis> {
                override fun createFromParcel(source: Parcel) = OnlyTheSenderHasThis()
                override fun newArray(size: Int) = arrayOfNulls<OnlyTheSenderHasThis>(size)
            }
        }
    }
}
