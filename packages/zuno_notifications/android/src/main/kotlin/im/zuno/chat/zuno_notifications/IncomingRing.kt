package im.zuno.chat.zuno_notifications

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.Vibrator
import android.util.Log
import androidx.core.app.NotificationManagerCompat
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException

class AloudRing(val notification: Notification, val toneKey: String?)

object IncomingRing {
    const val NOTIFICATION_ID = 4002
    const val ACTION_TIMED_OUT = "im.zuno.chat.zuno_notifications.RING_TIMED_OUT"
    const val ACTION_DISMISSED = "im.zuno.chat.zuno_notifications.RING_DISMISSED"
    const val ACTION_DECLINED = "im.zuno.chat.zuno_notifications.RING_DECLINED"
    const val EXTRA_CALL_ID = "callId"
    private const val TAG = "IncomingRing"
    private const val RING_PREFERENCES = "zuno_ring"
    private const val TOKEN_KEY = "token"
    private const val BACKSTOP_WINDOW_MS = 5_000L
    private const val TIMEOUT_REQUEST_CODE = NOTIFICATION_ID * 16 + 2
    private const val DISMISS_REQUEST_CODE = NOTIFICATION_ID * 16 + 3
    private const val TONE_COPY = "zuno_ringtone"

    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }
    private var ringing: RememberedRing? = null
    private var player: MediaPlayer? = null
    private var vibrator: Vibrator? = null
    private var timeout: Runnable? = null
    private var aloud: AloudRing? = null

    @Synchronized
    fun <T> decide(context: Context, nowMs: Long, decision: (RingNow) -> T): T {
        val app = context.applicationContext
        val remembered = rememberedRing(app)
        return decision(
            RingNow(
                showing = showing(app, remembered),
                rememberedCallId = RingDecisions.remembersRing(remembered, nowMs),
            ),
        )
    }

    @Synchronized
    fun active(context: Context): RememberedRing? = context.applicationContext.let {
        showing(it, rememberedRing(it))
    }

    @Synchronized
    fun present(
        context: Context,
        ring: RememberedRing,
        token: String,
        notification: Notification,
        toneKey: String?,
        vibrationPattern: LongArray?,
        ringMs: Long,
        aloud: AloudRing? = null,
    ) {
        val app = context.applicationContext
        silence(app)
        ringPreferences(app).edit().putString(TOKEN_KEY, token).apply()
        FlutterStore.preferences(app).edit()
            .putString(FlutterStore.RINGING_CALL, ring.record())
            .apply()
        NotificationManagerCompat.from(app).notify(NOTIFICATION_ID, notification)
        ringing = ring
        player = toneKey?.let { startTone(app, it) }
        vibrator = vibrationPattern?.let { startVibration(app, it) }
        this.aloud = aloud
        armTimeout(app, ring.callId, ringMs)
    }

    private fun showing(app: Context, remembered: RememberedRing?): RememberedRing? {
        val inProcess = ringing
        val listed = inProcess == null && remembered != null &&
            app.getSystemService(NotificationManager::class.java)
                ?.activeNotifications
                ?.any { it.id == NOTIFICATION_ID } == true
        return RingDecisions.showingRing(inProcess, listed, remembered)
    }

    @Synchronized
    fun ringAloud(context: Context, callId: String) {
        val next = aloud ?: return
        if (ringing?.callId != callId) return
        aloud = null
        val app = context.applicationContext
        NotificationManagerCompat.from(app).notify(NOTIFICATION_ID, next.notification)
        player = next.toneKey?.let { startTone(app, it) }
    }

    @Synchronized
    fun silenceSound(callId: String) {
        if (ringing?.callId != callId) return
        aloud = aloud?.let { AloudRing(it.notification, null) }
        stopSound()
    }

    @Synchronized
    fun endFromServer(context: Context, callId: String, nowMs: Long) {
        val app = context.applicationContext
        FlutterStore.preferences(app).edit()
            .putLong(FlutterStore.RESOLVED_CALL_PREFIX + callId, nowMs)
            .apply()
        dismiss(app, callId)
    }

    @Synchronized
    fun dismiss(context: Context, callId: String?) {
        val app = context.applicationContext
        val decision = RingDecisions.cancel(
            callId,
            ringing?.callId,
            rememberedRing(app),
            System.currentTimeMillis(),
        )
        if (decision.forget) {
            FlutterStore.preferences(app).edit().remove(FlutterStore.RINGING_CALL).apply()
        }
        if (decision.dismiss) {
            NotificationManagerCompat.from(app).cancel(NOTIFICATION_ID)
            silence(app)
        }
    }

    @Synchronized
    fun stopFor(context: Context, callId: String?, takeDownNotification: Boolean) {
        if (!RingDecisions.stops(ringing?.callId, callId)) return
        val app = context.applicationContext
        if (takeDownNotification) NotificationManagerCompat.from(app).cancel(NOTIFICATION_ID)
        silence(app)
    }

    @Synchronized
    fun admitsLaunch(context: Context, intent: Intent): Boolean {
        val claimsRing = RingDecisions.claimsRing(
            intent.action,
            intent.getIntExtra(RingDecisions.NOTIFICATION_ID_EXTRA, -1),
            intent.getStringExtra(RingDecisions.ACTION_ID_EXTRA),
        )
        if (!claimsRing) return true
        return RingDecisions.tokenMatches(
            intent.getStringExtra(RingDecisions.TOKEN_EXTRA),
            ringPreferences(context.applicationContext).getString(TOKEN_KEY, null),
        )
    }

    fun dismissIntent(context: Context, callId: String): PendingIntent = PendingIntent.getBroadcast(
        context,
        DISMISS_REQUEST_CODE,
        stopIntent(context, ACTION_DISMISSED, callId),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    @Synchronized
    private fun startIfCurrent(prepared: MediaPlayer) {
        if (player === prepared) prepared.start()
    }

    @Synchronized
    private fun dropIfCurrent(failed: MediaPlayer, what: Int, extra: Int) {
        Log.w(TAG, "Ringtone failed ($what, $extra)")
        if (player === failed) player = null
        failed.release()
    }

    private fun silence(app: Context) {
        ringing = null
        aloud = null
        ringPreferences(app).edit().remove(TOKEN_KEY).apply()
        stopSound()
        timeout?.let { mainHandler.removeCallbacks(it) }
        timeout = null
        cancelTimeoutAlarm(app)
    }

    private fun stopSound() {
        player?.release()
        player = null
        try {
            vibrator?.cancel()
        } catch (e: Exception) {
            Log.w(TAG, "Could not stop the ring vibration", e)
        }
        vibrator = null
    }

    private fun ringPreferences(app: Context) =
        app.getSharedPreferences(RING_PREFERENCES, Context.MODE_PRIVATE)

    private fun rememberedRing(app: Context): RememberedRing? = RememberedRing.parse(
        runCatching {
            FlutterStore.preferences(app).getString(FlutterStore.RINGING_CALL, null)
        }.getOrNull(),
    )

    private fun startTone(app: Context, toneKey: String): MediaPlayer? {
        val tone = MediaPlayer()
        return try {
            tone.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
            setToneSource(app, tone, toneKey)
            tone.isLooping = true
            tone.setOnPreparedListener { startIfCurrent(it) }
            tone.setOnErrorListener { failed, what, extra ->
                dropIfCurrent(failed, what, extra)
                true
            }
            tone.prepareAsync()
            tone
        } catch (e: Exception) {
            Log.w(TAG, "Could not play the ringtone", e)
            tone.release()
            null
        }
    }

    private fun setToneSource(app: Context, tone: MediaPlayer, toneKey: String) {
        try {
            app.assets.openFd(toneKey).use {
                tone.setDataSource(it.fileDescriptor, it.startOffset, it.length)
            }
        } catch (e: FileNotFoundException) {
            FileInputStream(copiedTone(app, toneKey)).use { tone.setDataSource(it.fd) }
        }
    }

    private fun copiedTone(app: Context, toneKey: String): File {
        val bytes = app.assets.open(toneKey).use { it.readBytes() }
        val copy = File(app.cacheDir, TONE_COPY)
        if (copy.isFile && copy.readBytes().contentEquals(bytes)) return copy
        val partial = File(app.cacheDir, "$TONE_COPY.partial")
        partial.writeBytes(bytes)
        if (!partial.renameTo(copy)) throw FileNotFoundException("Could not keep $toneKey")
        return copy
    }

    @Suppress("DEPRECATION")
    private fun startVibration(app: Context, pattern: LongArray): Vibrator? = try {
        Vibration.vibrator(app)?.takeIf { it.hasVibrator() }?.also {
            it.vibrate(
                VibrationEffect.createWaveform(pattern, Vibration.amplitudes(pattern), 0),
                AudioAttributes.Builder()
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .build(),
            )
        }
    } catch (e: Exception) {
        Log.w(TAG, "Could not vibrate for the ring", e)
        null
    }

    private fun armTimeout(app: Context, callId: String, ringMs: Long) {
        val stop = Runnable { stopFor(app, callId, takeDownNotification = true) }
        timeout = stop
        mainHandler.postDelayed(stop, ringMs)
        try {
            app.getSystemService(AlarmManager::class.java)?.setWindow(
                AlarmManager.ELAPSED_REALTIME_WAKEUP,
                SystemClock.elapsedRealtime() + ringMs,
                BACKSTOP_WINDOW_MS,
                PendingIntent.getBroadcast(
                    app,
                    TIMEOUT_REQUEST_CODE,
                    stopIntent(app, ACTION_TIMED_OUT, callId),
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
        } catch (e: Exception) {
            Log.w(TAG, "Could not arm the ring timeout", e)
        }
    }

    private fun cancelTimeoutAlarm(app: Context) {
        try {
            val armed = PendingIntent.getBroadcast(
                app,
                TIMEOUT_REQUEST_CODE,
                stopIntent(app, ACTION_TIMED_OUT, null),
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE,
            ) ?: return
            app.getSystemService(AlarmManager::class.java)?.cancel(armed)
            armed.cancel()
        } catch (e: Exception) {
            Log.w(TAG, "Could not cancel the ring timeout", e)
        }
    }

    private fun stopIntent(context: Context, action: String, callId: String?): Intent =
        Intent(context, RingStopReceiver::class.java)
            .setAction(action)
            .putExtra(EXTRA_CALL_ID, callId)
}
