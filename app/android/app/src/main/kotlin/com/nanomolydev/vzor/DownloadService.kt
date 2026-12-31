package com.nanomolydev.vzor

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

/// Keeps the app's own downloads (lib/core/downloads.dart) going while it is in the background or
/// the screen is off: it downloads nothing itself, it holds the process, the processor and Wi-Fi.
class DownloadService : Service() {
    companion object {
        private const val ID = 7301
        private const val CHANNEL = "downloads"
        private var running: DownloadService? = null

        /// Asked for and not stopped since. A service asked for must first come up, then stop.
        private var wanted = false
        private var starting = false
        private var title = ""
        private var text = ""
        private var percent = -1

        /// False: Android doesn't allow it now (started from the background, or its daily hours are used up).
        fun show(context: Context, title: String, text: String, percent: Int): Boolean {
            this.title = title
            this.text = text
            this.percent = percent
            wanted = true
            running?.let {
                it.getSystemService(NotificationManager::class.java)?.notify(ID, it.note())
                return true
            }
            if (starting) return true
            return try {
                val i = Intent(context.applicationContext, DownloadService::class.java)
                starting = true
                if (Build.VERSION.SDK_INT >= 26) context.applicationContext.startForegroundService(i)
                else context.applicationContext.startService(i)
                true
            } catch (e: Exception) {
                starting = false
                android.util.Log.w("Vzor", "downloads service: $e")
                false
            }
        }

        fun stop() {
            wanted = false
            running?.end()
        }
    }

    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        starting = false
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                getSystemService(NotificationManager::class.java)?.createNotificationChannel(
                    NotificationChannel(CHANNEL, "Загрузки", NotificationManager.IMPORTANCE_LOW))
            }
            if (Build.VERSION.SDK_INT >= 29) startForeground(ID, note(), ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            else startForeground(ID, note())
        } catch (e: Exception) {
            android.util.Log.w("Vzor", "downloads service: $e")
            stopSelf()
            return START_NOT_STICKY
        }
        running = this
        if (!wanted) {
            end()
            return START_NOT_STICKY
        }
        hold()
        return START_NOT_STICKY
    }

    @Suppress("DEPRECATION")
    private fun hold() {
        if (wake != null) return
        try {
            wake = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "vzor:downloads").also { it.acquire() }
            wifi = (applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "vzor:downloads").also { it.acquire() }
        } catch (e: Exception) {
            android.util.Log.w("Vzor", "downloads locks: $e")
        }
    }

    @Suppress("DEPRECATION")
    private fun note(): Notification {
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else Notification.Builder(this)
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        }
        return b.setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(title)
            .setContentText(text)
            .setProgress(100, percent.coerceIn(0, 100), percent < 0)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .build()
    }

    private fun end() {
        running = null
        try {
            wake?.release()
            wifi?.release()
        } catch (e: Exception) {
        }
        wake = null
        wifi = null
        @Suppress("DEPRECATION")
        stopForeground(true)
        stopSelf()
    }

    /// Android 15 gives such a service six hours a day.
    override fun onTimeout(startId: Int, fgsType: Int) = end()

    /// The app was swiped away: its downloads stopped with it.
    override fun onTaskRemoved(rootIntent: Intent?) = end()

    override fun onDestroy() {
        if (running === this) end()
        super.onDestroy()
    }
}
