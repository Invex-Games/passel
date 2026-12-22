package link.passel.app

import android.Manifest
import android.app.ActivityManager
import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.NotificationManager
import android.app.Service
import android.content.ComponentName
import android.content.ContextWrapper
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Looper
import android.service.notification.StatusBarNotification
import io.flutter.embedding.engine.FlutterEngine
import java.time.Duration
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController
import org.robolectric.shadows.ShadowPowerManager
import org.robolectric.util.ReflectionHelpers

/**
 * Going on in the background, with the test in the place of Dart and of Android, which starts and ends the service a
 * moment after it is asked to.
 */
@RunWith(RobolectricTestRunner::class)
class TransfersTest {
    @get:Rule
    val phone = Phone()

    private val notifications get() = phone.context.getSystemService(NotificationManager::class.java)
    private val shown: List<StatusBarNotification> get() = notifications.activeNotifications.toList()

    /** The one the app's channels are on. */
    private val messenger
        get() = ReflectionHelpers.callInstanceMethod<FlutterEngine>(phone.activity, "getFlutterEngine").dartExecutor.binaryMessenger

    @Before
    fun forgetWakeLocks() = ShadowPowerManager.clearWakeLocks()

    @Test
    fun `the service is in the foreground from the first file until there is none`() {
        phone.start()
        assertFalse(isAskedFor())

        val answer = keep("Sending a file", 12)
        assertFalse("Dart must not hear it before Android has let the service run", answer.isGiven)
        val service = startService()

        assertTrue(answer.value())
        assertTrue(shadowOf(service.get()).isLastForegroundNotificationAttached)

        call("stop").done()
        assertTrue(isStopped())
        service.destroy()
        assertEquals("The app ended it itself", emptyList<String>(), callsToDart())
    }

    @Test
    fun `the notification shows how far the files are and opens Passel`() {
        phone.start()
        keep("Sending file 2 of 5", 40)
        val service = startService()
        val notification = shadowOf(service.get()).lastForegroundNotification

        assertEquals("Sending file 2 of 5", titleOf(notification))
        assertNull(textOf(notification))
        assertEquals(40, notification.extras.getInt(Notification.EXTRA_PROGRESS))
        assertEquals(100, notification.extras.getInt(Notification.EXTRA_PROGRESS_MAX))
        assertFalse(notification.extras.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE))
        assertTrue(notification.flags and Notification.FLAG_ONGOING_EVENT != 0)
        assertOpensPassel(notification)

