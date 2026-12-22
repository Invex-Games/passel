package link.passel.app

import android.app.Notification
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android's side of going on in the background (lib/files/background_transfers.dart). While a file is on its way,
 * [TransferService] keeps the app running, and on the network, once the user has left it or the screen has locked. Dart
 * moves the file, and says when there is one and when there is none.
 *
 * Everything here runs on the main thread. No notification says which file it is about.
 */
class Transfers(private val context: Context, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    /** What there is to say of the files on their way: [failed] is for when the app is closed before they are done. */
    data class Notice(val title: String, val percent: Int?, val failed: String)

    private val channel = MethodChannel(messenger, "link.passel.app/transfers")
    private val notifications = NotificationManagerCompat.from(context)

    /** Null while nothing is on its way. */
    var notice: Notice? = null
        private set

    // Dart's calls that wait to hear whether Android lets the service run
    private val asking = mutableListOf<MethodChannel.Result>()

    init {
        notifications.createNotificationChannelsCompat(
            listOf(
                NotificationChannelCompat.Builder(UNDER_WAY, NotificationManagerCompat.IMPORTANCE_LOW)
                    .setName("Files on their way")
                    .setDescription("Shown while Passel sends or saves a file")
                    .setShowBadge(false)
                    .build(),
                NotificationChannelCompat.Builder(PROBLEMS, NotificationManagerCompat.IMPORTANCE_DEFAULT)
                    .setName("Files that didn't get through")
                    .setDescription("Shown when that happens while you are not in Passel")
                    .build(),
            )
        )
        // The user is in Passel now
        forgetFailed()
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "keep" -> keep(
                Notice(call.argument("title")!!, call.argument("percent"), call.argument("failed")!!),
                result,
            )
            "stop" -> {
                stop()
                result.success(null)
            }
            "tellFailed" -> {
                tellFailed(call.argument("title")!!, "Open Passel to see why.")
                result.success(null)
            }
            "forgetFailed" -> {
                forgetFailed()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    /** The activity is going, and Dart with it: whatever was on its way has stopped. */
    fun dispose() {
        channel.setMethodCallHandler(null)
        asking.clear()
        notice?.let { tellFailed(it.failed, "Passel was closed too soon.") }
        stop()
    }

    /** Answers Dart with whether the app goes on when the user leaves it. */
    private fun keep(now: Notice, result: MethodChannel.Result) {
        notice = now
        TransferService.transfers = this
        TransferService.running?.let {
            it.show(now)
            return result.success(true)
        }

        asking += result
        if (asking.size > 1) return
        try {
            // Not startForegroundService: it ends the app when the service is stopped before it has come to the
            // foreground, as after a small file. This one needs the app to be on the screen, and so does the other
            context.startService(Intent(context, TransferService::class.java)) ?: answer(false)
        } catch (_: RuntimeException) {
            answer(false)
        }
    }

    /** Android has let the service run, or hasn't. */
    fun answer(isKept: Boolean) {
        val waiting = asking.toList()
        asking.clear()
        waiting.forEach { it.success(isKept) }
    }

    /** Android ended the service, with a file still on its way. */
    fun stopped() {
        channel.invokeMethod("stopped", null)
    }

    private fun stop() {
        notice = null
        answer(false)
        // A new activity may have started the service since
        if (TransferService.transfers !== this) return
        TransferService.transfers = null
        TransferService.running = null
        context.stopService(Intent(context, TransferService::class.java))
    }

    fun notificationOf(notice: Notice): Notification = notification(UNDER_WAY, notice.title)
        .setProgress(100, notice.percent ?: 0, notice.percent == null)
        .setCategory(NotificationCompat.CATEGORY_PROGRESS)
        .setPriority(NotificationCompat.PRIORITY_LOW)
        .setOngoing(true)
        .setShowWhen(false)
        .build()

    /** Says nothing when the user has notifications off. */
    private fun tellFailed(title: String, text: String) = show(
        FAILED,
        notification(PROBLEMS, title)
            .setContentText(text)
            .setCategory(NotificationCompat.CATEGORY_ERROR)
            .setAutoCancel(true)
            .build(),
    )

    private fun forgetFailed() = notifications.cancel(TAG, FAILED)

    private fun show(id: Int, notification: Notification) {
        try {
            notifications.notify(TAG, id, notification)
        } catch (_: SecurityException) {
        }
    }

    private fun notification(channel: String, title: String) = NotificationCompat.Builder(context, channel)
        .setSmallIcon(R.drawable.ic_notification)
        .setContentTitle(title)
        .setOnlyAlertOnce(true)
        .setContentIntent(
            // As the launcher does, so that the app goes on where the user left it
            PendingIntent.getActivity(
                context,
                0,
                Intent(context, MainActivity::class.java)
                    .setAction(Intent.ACTION_MAIN)
                    .addCategory(Intent.CATEGORY_LAUNCHER)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_IMMUTABLE,
            )
        )

    private companion object {
        const val UNDER_WAY = "transfers"
        const val PROBLEMS = "transfer-problems"

        // With a tag of its own, it can't take the place of a new item's (lib/push/notifications.dart)
        const val TAG = "transfers"
        const val FAILED = 1
    }
}
