package link.passel.app

import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // The system's animator duration scale, so the app's springs honour it (lib/theme/motion.dart)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "link.passel.app/motion")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "animatorDurationScale" -> result.success(
                        Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f)
                            .toDouble()
                    )
                    else -> result.notImplemented()
                }
            }
    }
}