        val channel = notifications.getNotificationChannel(notification.channelId)
        assertEquals("Without a sound", NotificationManager.IMPORTANCE_LOW, channel.importance)
        assertFalse(channel.canShowBadge())
    }

    @Test
    fun `the notification follows the files, in its place and with the same service`() {
        phone.start()
        keep("Sending file 1 of 2", 99)
        val service = startService()
        val id = shadowOf(service.get()).lastForegroundNotificationId

        assertTrue(keep("Sending file 2 of 2", null).value())

        assertFalse("A second service", isAskedFor())
        val now = shown.single()
        assertEquals(id, now.id)
        assertEquals("Sending file 2 of 2", titleOf(now.notification))
        assertTrue(now.notification.extras.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE))
        assertTrue(now.notification.flags and Notification.FLAG_ONLY_ALERT_ONCE != 0)
    }

    @Test
    fun `a file that is through before the service has started leaves none running`() {
        phone.start()
        val answer = keep()
        call("stop").done()
        assertFalse(answer.value())

        val service = startService()

        assertTrue(shadowOf(service.get()).isStoppedBySelf)
        assertNull(shadowOf(service.get()).lastForegroundNotification)
        service.destroy()
        assertEquals(emptyList<String>(), callsToDart())
    }

    @Test
    fun `a second file asks for no second service while Android starts the first`() {
        phone.start()
        val first = keep("Sending file 1 of 1")
        val second = keep("Sending file 1 of 2")
        val service = startService()

        assertFalse(isAskedFor())
        assertTrue(first.value())
        assertTrue(second.value())
        assertEquals("Sending file 1 of 2", titleOf(shadowOf(service.get()).lastForegroundNotification))
    }

    @Test
    fun `the service can start again for the next file`() {
        phone.start()
        keep()
        val first = startService()
        call("stop").done()
        first.destroy()

        val answer = keep()
        startService()

        assertTrue(answer.value())
    }

    @Test
    fun `Dart hears that Android doesn't let the app start a service`() {
        phone.start()
        val refusing = object : ContextWrapper(phone.context) {
            override fun startService(service: Intent): ComponentName = throw IllegalStateException("In the background")
        }
        val transfers = Transfers(refusing, messenger)

        assertFalse(keep().value())
        assertFalse("And again at the next try", keep().value())
        transfers.dispose()
    }

    @Test
    fun `Dart hears that Android doesn't let the service come to the foreground`() {
        phone.start()
        val answer = keep()
        val service = createService()
        shadowOf(service.get())
            .setThrowInStartForeground(ForegroundServiceStartNotAllowedException("Time limit already exhausted"))
        service.startCommand(0, 1)

        assertFalse(answer.value())
        assertTrue(shadowOf(service.get()).isStoppedBySelf)
        assertNull("Nothing keeps the phone awake", ShadowPowerManager.getLatestWakeLock())
        service.destroy()
        assertEquals("Dart knows already", emptyList<String>(), callsToDart())
    }

    @Test
    fun `Dart hears that the user has restricted the app's battery use`() {
        phone.start()
        shadowOf(phone.context.getSystemService(ActivityManager::class.java)).setBackgroundRestricted(true)
        val answer = keep()
        val service = startService()

        assertFalse(answer.value())
        assertTrue(shadowOf(service.get()).isStoppedBySelf)
    }

    @Test
    fun `the service ends when its time is up, and Dart hears it`() {
        phone.start()
        keep()
        val service = startService()

        service.get().onTimeout(1, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        assertTrue(shadowOf(service.get()).isStoppedBySelf)
        service.destroy()

        assertEquals(listOf("stopped"), callsToDart())
        assertFalse(isAwake())

        keep()
        assertTrue("Dart may ask again", isAskedFor())
    }

    @Test
    fun `nothing still says that a file is on its way once Android has ended the service`() {
        phone.start()
        keep("Sending a file", 40)
        val service = startService()

        service.get().onTimeout(1, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        // Dart hasn't heard of it yet
        keep("Sending a file", 41)
        service.destroy()

        assertEquals(emptyList<String>(), shown.map { titleOf(it.notification) })
    }

    @Test
    fun `the phone stays awake while the files move, and no longer`() {
        phone.start()
        keep()
        assertNull(ShadowPowerManager.getLatestWakeLock())
        val service = startService()
        assertTrue(isAwake())

        // As long as Dart says that something moves
        repeat(5) {
            pass(Duration.ofMinutes(2))
            keep("Sending a file", it)
            assertTrue(isAwake())
        }

        call("stop").done()
        service.destroy()
        assertFalse(isAwake())
    }

    @Test
    fun `the phone may sleep when nothing has moved for some minutes`() {
        phone.start()
        keep()
        startService()

        pass(Duration.ofMinutes(4))

        assertFalse(isAwake())
    }

    @Test
    fun `closing Passel with a file on its way ends the service and tells the user`() {
        phone.start()
        keep(failed = "Couldn't finish sending a file")
        val service = startService()

        phone.end()
        assertTrue(isStopped())
        service.destroy()

        val told = shown.single { it.tag != null }.notification
        assertEquals("Couldn't finish sending a file", titleOf(told))
        assertEquals("Passel was closed too soon.", textOf(told))
        assertOpensPassel(told)
    }

    @Test
    fun `closing Passel with nothing on its way says nothing`() {
        phone.start()
        keep()
        val service = startService()
        call("stop").done()
        service.destroy()

        phone.end()

        assertEquals(emptyList<String>(), told())
    }

    @Test
    fun `the service isn't there for an app that has gone`() {
        phone.start()
        keep()
        val service = createService()
        phone.end()

        assertEquals(Service.START_NOT_STICKY, service.get().onStartCommand(null, 0, 1))

        assertTrue(shadowOf(service.get()).isStoppedBySelf)
        assertNull(shadowOf(service.get()).lastForegroundNotification)
    }

    @Test
    fun `an app that goes leaves the service of the one that took its place`() {
        phone.start()
        val gone = Transfers(phone.context, messenger)
        keep()
        startService()
        Transfers(phone.context, messenger).also {
            assertTrue(keep("Saving a file").value())
            gone.dispose()

            assertFalse(isStopped())
            assertNotNull(TransferService.running)
            it.dispose()
        }
    }

    @Test
    fun `a failure is told once, until it is taken back`() {
        phone.start()
        call("tellFailed", "title" to "Couldn't finish sending a file").done()
        call("tellFailed", "title" to "Couldn't finish sending 2 files").done()

        assertEquals(listOf("Couldn't finish sending 2 files"), told())
        val notification = shown.single().notification
        assertEquals("Open Passel to see why.", textOf(notification))
        assertTrue(notification.flags and Notification.FLAG_AUTO_CANCEL != 0)
        assertOpensPassel(notification)
        assertEquals(
            NotificationManager.IMPORTANCE_DEFAULT,
            notifications.getNotificationChannel(notification.channelId).importance,
        )

        call("forgetFailed").done()
        assertEquals(emptyList<String>(), told())
    }

    @Test
    fun `opening Passel again takes back what was told`() {
        phone.start()
        keep()
        startService()
        phone.end()
        assertEquals(1, told().size)

        phone.start()

        assertEquals(emptyList<String>(), told())
    }

    @Test
    fun `the manifest has what Android asks of the service`() {
        val packages = phone.context.packageManager
        val service = packages.getServiceInfo(ComponentName(phone.context, TransferService::class.java), 0)
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC, service.foregroundServiceType)
        assertFalse(service.exported)

        val asked = packages.getPackageInfo(phone.context.packageName, PackageManager.GET_PERMISSIONS)
            .requestedPermissions!!.toSet()
        assertEquals(
            emptySet<String>(),
            setOf(
                Manifest.permission.FOREGROUND_SERVICE,
                Manifest.permission.FOREGROUND_SERVICE_DATA_SYNC,
                Manifest.permission.WAKE_LOCK,
            ) - asked,
        )
    }

    /** Calls the app as Dart does, and lets it do what that asks of it. */
    private fun call(method: String, vararg arguments: Pair<String, Any?>): Reply =
        phone.engine.call("link.passel.app/transfers", method, mapOf(*arguments)).also { pass(Duration.ZERO) }

    private fun keep(
        title: String = "Sending a file",
        percent: Int? = null,
        failed: String = "Couldn't finish sending a file",
    ): Reply = call("keep", "title" to title, "percent" to percent, "failed" to failed)

    /** Whether the app has asked Android for the service since the last [createService]. */
    private fun isAskedFor() = shadowOf(phone.context).peekNextStartedService() != null

    /** Whether the app has asked Android to end the service since the last time. */
    private fun isStopped() = shadowOf(phone.context).nextStoppedService != null

    private fun createService(): ServiceController<TransferService> {
        val intent = shadowOf(phone.context).nextStartedService ?: throw AssertionError("The app asked for no service")
        assertEquals(TransferService::class.java.name, intent.component!!.className)
        return Robolectric.buildService(TransferService::class.java, intent).create()
    }

    /** Android starts the service the app has asked for, and must not start it again once the app has gone. */
    private fun startService(): ServiceController<TransferService> = createService().also {
        assertEquals(Service.START_NOT_STICKY, it.get().onStartCommand(it.intent, 0, 1))
    }

    private fun callsToDart() =
        phone.engine.callsToDart.filter { it.first == "link.passel.app/transfers" }.map { it.second }

    private fun isAwake(): Boolean {
        val lock = ShadowPowerManager.getLatestWakeLock() ?: return false
        return lock.isHeld
    }

    private fun pass(time: Duration) = shadowOf(Looper.getMainLooper()).idleFor(time)

    /** The titles of the failures on show. The service's notification has no tag. */
    private fun told() = shown.filter { it.tag != null }.map { titleOf(it.notification) }

    private fun titleOf(notification: Notification) = notification.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()
    private fun textOf(notification: Notification) = notification.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()

    /** As the launcher does, so that it goes on where the user left it. */
    private fun assertOpensPassel(notification: Notification) {
        val tap = shadowOf(notification.contentIntent)
        assertTrue(tap.isActivity)
        assertTrue(tap.isImmutable)
        val intent = tap.savedIntent
        assertEquals(MainActivity::class.java.name, intent.component!!.className)
        assertEquals(Intent.ACTION_MAIN, intent.action)
        assertEquals(setOf(Intent.CATEGORY_LAUNCHER), intent.categories)
        assertNull(intent.extras)
    }
}
