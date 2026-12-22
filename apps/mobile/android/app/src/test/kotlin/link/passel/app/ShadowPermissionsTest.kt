package link.passel.app

import android.content.Intent
import android.net.Uri
import java.util.concurrent.CyclicBarrier
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

/** The other tests rely on [ShadowPermissions] to keep the permissions as a phone does, whatever the app's threads do. */
@RunWith(RobolectricTestRunner::class)
class ShadowPermissionsTest {
    @Test
    fun `threads that take, read and release permissions at once lose none and leave none behind`() {
        val write = Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        val context = RuntimeEnvironment.getApplication()
        val together = CyclicBarrier(THREADS)
        val threads = Executors.newFixedThreadPool(THREADS)

        try {
            val kept = List(THREADS) { thread ->
                threads.submit<List<Uri>> {
                    // Each its own, as the app's activity and its application have
                    val resolver = context.createAttributionContext("$thread").contentResolver
                    val uris = List(EACH) { Uri.parse("content://documents/$thread/$it") }
                    together.await(10, TimeUnit.SECONDS)
                    uris.forEachIndexed { n, uri ->
                        resolver.takePersistableUriPermission(uri, write)
                        check(resolver.persistedUriPermissions.any { it.uri == uri }) { "It was taken" }
                        if (n % 2 == 0) resolver.releasePersistableUriPermission(uri, write)
                    }
                    uris.filterIndexed { n, _ -> n % 2 != 0 }
                }
            }.flatMap { it.get() }

            assertEquals(
                kept.map { it.toString() }.sorted(),
                context.contentResolver.persistedUriPermissions.map { it.uri.toString() }.sorted(),
            )
        } finally {
            threads.shutdownNow()
        }
    }

    private companion object {
        const val THREADS = 8
        const val EACH = 100
    }
}
