package link.passel.app

import android.content.ContentResolver
import android.content.UriPermission
import android.net.Uri
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.shadows.ShadowContentResolver

/**
 * The lasting permissions for documents, which several of the app's threads may take and release at once, as when it
 * closes with more than one save under way. On a phone a service of Android's keeps them: it does one thing at a time,
 * and answers with a copy. Robolectric's own shadow keeps them in one plain list for every [ContentResolver] and hands
 * out that list itself, so a permission could stay after its release, a null could take the place of one, and reading
 * them could fail. robolectric.properties puts this shadow in its place for every test.
 *
 * It is as strict as Android 10 and older ones were: a permission that was released can't be taken again, until the user
 * chooses the document once more ([lend]).
 */
@Implements(ContentResolver::class)
class ShadowPermissions : ShadowContentResolver() {
    @Implementation
    override fun takePersistableUriPermission(uri: Uri, modeFlags: Int) = lock.withLock {
        if (uri in released) throw SecurityException("The permission was released")
        super.takePersistableUriPermission(uri, modeFlags)
    }

    @Implementation
    override fun releasePersistableUriPermission(uri: Uri, modeFlags: Int) = lock.withLock {
        released += uri
        super.releasePersistableUriPermission(uri, modeFlags)
    }

    @Implementation
    override fun getPersistedUriPermissions(): List<UriPermission> =
        lock.withLock { super.getPersistedUriPermissions().toList() }

    companion object {
        // One for all, as the list is. Not a monitor: Phone.waitUntilHeldUp would take a thread that waits here for one
        // that the app itself holds up
        private val lock = ReentrantLock()
        private val released = mutableSetOf<Uri>()

        /** The user chooses [uri], so that Passel may take a lasting permission for it. */
        fun lend(uri: Uri) = lock.withLock { released -= uri }

        /** Nothing was released yet: another test, or another moment of this one. */
        fun forgetReleased() = lock.withLock { released.clear() }
    }
}
