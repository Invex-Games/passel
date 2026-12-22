package link.passel.app

import android.app.ActivityManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.ServiceCompat

/**
 * The foreground service that [Transfers] runs while a file is on its way, and at no other time. It does none of the
 * work: that it runs is what keeps the app's process going and lets it use the network.
 *
 * Android may refuse it, when the app isn't on the screen or the user has restricted its battery use, and since Android
 * 15 ends it once it has run for 6 hours of the last 24 without the user opening the app.
 */
class TransferService : Service() {
    private val wakeLock by lazy {
        getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "passel:transfer")
            .apply { setReferenceCounted(false) }
    }

    // What the notification says
    private var shown: Transfers.Notice? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val transfers = transfers
        val notice = transfers?.notice
        // The file has gone through already
        if (notice == null) {
            stopSelf()
            return START_NOT_STICKY
        }

        val isKept = try {
            ServiceCompat.startForeground(
                this,
                UNDER_WAY,
                transfers.notificationOf(notice),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
            !isBatteryRestricted()
        } catch (_: RuntimeException) {
            // The user has left the app since, or its time is up
            false
        }

        if (isKept) {
            running = this
            shown = notice
            stayAwake()
        } else {
            stopSelf()
        }
        transfers.answer(isKept)
        // The files are gone with the process, so there is nothing to start it again for
        return START_NOT_STICKY
    }

    /** Shows how far the files are. Each time is a sign that something moves. */
    fun show(notice: Transfers.Notice) {
        stayAwake()
        if (notice == shown) return
        shown = notice
        try {
            NotificationManagerCompat.from(this).notify(UNDER_WAY, transfers!!.notificationOf(notice))
        } catch (_: SecurityException) {
            // Notifications are off, which doesn't keep the service from running
        }
    }

    /**
     * With the screen off, the phone would sleep between two parts of the file. Whatever stands still is given up
     * within two minutes, by the uploads and the downloads themselves: if not even that happens, the phone may sleep.
     */
    private fun stayAwake() = wakeLock.acquire(AWAKE_MS)

    /** Android then takes startForeground without a word, but treats the app as if there were no service. */
    private fun isBatteryRestricted() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
        getSystemService(ActivityManager::class.java).isBackgroundRestricted

    /** Its time is up. Android ends the app if it goes on. */
    override fun onTimeout(startId: Int, fgsType: Int) = stopSelf()

    override fun onDestroy() {
        wakeLock.release()
        // Android takes the notification away, but one shown since it began to end the service would stay
        NotificationManagerCompat.from(this).cancel(UNDER_WAY)
        if (running === this) {
            running = null
            transfers?.stopped()
        }
    }

    companion object {
        /** Who wants the service to run, or null when nothing is on its way. */
        var transfers: Transfers? = null

        /** The service, once Android lets it run. */
        var running: TransferService? = null

        private const val UNDER_WAY = 1
        private const val AWAKE_MS = 3 * 60 * 1000L
    }
}
