package link.passel.app

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.UriPermission
import android.net.Uri
import android.os.Bundle
import android.os.Looper
import android.os.ParcelFileDescriptor
import androidx.core.content.FileProvider
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterJNI
import io.flutter.embedding.engine.loader.FlutterLoader
import java.io.File
import java.io.OutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.rules.ExternalResource
import org.robolectric.Robolectric
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.util.ReflectionHelpers

/**
 * A phone with Passel on it: the real `MainActivity`, driven over its channels as Dart drives it, and the documents of
 * other apps. The app can be ended at any moment and started again from what was on the disk then ([startAgain]).
 */
class Phone : ExternalResource() {
    val context: Application get() = RuntimeEnvironment.getApplication()

    /** The documents on the phone's own storage. */
    lateinit var documents: Documents private set

    /** A cloud drive's. */
    val drive by lazy { Documents.of(Documents.CLOUD).also { folders += it.folder } }

    lateinit var engine: FakeEngine private set
    private var app: ActivityController<MainActivity>? = null
    private var threadsBefore = emptySet<Thread>()
    private val gates = mutableListOf<Gate>()
    private val folders = mutableListOf<File>()

    // Of the last picker the app opened for a file to save to. Android gives its answer to the app's next start, too
    private var savePicker = 0

    val activity: MainActivity get() = app!!.get()

    override fun before() {
        documents = Documents.of(Documents.PHONE).also { folders += it.folder }
        // It remembers the app's folders for as long as the process runs, and each test has new ones
        ReflectionHelpers.getStaticField<MutableMap<*, *>>(FileProvider::class.java, "sCache").clear()
        ShadowPermissions.forgetReleased()
    }

    override fun after() {
        try {
            end()
        } finally {
            FlutterInjector.reset()
            folders.forEach { it.deleteRecursively() }
        }
    }

    /** Starts the app, as [intent] does, or from [saved] state. */
    fun start(intent: Intent = Intent(Intent.ACTION_MAIN), saved: Bundle? = null) {
        engine = FakeEngine()
        FlutterInjector.reset()
        FlutterInjector.setInstance(
            FlutterInjector.Builder()
                .setFlutterLoader(NoLoader)
                .setFlutterJNIFactory(object : FlutterJNI.Factory() {
                    override fun provideFlutterJNI() = engine
                })
                .build()
        )
        threadsBefore = Thread.getAllStackTraces().keys
        app = Robolectric.buildActivity(MainActivity::class.java, intent).create(saved)
    }

    /** Another app shares to Passel while it runs. */
    fun share(intent: Intent) {
        app!!.newIntent(intent)
    }

    /** Android destroys the activity, and with it all that the app was doing. Waits until that is over. */
    fun end() {
        val ending = app ?: return
        app = null
        gates.forEach { it.open() }
        ending.destroy()
        appThreads().forEach { it.join(TimeUnit.SECONDS.toMillis(WAIT_SECONDS)) }
        check(appThreads().isEmpty()) { "The app's threads didn't end" }
        shadowOf(Looper.getMainLooper()).idle()
    }

    /**
     * Android ends the app without a word, with the disk as it was at [left], and the user starts it again. The old run
     * is destroyed first only so that it lets go of its files; whatever that changes on the disk is put back.
     */
    fun startAgain(left: Disk = disk()) {
        end()
        left.putBack()
        documents.lent.clear()
        start()
    }

    /**
     * The disk as it is now: the app's files, the documents, and the permissions Android keeps for the app. It is read
     * file by file, so not while another thread of the app may still change it.
     */
    fun disk() = Disk()

    /** The app's threads for its work on files. */
    private fun appThreads() =
        (Thread.getAllStackTraces().keys - threadsBefore).filter { it.name.startsWith("pool-") && it.isAlive }

    /** Waits until one of the app's threads waits for another that is in its way. */
    fun waitUntilHeldUp() = waitFor("a thread to wait for another") {
        appThreads().any { it.state == Thread.State.BLOCKED }
    }

    /** Calls `PhoneFiles` as lib/files/phone_files.dart does. */
    fun files(method: String, vararg arguments: Pair<String, Any?>): Reply =
        engine.call("link.passel.app/files", method, mapOf(*arguments))

    /** Takes what was shared, as lib/share/share_intents.dart does. */
    fun takeShare(): Map<String, Any?>? = engine.call("link.passel.app/share", "takeShare").value()

    /** Dart asks where to save a file: Android's picker opens. */
    fun askWhereToSave(name: String = "notes.txt"): Reply {
        val reply = files("save", "name" to name)
        waitFor("the picker") { shadowOf(activity).peekNextStartedActivityForResult() != null }
        savePicker = shadowOf(activity).nextStartedActivityForResult.requestCode
        return reply
    }

    /** The user chooses [uri] in the picker for a file to save to, or goes back when it is null. */
    @Suppress("DEPRECATION") // The newer one needs the app's run that opened the picker, which may be over
    fun choose(uri: Uri?) {
        uri?.let(ShadowPermissions::lend)
        shadowOf(activity).callOnActivityResult(
            savePicker,
            if (uri == null) Activity.RESULT_CANCELED else Activity.RESULT_OK,
            uri?.let { Intent().setData(it) },
        )
    }

