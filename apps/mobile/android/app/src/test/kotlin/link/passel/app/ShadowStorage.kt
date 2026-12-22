package link.passel.app

import android.system.Os
import android.system.StructStatVfs
import java.io.FileDescriptor
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.annotation.Resetter

/** How much room there is on the disk that a document is on, which Robolectric's own [Os] doesn't answer. */
@Implements(Os::class)
class ShadowStorage {
    companion object {
        const val BLOCK = 4096L

        /** The free blocks. */
        @Volatile
        var free = 1_000_000L

        @JvmStatic
        @Implementation
        @Suppress("UNUSED_PARAMETER")
        fun fstatvfs(fd: FileDescriptor): StructStatVfs =
            StructStatVfs(BLOCK, BLOCK, 2_000_000, free, free, 0, 0, 0, 0, 0, 255)

        @JvmStatic
        @Resetter
        fun reset() {
            free = 1_000_000L
        }
    }
}
