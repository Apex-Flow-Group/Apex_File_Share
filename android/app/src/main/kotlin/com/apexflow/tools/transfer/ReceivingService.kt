package com.apexflow.tools.transfer

import android.app.Notification
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import androidx.core.content.ContextCompat

/**
 * Keeps the app receiving while the user is in another app. The server itself
 * runs in Dart, in the activity's engine: this only tells Android not to stop
 * the process, so it ends with the activity and never restarts by itself.
 */
class ReceivingService : Service() {

    companion object {
        private const val TAG = "ReceivingService"
        const val NOTICE = "receiving"
        private const val NOTICE_NUMBER = 1

        private var running: ReceivingService? = null
        private var wanted: Notification? = null
        private var awake: PowerManager.WakeLock? = null

        // Android ends the app if a service it was asked to start stops
        // before showing its notice.
        private var starting = 0

        // Renewed by Dart while files move; a lost "off" ends by itself.
        private const val AWAKE_MS = 3 * 60_000L

        val isOn get() = wanted != null

        /** False when Android refuses, as it does while the app is in the background. */
        fun start(app: Context, notice: Notification): Boolean {
            wanted = notice
            if (running != null && starting == 0) {
                // Already up, in another language now.
                app.getSystemService(NotificationManager::class.java).notify(NOTICE_NUMBER, notice)
                return true
            }
            return try {
                starting++
                ContextCompat.startForegroundService(app, Intent(app, ReceivingService::class.java))
                true
            } catch (e: IllegalStateException) {
                Log.w(TAG, "Android refused the service: ${e.message}")
                starting--
                wanted = null
                false
            }
        }

        fun stop() {
            wanted = null
            keepAwake(false)
            // Not up yet: onStartCommand sees that nobody wants it.
            if (starting == 0) running?.stopSelf()
        }

        /** With the screen off the processor sleeps, and a transfer with it. */
        fun keepAwake(on: Boolean) {
            val service = running
            if (on && service != null) {
                val lock = awake ?: service.getSystemService(PowerManager::class.java)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "apex:transfer")
                    .apply { setReferenceCounted(false) }
                lock.acquire(AWAKE_MS)
                awake = lock
            } else if (!on) {
                awake?.let { if (it.isHeld) it.release() }
                awake = null
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        running = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        starting = 0
        val notice = wanted
        // Android demands a notice from every service it was asked to start,
        // even one that is no longer wanted.
        val shown = notice ?: androidx.core.app.NotificationCompat.Builder(this, NOTICE)
            .setSmallIcon(R.drawable.ic_notice).build()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTICE_NUMBER, shown, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            } else {
                startForeground(NOTICE_NUMBER, shown)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Android refused the foreground: ${e.message}")
            wanted = null
            stopSelf()
        }
        if (notice == null) stopSelf()
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) = stopSelf()

    override fun onDestroy() {
        keepAwake(false)
        running = null
        starting = 0
        wanted = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