    /** Starts a save to [uri], through the picker, and answers with the handle to write with. */
    fun save(uri: Uri): Int {
        val handle = askWhereToSave()
        choose(uri)
        return handle.value()
    }

    /** A save to a new document, which the picker makes: its address and the handle to write with. */
    fun saveNew(name: String = "notes.txt"): Pair<Uri, Int> {
        val handle = askWhereToSave(name)
        // Made while the picker is open, as Android does
        val uri = documents.made(name)
        choose(uri)
        return uri to handle.value()
    }

    fun write(handle: Int, text: String): Reply = files("write", "handle" to handle, "bytes" to text.toByteArray())
    fun finish(handle: Int): Reply = files("finish", "handle" to handle)
    fun discard(handle: Int): Reply = files("discard", "handle" to handle)

    /** Has the app write [uri] through a stream the test can stand in the way of. */
    fun watch(uri: Uri, watch: Watch) {
        shadowOf(context.contentResolver).registerOutputStreamSupplier(uri) {
            watch.opening()
            val document = ParcelFileDescriptor.AutoCloseOutputStream(
                context.contentResolver.openFileDescriptor(uri, "wt")!!
            )
            object : OutputStream() {
                override fun write(b: Int) = write(byteArrayOf(b.toByte()))

                override fun write(b: ByteArray, off: Int, len: Int) {
                    document.write(b, off, len)
                    watch.written()
                }

                override fun close() {
                    document.close()
                    watch.closed()
                }
            }
        }
    }

    /** A place where a thread of the app waits until the test, or its end, lets it go on. */
    fun gate() = Gate().also { gates += it }

    /** The paths of what is in the app's cache and its other files. None is opened, as in [Documents.waitUntilGone]. */
    fun appFiles(): Set<String> = listOf(context.cacheDir, context.noBackupFilesDir).flatMap(::filesIn).toSet()

    private fun filesIn(folder: File) = folder.walk().filter { it.isFile }.map { it.relativeTo(folder).path }.toList()

    inner class Disk {
        private val folders = listOf(context.cacheDir, context.noBackupFilesDir, documents.folder)
        private val files = folders.associateWith { folder ->
            filesIn(folder).associateWith { File(folder, it).readBytes() }
        }
        private val changed = HashMap(documents.changed)
        private val kept = context.contentResolver.persistedUriPermissions.map { it.uri to modesOf(it) }

        fun putBack() {
            for ((folder, was) in files) {
                folder.listFiles().orEmpty().forEach { check(it.deleteRecursively()) { "Still in use: $it" } }
                was.forEach { (path, bytes) -> File(folder, path).apply { parentFile!!.mkdirs() }.writeBytes(bytes) }
            }
            documents.changed.clear()
            documents.changed.putAll(changed)

            val resolver = context.contentResolver
            resolver.persistedUriPermissions.forEach { resolver.releasePersistableUriPermission(it.uri, modesOf(it)) }
            ShadowPermissions.forgetReleased()
            kept.forEach { (uri, modes) -> resolver.takePersistableUriPermission(uri, modes) }
        }

        private fun modesOf(permission: UriPermission) =
            (if (permission.isReadPermission) Intent.FLAG_GRANT_READ_URI_PERMISSION else 0) or
                (if (permission.isWritePermission) Intent.FLAG_GRANT_WRITE_URI_PERMISSION else 0)
    }

    // There is no engine to load
    private object NoLoader : FlutterLoader(FlutterJNI(), Executors.newSingleThreadExecutor()) {
        override fun startInitialization(applicationContext: Context) {}
        override fun startInitialization(applicationContext: Context, settings: Settings) {}
        override fun ensureInitializationComplete(applicationContext: Context, args: Array<String>?) {}
        override fun initialized() = true
        override fun findAppBundlePath() = "flutter_assets"
    }
}

/** What a test does while the app overwrites a document. Any of it may throw, as the provider's app could. */
open class Watch {
    /** Before the document is opened, which empties it. */
    open fun opening() {}

    /** After each part. */
    open fun written() {}

    /** Once it is closed. */
    open fun closed() {}
}

/** See [Phone.gate]. */
class Gate {
    private val reached = CountDownLatch(1)
    private val opened = CountDownLatch(1)

    /** Waits here, on the app's thread, until the gate is open. */
    fun pass() {
        reached.countDown()
        check(opened.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "The gate stayed shut" }
    }

    /** Waits until a thread is at the gate. */
    fun waitUntilReached() = waitFor("a thread at the gate") { reached.count == 0L }

    fun open() = opened.countDown()
}

private const val WAIT_SECONDS = 20L

/** Waits for [condition], and runs what is posted to the main thread meanwhile. */
fun waitFor(what: String, condition: () -> Boolean) {
    val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(WAIT_SECONDS)
    while (true) {
        shadowOf(Looper.getMainLooper()).idle()
        if (condition()) return
        if (System.nanoTime() > end) throw AssertionError("Waited $WAIT_SECONDS seconds for $what")
        Thread.sleep(1)
    }
}
