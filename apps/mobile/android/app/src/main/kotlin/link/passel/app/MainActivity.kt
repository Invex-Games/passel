package link.passel.app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.core.content.IntentCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /**
     * What another app shared (lib/share/share_intents.dart): files, or else a text and its subject together, so a
     * share with no subject never keeps the last one's.
     */
    private class Share(val files: List<Uri>, val text: String?, val subject: String?)

    // The one Dart hasn't taken yet
    private var pendingShare: Share? = null
    private var shareChannel: MethodChannel? = null
    private var phoneFiles: PhoneFiles? = null
    private var transfers: Transfers? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // A restored activity, or one opened again from recents, still holds the share it started
        // with, which was handled then
        if (savedInstanceState == null) pendingShare = shared(intent)

        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)

        pendingShare = shared(intent) ?: return
        shareChannel?.invokeMethod("shared", null)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (phoneFiles?.onActivityResult(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val messenger = flutterEngine.dartExecutor.binaryMessenger

        // The system's animator duration scale, so the app's springs honour it (lib/theme/motion.dart)
        MethodChannel(messenger, "link.passel.app/motion")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "animatorDurationScale" -> result.success(
                        Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
                            .toDouble()
                    )
                    else -> result.notImplemented()
                }
            }

        // What the device list calls this phone (lib/push/push_store.dart): the name the user gave it in
        // Android's settings, or its maker and model
        MethodChannel(messenger, "link.passel.app/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "name" -> result.success(
                        Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
                            ?.takeIf { it.isNotBlank() }
                            ?: modelName()
                    )
                    else -> result.notImplemented()
                }
            }

        // Picking, reading, saving and opening files (lib/files/phone_files.dart)
        val files = PhoneFiles(this, messenger).also { phoneFiles = it }

        // Going on with a file in the background (lib/files/background_transfers.dart)
        transfers = Transfers(applicationContext, messenger)

        // A share to Passel: Dart takes it once, at start and each time "shared" says there's more
        shareChannel = MethodChannel(messenger, "link.passel.app/share").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeShare" -> {
                        val share = pendingShare
                        pendingShare = null
                        when {
                            share == null -> result.success(null)
                            share.files.isEmpty() ->
                                result.success(mapOf("text" to share.text, "subject" to share.subject))
                            else -> files.describeShared(share.files) { described, unreadable ->
                                result.success(mapOf("files" to described, "unreadable" to unreadable))
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        shareChannel?.setMethodCallHandler(null)
        shareChannel = null
        phoneFiles?.dispose()
        phoneFiles = null
        transfers?.dispose()
        transfers = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /** "Google Pixel 8", or just the model when it already starts with the maker's name. */
    private fun modelName(): String {
        val model = Build.MODEL.orEmpty()
        val maker = Build.MANUFACTURER.orEmpty().replaceFirstChar { it.titlecase() }
        return if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model".trim()
    }

    /**
     * What an ACTION_SEND or ACTION_SEND_MULTIPLE carries, or null for any other intent, one from recents, or one with
     * nothing in it. Files win over the text some apps send along with them, such as a caption, but a share of plain
     * text wins over the picture some apps send along with that, such as a preview of a link. Text comes with its
     * subject, such as the title of a page Chrome shares; Dart decides what that is worth (lib/api/outgoing.dart).
     */
    private fun shared(intent: Intent?): Share? {
        if (intent == null || (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return null

        return try {
            val files = when (intent.action) {
                Intent.ACTION_SEND ->
                    listOfNotNull(IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java))
                Intent.ACTION_SEND_MULTIPLE ->
                    IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
                        .orEmpty().filterNotNull()
                else -> return null
            }

            // Not always a String: some apps share styled text
            val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.takeIf { it.isNotBlank() }
            val isText = text != null && intent.type?.startsWith("text/plain") == true && files.none(::isMoreThanPicture)
            if (files.isNotEmpty() && !isText) return Share(files, null, null)

            text?.let { Share(emptyList(), it, intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT)?.toString()) }
        } catch (_: RuntimeException) {
            // Any app can send an intent, with extras that can't be read
            null
        }
    }

    /** Whether [uri] is a file of another type than a picture. One Passel isn't told the type of, it mostly can't read. */
    private fun isMoreThanPicture(uri: Uri): Boolean = try {
        contentResolver.getType(uri)?.startsWith("image/") == false
    } catch (_: RuntimeException) {
        false
    }
}
