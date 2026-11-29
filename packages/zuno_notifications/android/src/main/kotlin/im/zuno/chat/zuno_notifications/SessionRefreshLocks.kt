package im.zuno.chat.zuno_notifications

import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

object SessionRefreshLocks {
    const val CHANNEL = "zuno/session_refresh"
    private const val TAG = "SessionRefreshLocks"
    private const val HOLD_LIMIT_MS = 60_000L

    private class Pending(val engine: Long, val result: MethodChannel.Result)

    private val main = Handler(Looper.getMainLooper())
    private val book = SessionRefreshBook()
    private val channels = HashMap<Long, MethodChannel>()
    private val pending = HashMap<Long, Pending>()
    private var lastRequest = 0L

    fun attach(engine: Long, messenger: BinaryMessenger) {
        val channel = MethodChannel(messenger, CHANNEL)
        channel.setMethodCallHandler { call, result -> handle(engine, call, result) }
        channels[engine] = channel
    }

    fun detach(engine: Long) {
        channels.remove(engine)?.setMethodCallHandler(null)
        pending.values.removeAll { it.engine == engine }
        grant(book.detached(engine))
    }

    private fun handle(engine: Long, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "acquire" -> {
                val request = ++lastRequest
                pending[request] = Pending(engine, result)
                grant(book.acquire(request, engine))
            }

            "release" -> {
                call.argument<Number>("token")?.let { grant(book.release(it.toLong())) }
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    private fun grant(request: Long?) {
        if (request == null) return
        val waiting = pending.remove(request) ?: return grant(book.release(request))
        try {
            waiting.result.success(request)
            main.postDelayed({ grant(book.release(request)) }, HOLD_LIMIT_MS)
        } catch (e: Exception) {
            Log.w(TAG, "Could not hand over the session refresh lock", e)
            grant(book.release(request))
        }
    }
}
