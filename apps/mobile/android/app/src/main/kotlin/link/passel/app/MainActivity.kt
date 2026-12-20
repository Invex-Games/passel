package link.passel.app

import android.content.Intent
import android.os.Bundle
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // What another app shared that Dart hasn't taken yet (lib/share/share_intents.dart): the text and
    // its subject together, so a share with no subject never keeps the last one's
    private var pendingShare: Map<String, String?>? = null
    private var shareChannel: MethodChannel? = null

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

        // A share to Passel: Dart takes it once, at start and each time "shared" says there's more
        shareChannel = MethodChannel(messenger, "link.passel.app/share").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "takeShare" -> {
                        result.success(pendingShare)
                        pendingShare = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        shareChannel?.setMethodCallHandler(null)
        shareChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /**
     * The text of an ACTION_SEND of plain text and its subject, such as the title of a page Chrome shares, or null for
     * any other intent or one from recents. Dart decides what the subject is worth (lib/api/outgoing.dart).
     */
    private fun shared(intent: Intent?): Map<String, String?>? {
        if (intent == null ||
            intent.action != Intent.ACTION_SEND ||
            intent.type?.startsWith("text/plain") != true ||
            (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        ) return null

        // Not always a String: some apps share styled text
        val text = intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()?.takeIf { it.isNotBlank() } ?: return null
        return mapOf("text" to text, "subject" to intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT)?.toString())
    }
}
