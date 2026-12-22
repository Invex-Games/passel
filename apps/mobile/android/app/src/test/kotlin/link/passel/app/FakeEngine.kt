package link.passel.app

import io.flutter.embedding.engine.FlutterJNI
import io.flutter.plugin.common.FlutterException
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

/**
 * Flutter's engine with nothing behind it, and the test in Dart's place: [call] is what Dart does with a
 * `MethodChannel`, through the app's own channels and codec. robolectric.properties makes the methods that would be
 * native do nothing.
 */
class FakeEngine : FlutterJNI() {
    private val codec = StandardMethodCodec.INSTANCE
    private val ids = AtomicInteger()
    private val replies = ConcurrentHashMap<Int, Reply>()

    /** What the app has called in Dart: the channel and the method. Passel's own channels only, not Flutter's. */
    val callsToDart = CopyOnWriteArrayList<Pair<String, String>>()

    fun call(channel: String, method: String, arguments: Any? = null): Reply {
        val id = ids.incrementAndGet()
        val reply = Reply().also { replies[id] = it }
        val message = codec.encodeMethodCall(MethodCall(method, arguments))
        message.flip()
        handlePlatformMessage(channel, message, id, 0)
        return reply
    }

    override fun dispatchPlatformMessage(channel: String, message: ByteBuffer?, position: Int, responseId: Int) {
        if (!channel.startsWith("link.passel.app/")) return
        message!!.flip()
        callsToDart += channel to codec.decodeMethodCall(message).method
    }

    override fun invokePlatformMessageResponseCallback(responseId: Int, message: ByteBuffer, position: Int) {
        message.flip()
        replies.remove(responseId)!!.answer = runCatching { codec.decodeEnvelope(message) }
    }

    override fun invokePlatformMessageEmptyResponseCallback(responseId: Int) {
        replies.remove(responseId)!!.answer = Result.failure(NotImplementedError("No handler for the call"))
    }
}

/** What the app answers a call from Dart with, once it does. */
class Reply {
    internal var answer: Result<Any?>? = null

    val isGiven get() = answer != null

    /** Waits for the answer; fails the test when it is an error. */
    @Suppress("UNCHECKED_CAST")
    fun <T> value(): T {
        waitFor("an answer to Dart") { isGiven }
        return answer!!.getOrElse {
            throw AssertionError("The call failed with ${(it as? FlutterException)?.code ?: it}", it)
        } as T
    }

    /** Waits for the call to succeed. */
    fun done() {
        value<Any?>()
    }

    /** Waits for the error's code, which must be all that the error says: its text could name a file. */
    fun error(): String {
        waitFor("an error for Dart") { isGiven }
        val error = answer!!.exceptionOrNull() as? FlutterException
            ?: throw AssertionError("The call didn't fail with a code: $answer")
        check(error.message == null && error.details == null) { "The error says more than its code" }
        return error.code
    }
}
