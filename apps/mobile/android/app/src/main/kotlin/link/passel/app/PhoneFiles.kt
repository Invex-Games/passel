package link.passel.app

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.view.WindowManager
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * Android's side of files (lib/files/phone_files.dart): its pickers, and reading and writing `content://` URIs a part
 * at a time, so that no file is ever whole in memory and none is copied to be sent. It asks for no storage permission:
 * the pickers and the share sheet lend Passel the one file each.
 *
 * An error reaches Dart as a code alone. An exception's own text may hold a file's name or path, which are never
 * logged or reported.
 */
class PhoneFiles(private val activity: Activity, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "link.passel.app/files")
    private val resolver: ContentResolver = activity.contentResolver
    private val main = Handler(Looper.getMainLooper())

    // A thread for each call under way: one waiting on a slow app, such as a cloud drive's, holds up no other
    private val threads = Executors.newCachedThreadPool()

    private val handles = AtomicInteger()
    private val readers = ConcurrentHashMap<Int, InputStream>()
    private val writers = ConcurrentHashMap<Int, Writer>()

    // Dart's calls that wait for a picker to close, at most one of each
    private var picking: MethodChannel.Result? = null
    private var saving: MethodChannel.Result? = null

    /** The copies made for other apps to open, each in a folder named after its item. */
    private val openedFolder = File(activity.cacheDir, "opened")
    private val authorityOfOpened = "${activity.packageName}.opened"

    // The files that are to replace one the user has, until they are whole
    private val replacementsFolder = File(activity.cacheDir, "replacements")

    /** A note for each file being saved, so that one that isn't finished is deleted at the next start at the latest. */
    private val unfinishedFolder = File(activity.noBackupFilesDir, "unfinished-saves")

    /**
     * The files that are to be deleted, by their addresses: those an earlier run didn't finish, and those this run
     * couldn't delete.
     */
    private val leftovers = ConcurrentHashMap<String, Unfinished>()

    // When the user was last asked where to save. Android can end the app while its picker is open, so on the disk
    private val saveAsked = File(activity.noBackupFilesDir, "save-asked")

    init {
        // What an earlier run left: it had no chance to tidy up if Android ended it. The cache goes here and now,
        // before Dart can ask for anything new in it
        quietly { replacementsFolder.deleteRecursively() }
        quietly { openedFolder.deleteRecursively() }
        unfinishedFolder.listFiles().orEmpty().forEach { note ->
            quietly {
                val uri = note.readText()
                leftovers.put(uri, Unfinished(Uri.parse(uri), note))?.deleteNote()
            }
        }
        // A lasting permission without a note is for a save that ended with the app, but isn't to be deleted. Android
        // allows an app only so many. Here and now, before a new save can take one
        quietly {
            resolver.persistedUriPermissions.map { it.uri }.filterNot { leftovers.containsKey(it.toString()) }.forEach(::release)
        }
        // Deleting a document can take a cloud drive's app seconds. Until it is done, claim waits for it
        val left = leftovers.keys.toList()
        threads.execute {
            left.forEach { uri -> leftovers.computeIfPresent(uri) { _, unfinished -> unfinished.takeUnless { it.delete() } } }
        }

        channel.setMethodCallHandler(this)
    }

    /** The activity is going: whatever is being saved isn't finished, so it is deleted. */
    fun dispose() {
        channel.setMethodCallHandler(null)
        readers.values.forEach { reader -> threads.execute { quietly { reader.close() } } }
        writers.values.forEach { writer -> threads.execute { quietly { writer.discard() } } }
        readers.clear()
        writers.clear()
        threads.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pick" -> pick(result)
            "open" -> inBackground(result, "unreadable") { open(Uri.parse(call.argument("uri"))) }
            "read" -> inBackground(result, "unreadable") { read(call.argument("handle")!!, call.argument("most")!!) }
            "close" -> inBackground(result, "unreadable") { readers.remove(call.argument("handle")!!)?.close() }
            "save" -> save(call.argument("name")!!, result)
            "copyToOpen" -> inBackground(result, "unwritable") {
                addWriter(copyToOpen(call.argument("id")!!, call.argument("name")!!))
            }
            "write" -> inBackground(result, "unwritable") {
                writer(call).write(call.argument("bytes")!!)
            }
            "finish" -> inBackground(result, "unwritable") {
                writer(call).finish()
                writers.remove(call.argument("handle")!!)
                null
            }
            "discard" -> inBackground(result, "unwritable") { writers.remove(call.argument("handle")!!)?.discard() }
            "view" -> view(call.argument("id")!!, call.argument("name")!!, call.argument("mediaType")!!, result)
            "forgetCopy" -> inBackground(result, "unwritable") {
                folderOf(call.argument("id")!!).deleteRecursively()
            }
            "forgetOpened" -> inBackground(result, "unwritable") { openedFolder.deleteRecursively() }
            "keepScreenOn" -> {
                // For when Android doesn't let TransferService run: it then cuts Passel off from the network seconds
                // after the screen locks. This needs no permission
                if (call.argument<Boolean>("on") == true) {
                    activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                result.success(null)
            }
            "moveToBack" -> result.success(activity.moveTaskToBack(true))
            else -> result.notImplemented()
        }
    }

    /**
     * Describes the files another app shared, for [answer] on the main thread: what Passel can read of [uris], and how
     * many it can't.
     */
    fun describeShared(uris: List<Uri>, answer: (files: List<Map<String, Any?>>, unreadable: Int) -> Unit) {
        threads.execute {
            val files = uris.filter(::isAnotherApps).map(::describe)
            main.post { answer(files, uris.size - files.size) }
        }
    }

    /** What a picker answered. True when it was one of this class's. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        val uri = data?.data?.takeIf { resultCode == Activity.RESULT_OK }

        when (requestCode) {
            PICK -> {
                val result = picking ?: return true
                picking = null
                if (uri == null) result.success(null) else inBackground(result, "unreadable") { describe(uri) }
            }
            SAVE -> {
                val result = saving
                saving = null
                when {
                    // Android ended the app while its picker was open: nothing is coming for the file it made
                    result == null -> uri?.let { threads.execute { quietly { if (isJustMade(it)) deleteDocument(it) } } }
                    uri == null -> result.success(null)
                    else -> inBackground(result, "unwritable") {
                        claim(uri)
                        addWriter(if (isJustMade(uri)) NewDocument(uri) else Replacement(uri))
                    }
                }
            }
            else -> return false
        }

        return true
    }

    private fun pick(result: MethodChannel.Result) {
        if (picking != null) return result.error("busy", null, null)

        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
        picking = result
        if (!start(intent, PICK)) {
            picking = null
            result.error("no-app", null, null)
        }
    }

    private fun save(name: String, result: MethodChannel.Result) {
        if (saving != null) return result.error("busy", null, null)

        // The type comes from the name's extension, or is none at all: for any other one Android would add its own
        // extension to the name, and report.docx would be saved as report.docx.zip
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(typeOf(name) ?: UNKNOWN_TYPE)
            .putExtra(Intent.EXTRA_TITLE, name)
        saving = result
        quietly { saveAsked.writeText(System.currentTimeMillis().toString()) }
        if (!start(intent, SAVE)) {
            saving = null
            result.error("no-app", null, null)
        }
    }

    @Suppress("DEPRECATION") // FlutterActivity isn't a ComponentActivity, which the newer way needs
    private fun start(intent: Intent, requestCode: Int): Boolean = try {
        activity.startActivityForResult(intent, requestCode)
        true
    } catch (_: ActivityNotFoundException) {
        false
    }

    /**
     * Whether [uri] is a file another app lent Passel. Any app can share to Passel, so a path, or one of Passel's own
     * files, is refused: only Passel could read it, and sending it would let the other app's share take it.
     */
    private fun isAnotherApps(uri: Uri): Boolean {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) return false
        // The authority may start with a user's id, as in 0@com.example.files
        val authority = uri.authority?.substringAfterLast('@') ?: return false
        return authority != authorityOfOpened &&
            activity.packageManager.resolveContentProvider(authority, 0)?.packageName != activity.packageName
    }

    private fun describe(uri: Uri): Map<String, Any?> {
        var name: String? = null
        var size: Long? = null

        // An app may answer with neither, or not at all: the file may be readable all the same
        quietly {
            resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use {
                if (it.moveToFirst()) {
                    val nameAt = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeAt = it.getColumnIndex(OpenableColumns.SIZE)
                    if (nameAt >= 0) name = it.getString(nameAt)
                    if (sizeAt >= 0 && !it.isNull(sizeAt)) size = it.getLong(sizeAt)
                }
            }
        }

        var type: String? = null
        quietly { type = resolver.getType(uri) }

        return mapOf(
            "uri" to uri.toString(),
            "name" to name,
            "size" to size,
            "type" to type,
            "extension" to type?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) },
        )
    }

    private fun open(uri: Uri): Map<String, Any?> {
        val file = resolver.openAssetFileDescriptor(uri, "r") ?: throw IOException()
        val handle = handles.incrementAndGet()
        // The length of a real file. A stream has none, whatever the other app says its size is
        val length = file.length.takeIf { it >= 0 }
        readers[handle] = file.createInputStream()
        return mapOf("handle" to handle, "length" to length)
    }

    private fun read(handle: Int, most: Int): ByteArray? {
        val buffer = ByteArray(most)
        val count = (readers[handle] ?: throw IOException()).read(buffer)
        return if (count < 0) null else if (count == most) buffer else buffer.copyOf(count)
    }

    private fun addWriter(writer: Writer): Int = handles.incrementAndGet().also { writers[it] = writer }

    private fun writer(call: MethodCall): Writer = writers[call.argument("handle")!!] ?: throw IOException()

    /** Opens the copy of the item [id] in another app, which may only read it. Answers with how that went. */
    private fun view(id: String, name: String, mediaType: String, result: MethodChannel.Result) {
        try {
            val type = typeOf(name) ?: mediaType
            // Android's installer refuses an app that may not install others, and closes without a word
            if (type == ANDROID_APP) return result.success("android-app")

            val copy = File(folderOf(id), name)
            if (!copy.isFile) return result.success("missing")

            val view = Intent(Intent.ACTION_VIEW)
                .setDataAndType(FileProvider.getUriForFile(activity, authorityOfOpened, copy), type)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            // Google Play services takes every file of no known type for a wallet pass, and closes again without a word
            // when it isn't one. Alone, Android would start it at once, and Open would seem to do nothing. The chooser
            // leaves it out, and says so itself when no other app is left
            activity.startActivity(
                if (type != UNKNOWN_TYPE) view
                else Intent.createChooser(view, null)
                    .putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, arrayOf(WALLET_PASSES))
            )
            result.success("opened")
        } catch (_: ActivityNotFoundException) {
            result.success("no-app")
        } catch (_: RuntimeException) {
            // An app that says it opens such files, but doesn't let others start it
            result.success("no-app")
        }
    }

    /** The folder of the item [id]'s copy. Ids are letters and digits, so none can name a folder elsewhere. */
    private fun folderOf(id: String): File {
        require(id.isNotEmpty() && id.all { it.isLetterOrDigit() })
        return File(openedFolder, id)
    }

    /** A new copy of the item [id] for [view]. The copies of other items go, but for those still being written. */
    private fun copyToOpen(id: String, name: String): Writer {
        val busy = writers.values.filterIsInstance<Copy>().map { it.folder.name }
        openedFolder.listFiles().orEmpty().filter { it.name !in busy }.forEach { it.deleteRecursively() }
        return Copy(folderOf(id), name)
    }

    /**
     * The user has chosen [uri] to save to: if an earlier save left it unfinished, it is no longer to be deleted. The
     * permission stays, for the new save, which gives it up.
     */
    private fun claim(uri: Uri) {
        leftovers.remove(uri.toString())?.deleteNote()
    }

    /** Where a file's bytes go. Nothing is opened, so nothing overwritten, before the first of them. */
    private abstract inner class Writer {
        private var out: OutputStream? = null
        private var isWhole = false

        protected abstract fun open(): OutputStream

        /** Every byte is written, and the file is about to be closed. */
        protected open fun written() {}

        protected abstract fun kept()

        protected abstract fun dropped()

        @Synchronized
        fun write(bytes: ByteArray) = (out ?: open().also { out = it }).write(bytes)

        /** The file is whole: an empty one has had no bytes, and is made here. */
        @Synchronized
        fun finish() {
            val stream = out ?: open().also { out = it }
            written()
            stream.close()
            kept()
            isWhole = true
        }

        /** The file won't be whole, so none of it stays. One finished while this waited for its turn does. */
        @Synchronized
        fun discard() {
            if (isWhole) return
            quietly { out?.close() }
            dropped()
        }
    }

    /**
     * The document [uri], which isn't whole, and the [note] of it on the disk, so that the next start deletes it if this
     * run can't.
     *
     * The note holds the address. Once the app has tried to delete the document, the note's name tells how often, and
     * what the document was at the first try. That is in the name because a file gets a new one at once or not at all,
     * even on a full disk: a note cut short could pass for one of a document that was never tried.
     */
    private inner class Unfinished(
        private val uri: Uri,
        private var note: File = File(unfinishedFolder, UUID.randomUUID().toString()),
    ) {
        fun remember() = quietly { write() }

        private fun write() {
            resolver.takePersistableUriPermission(uri, LASTING)
            unfinishedFolder.mkdirs()
            note.writeText(uri.toString())
        }

        fun deleteNote() {
            quietly { note.delete() }
        }

        /** The document is no longer the app's concern. Before Android 11, a permission once released can't be taken again. */
        fun forget() {
            deleteNote()
            release(uri)
        }

        /** Deletes the document now, or at a later start when that fails. */
        fun drop() {
            if (!delete()) leftovers[uri.toString()] = this
        }

        /**
         * Tries to delete the document, and answers whether that is over. If not, the note and the permission stay for
         * the next start to try again.
         *
         * By then the document may be the user's, who may have replaced or finished it. So only the first try, which is
         * the end of the save or the start after it, takes the document as it is. A later one deletes it only while its
         * size and the time of its last change are still the same, and leaves it alone when they aren't told: a part of
         * a file that stays is better than a whole one that goes.
         */
        fun delete(): Boolean {
            var isOver = true
            try {
                val (tries, before) = triesBefore()
                // Asked first: a deletion can take a cloud drive so long to fail that the user has saved there again
                val left = before ?: try { stateOf(uri) } catch (_: Exception) { null }
                isOver = left == null || !keep(tries + 1, left) || tries + 1 >= MOST_TRIES
                val isChanged = before != null && stateOf(uri) != before
                if (isChanged || DocumentsContract.deleteDocument(resolver, uri)) isOver = true
            } catch (_: SecurityException) {
                // The permission is gone, and doesn't come back
                isOver = true
            } catch (_: Exception) {
                // Whoever has the document can't be reached, or can't delete it now
            }
            if (isOver) forget()
            return isOver
        }

        private fun triesBefore(): Pair<Int, State?> {
            val name = note.name.split(',')
            return if (name.size < 4) 0 to null else name[1].toInt() to State(name[2].toLong(), name[3].toLong())
        }

        /** Keeps the note for the next start. False when that can't be done. */
        private fun keep(tries: Int, left: State): Boolean = try {
            val old = note
            note = File(unfinishedFolder, "${old.name.substringBefore(',')},$tries,${left.size},${left.changed}")
            // There is none any more when the document couldn't be closed
            if (!old.renameTo(note)) {
                old.delete()
                write()
            }
            true
        } catch (_: Exception) {
            false
        }
    }

    /** What the app that has a document says it is. The same twice means that nothing has changed it in between. */
    private data class State(val size: Long, val changed: Long)

    /**
     * What the document [uri] is, or null when there is none, or its size or the time of its last change isn't told.
     * Throws when the app that has it can't be asked: [resolver] itself would answer that as it does for no document.
     */
    private fun stateOf(uri: Uri): State? {
        val columns = arrayOf(DocumentsContract.Document.COLUMN_SIZE, DocumentsContract.Document.COLUMN_LAST_MODIFIED)
        (resolver.acquireUnstableContentProviderClient(uri) ?: throw IOException()).use { provider ->
            provider.query(uri, columns, null, null, null).use { answer ->
                if (answer == null || !answer.moveToFirst()) return null
                val (size, changed) = columns.map { column ->
                    answer.getColumnIndex(column).takeIf { it >= 0 && !answer.isNull(it) }?.let(answer::getLong)
                }
                // Some say 0 for a time they don't know
                return if (size == null || changed == null || changed <= 0) null else State(size, changed)
            }
        }
    }

    private fun release(uri: Uri) = quietly { resolver.releasePersistableUriPermission(uri, LASTING) }

    private fun overwrite(uri: Uri): OutputStream = resolver.openOutputStream(uri, "wt") ?: throw IOException()

    /** The file that Android's picker made where the user chose to save. */
    private inner class NewDocument(private val uri: Uri) : Writer() {
        private val unfinished = Unfinished(uri).also { it.remember() }

        override fun open(): OutputStream = overwrite(uri)

        // Not once it is closed: if the app ended in between, the next start would delete a whole file
        override fun written() = unfinished.deleteNote()

        override fun kept() = unfinished.forget()

        override fun dropped() = unfinished.drop()
    }

    /**
     * A file the user already had, and chose to replace. Android can't swap it for another, only empty it and write it
     * again, so the new one is kept in the cache until it is whole and there is room for it. Until then the old one is
     * left alone.
     */
    private inner class Replacement(private val uri: Uri) : Writer() {
        private val unfinished = Unfinished(uri)
        private val part = File(replacementsFolder, UUID.randomUUID().toString())
        private var isOverwriting = false

        override fun open(): OutputStream {
            replacementsFolder.mkdirs()
            return FileOutputStream(part)
        }

        override fun kept() {
            part.inputStream().use { whole ->
                if (lacksRoom(uri, part.length())) throw ErrnoException("write", OsConstants.ENOSPC)
                overwrite(uri).use { document ->
                    // Not before the document is open, which empties it: if the app ended in between, the next start
                    // would delete a file of the user's that nothing had touched
                    isOverwriting = true
                    unfinished.remember()
                    whole.copyTo(document, 256 * 1024)
                    // Before the document is closed, as in NewDocument
                    unfinished.deleteNote()
                }
            }
            unfinished.forget()
            quietly { part.delete() }
        }

        override fun dropped() {
            quietly { part.delete() }
            // Once overwritten, it holds neither the old file nor the whole new one
            if (isOverwriting) unfinished.drop() else unfinished.forget()
        }
    }

    /** A copy in the cache, for another app to open. It has its name only once it is whole. */
    private inner class Copy(val folder: File, private val name: String) : Writer() {
        // Its own, so that a copy given up late can't take away the one that follows it
        private val part = File(folder, ".${UUID.randomUUID()}")

        override fun open(): OutputStream {
            folder.mkdirs()
            return FileOutputStream(part)
        }

        override fun kept() {
            if (!part.renameTo(File(folder, name))) throw IOException()
        }

        override fun dropped() {
            part.delete()
        }
    }

    /**
     * Whether [uri] is certainly the empty file that Android's picker made for this save, not one the user already had,
     * which may be empty too. Where the time of its last change isn't told, it isn't certain.
     */
    private fun isJustMade(uri: Uri): Boolean = try {
        val changed = resolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_LAST_MODIFIED), null, null, null)?.use {
            if (it.moveToFirst() && !it.isNull(0)) it.getLong(0) else null
        }
        // Some file systems keep the time to two seconds only
        changed != null && changed >= saveAsked.readText().toLong() - 2000 &&
            resolver.openFileDescriptor(uri, "r")?.use { it.statSize == 0L } == true
    } catch (_: Exception) {
        false
    }

    /**
     * Whether it is certain that a file of [size] bytes doesn't fit where [uri] is, in the place of what is there. Only
     * Android's own storage is asked: to answer, a cloud drive's app would fetch the file it has there.
     */
    private fun lacksRoom(uri: Uri, size: Long): Boolean = try {
        uri.authority.orEmpty().substringAfterLast('@').startsWith("com.android.") &&
            resolver.openFileDescriptor(uri, "r")?.use {
                val disk = Os.fstatvfs(it.fileDescriptor)
                // A file takes up whole blocks
                fun blocks(bytes: Long) = (bytes + disk.f_frsize - 1) / disk.f_frsize
                it.statSize >= 0 && blocks(size) > blocks(it.statSize) + disk.f_bavail
            } == true
    } catch (_: Exception) {
        false
    }

    private fun deleteDocument(uri: Uri) {
        DocumentsContract.deleteDocument(resolver, uri)
    }

    private fun typeOf(name: String): String? = name.substringAfterLast('.', "").lowercase().takeIf { it.isNotEmpty() }
        ?.let { MimeTypeMap.getSingleton().getMimeTypeFromExtension(it) }

    /** Runs [work] off the main thread and answers with what it gives, or with [code] when it fails. */
    private fun inBackground(result: MethodChannel.Result, code: String, work: () -> Any?) {
        threads.execute {
            try {
                val value = work().takeIf { it != Unit }
                main.post { result.success(value) }
            } catch (e: Exception) {
                val said = if (isNoSpace(e)) "no-space" else code
                main.post { result.error(said, null, null) }
            }
        }
    }

    private fun isNoSpace(e: Exception): Boolean =
        generateSequence<Throwable>(e) { it.cause }.take(8).any { it is ErrnoException && it.errno == OsConstants.ENOSPC }

    /** For what may fail without anyone needing to know. */
    private inline fun quietly(work: () -> Unit) {
        try {
            work()
        } catch (_: Exception) {
        }
    }

    private companion object {
        // Any other plugin's request codes are its own: these only need to differ from them
        const val PICK = 0x5041
        const val SAVE = 0x5053

        // To read as well: a permission to write isn't one to ask what the document is
        const val LASTING = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION

        // Enough for days without a connection, since each start of the app is one try. Not without end, because some
        // documents can never be deleted, and Android keeps only so many permissions for an app: 128 before Android 11,
        // and 512 since
        const val MOST_TRIES = 50

        const val UNKNOWN_TYPE = "application/octet-stream"
        const val ANDROID_APP = "application/vnd.android.package-archive"
        val WALLET_PASSES =
            ComponentName("com.google.android.gms", "com.google.android.gms.pay.deeplink.AliasSavePkPassActivity")
    }
}
