package com.apexflow.tools.transfer

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * The app's notices in the system's shade, asked for by lib/platform/android_notices.dart.
 *
 * MainActivity is exported, so any app can start it with any extra. A press is
 * therefore known by a random token made for that one notice: a guessed or
 * made up "accept" does nothing.
 */
object Notices {
    private const val TAG = "Notices"
    private const val CHANNEL = "com.apex.core/notices"
    const val EXTRA_TOKEN = "notice_token"

    private data class Press(val id: String, val action: String)

    private val presses = ConcurrentHashMap<String, Press>()
    private var channel: MethodChannel? = null

    /** Whose engine answers now; another activity ending must not end it. */
    private var owner: Any? = null

    fun attach(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        owner = context
        channel = MethodChannel(messenger, CHANNEL).also {
            it.setMethodCallHandler { call, result -> handle(app, call, result) }
        }
    }

    /** Nobody is left to answer: an old notice then only opens the app. */
    fun detach(context: Context) {
        if (owner !== context) return
        owner = null
        channel = null
        presses.clear()
        ReceivingService.stop()
    }

    /** Called on the main thread, by the activity or [NoticeReceiver]. */
    fun pressed(token: String?) {
        val press = presses[token ?: return] ?: return
        forget(press.id)
        channel?.invokeMethod("pressed", mapOf("id" to press.id, "action" to press.action))
    }

    private fun handle(app: Context, call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "show" -> result.success(show(app, call))
            "cancel" -> {
                val id = call.argument<String>("id")!!
                forget(id)
                NotificationManagerCompat.from(app).cancel(id, 0)
                result.success(null)
            }
            "startReceiving" -> {
                val notice = receivingNotice(app, call)
                result.success(ReceivingService.start(app, notice))
            }
            "stopReceiving" -> {
                forget(ReceivingService.NOTICE)
                ReceivingService.stop()
                result.success(null)
            }
            "transferring" -> {
                ReceivingService.keepAwake(call.arguments as Boolean)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun forget(id: String) {
        presses.entries.removeAll { it.value.id == id }
    }

    private fun token(id: String, action: String): String =
        UUID.randomUUID().toString().also { presses[it] = Press(id, action) }

    /** Opens the app; on a locked phone Android asks to unlock it first. */
    private fun opens(app: Context, id: String, action: String): PendingIntent {
        val token = token(id, action)
        val intent = Intent(app, MainActivity::class.java)
            .setAction(token) // two intents that differ in extras alone are one to Android
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(EXTRA_TOKEN, token)
        return PendingIntent.getActivity(app, 0, intent, PendingIntent.FLAG_IMMUTABLE)
    }

    /** Answers without opening the app. */
    private fun answers(app: Context, id: String, action: String): PendingIntent {
        val token = token(id, action)
        val intent = Intent(app, NoticeReceiver::class.java).setAction(token).putExtra(EXTRA_TOKEN, token)
        return PendingIntent.getBroadcast(app, 0, intent, PendingIntent.FLAG_IMMUTABLE)
    }

    private fun builder(app: Context, call: MethodCall, importance: Int): NotificationCompat.Builder {
        val channelId = call.argument<String>("channel")!!
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            app.getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(channelId, call.argument<String>("channelName")!!, importance)
            )
        }
        val body = call.argument<String>("body")!!
        return NotificationCompat.Builder(app, channelId)
            .setSmallIcon(R.drawable.ic_notice)
            .setContentTitle(call.argument<String>("title"))
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
    }

    /** False when the user turned the app's notices, or this kind of them, off. */
    private fun show(app: Context, call: MethodCall): Boolean {
        val id = call.argument<String>("id")!!
        val loud = call.argument<Boolean>("loud") == true
        forget(id)
        val b = builder(
            app, call,
            if (loud) NotificationManager.IMPORTANCE_HIGH else NotificationManager.IMPORTANCE_DEFAULT
        )
            .setAutoCancel(true)
            // A question is answered on this phone, not on a watch beside a locked one.
            .setLocalOnly(call.argument<String>("reject") != null)
            .setSilent(call.argument<Boolean>("silent") == true)
            .setPriority(if (loud) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
            .setContentIntent(opens(app, id, "open"))
        // Whoever holds a locked phone cannot answer for its owner: before
        // Android 12 only opening the app asks to unlock it.
        call.argument<String>("reject")?.let {
            b.addAction(
                NotificationCompat.Action.Builder(0, it, if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) answers(app, id, "reject") else opens(app, id, "reject"))
                    .setAuthenticationRequired(true).build()
            )
        }
        call.argument<String>("accept")?.let {
            b.addAction(
                NotificationCompat.Action.Builder(0, it, opens(app, id, "accept"))
                    .setAuthenticationRequired(true).build()
            )
        }
        // A question nobody waits on any more goes, even if the app died.
        call.argument<Int>("timeoutMs")?.let { b.setTimeoutAfter(it.toLong()) }

        val manager = NotificationManagerCompat.from(app)
        val off = !manager.areNotificationsEnabled() ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                manager.getNotificationChannel(call.argument<String>("channel")!!)?.importance ==
                NotificationManager.IMPORTANCE_NONE)
        if (off) {
            forget(id)
            return false
        }
        return try {
            manager.notify(id, 0, b.build())
            true
        } catch (e: SecurityException) {
            Log.w(TAG, "The system refused a notice: ${e.message}")
            forget(id)
            false
        }
    }

    private fun receivingNotice(app: Context, call: MethodCall): android.app.Notification {
        val id = ReceivingService.NOTICE
        forget(id)
        return builder(app, call, NotificationManager.IMPORTANCE_LOW)
            .setOngoing(true)
            .setSilent(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setContentIntent(opens(app, id, "open"))
            .apply {
                call.argument<String>("stop")?.let {
                    addAction(
                        NotificationCompat.Action.Builder(0, it, answers(app, id, "stop"))
                            .setAuthenticationRequired(true).build()
                    )
                }
            }
            .build()
    }
}

/** Takes the presses that do not open the app. Not exported. */
class NoticeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        Notices.pressed(intent.getStringExtra(Notices.EXTRA_TOKEN))
    }
}
