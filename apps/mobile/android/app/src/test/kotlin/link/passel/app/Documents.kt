package link.passel.app

import android.content.ContentProvider
import android.content.ContentValues
import android.content.pm.ProviderInfo
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import java.io.File
import java.io.FileNotFoundException
import java.nio.file.Files
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import org.robolectric.Robolectric

/**
 * Another app's documents, as Android's pickers and the share sheet lend them: the phone's own storage, or a cloud
 * drive's. They are files in a folder of their own, and as on a phone, Passel may use only those it was [lent], or took
 * a lasting permission for.
 */
class Documents : ContentProvider() {
    private lateinit var authority: String

    val folder: File = Files.createTempDirectory("documents").toFile()

    /** When each document last changed, by its name. One that isn't here has a provider that doesn't tell. */
    val changed = ConcurrentHashMap<String, Long>()

    /** What the running app may use: Android takes it back when the app ends. */
    val lent: MutableSet<Uri> = ConcurrentHashMap.newKeySet()

    /** How each document was opened: its name and the mode. */
    val opened = CopyOnWriteArrayList<Pair<String, String>>()

    /** Runs before a document is deleted, on the app's thread. */
    var deleting: (Uri) -> Unit = {}

    /** The new, empty document that Android's picker makes where the user chooses to save. */
    fun made(name: String): Uri = add(name, "", System.currentTimeMillis())

    /** A document the user already had. With no [changed], its provider doesn't tell when that was. */
    fun had(name: String, content: String, changed: Long? = System.currentTimeMillis() - 24 * 60 * 60 * 1000): Uri =
        add(name, content, changed)

    private fun add(name: String, content: String, at: Long?): Uri {
        File(folder, name).writeText(content)
        if (at == null) changed.remove(name) else changed[name] = at
        return DocumentsContract.buildDocumentUri(authority, name).also { lent += it }
    }

    /** Waits until the document is deleted. It isn't read meanwhile: Windows doesn't delete a file that is open. */
    fun waitUntilGone(uri: Uri) = waitFor("the document to go") { !file(uri).exists() }

    /** What is in the document, or null when it is gone. */
    fun read(uri: Uri): String? = file(uri).takeIf { it.exists() }?.readText()

    private fun file(uri: Uri) = File(folder, DocumentsContract.getDocumentId(uri))

    private fun checkLent(uri: Uri) {
        val isKept = context!!.contentResolver.persistedUriPermissions.any { it.uri == uri && it.isWritePermission }
        if (uri !in lent && !isKept) throw SecurityException("Passel has no permission for the document")
    }

    override fun onCreate() = true

    override fun attachInfo(context: android.content.Context?, info: ProviderInfo) {
        authority = info.authority
        super.attachInfo(context, info)
    }

    override fun query(
        uri: Uri, projection: Array<String>?, selection: String?, selectionArgs: Array<String>?, sortOrder: String?,
    ): Cursor {
        checkLent(uri)
        val file = file(uri)
        val answer = MatrixCursor(projection!!)
        if (!file.exists()) return answer
        answer.addRow(projection.map {
            when (it) {
                DocumentsContract.Document.COLUMN_LAST_MODIFIED -> changed[file.name]
                OpenableColumns.DISPLAY_NAME -> file.name
                OpenableColumns.SIZE -> file.length()
                else -> null
            }
        })
        return answer
    }

    override fun getType(uri: Uri): String? =
        android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(file(uri).extension)

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        checkLent(uri)
        val file = file(uri)
        opened += file.name to mode
        if (!file.exists()) throw FileNotFoundException()
        if (mode != "r") changed.computeIfPresent(file.name) { _, _ -> System.currentTimeMillis() }
        return ParcelFileDescriptor.open(file, ParcelFileDescriptor.parseMode(mode))
    }

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        // What DocumentsContract.deleteDocument asks of a provider
        check(method == "android:deleteDocument") { "Unexpected call: $method" }
        @Suppress("DEPRECATION")
        val uri = extras!!.getParcelable<Uri>("uri")!!
        checkLent(uri)
        deleting(uri)
        Files.delete(file(uri).toPath())
        return Bundle()
    }

    override fun insert(uri: Uri, values: ContentValues?) = throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<String>?) =
        throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<String>?) =
        throw UnsupportedOperationException()

    companion object {
        /** The provider of the phone's own storage and its SD card. */
        const val PHONE = "com.android.externalstorage.documents"
        const val CLOUD = "com.example.drive.documents"

        fun of(authority: String): Documents =
            Robolectric.buildContentProvider(Documents::class.java).create(authority).get()
    }
}
