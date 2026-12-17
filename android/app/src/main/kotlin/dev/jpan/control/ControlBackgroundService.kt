package dev.jpan.control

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

/**
 * Foreground connected-device service that keeps Control alive in the
 * background while connected or waiting to return to the paired Wi-Fi.
 */
class ControlBackgroundService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "control:bg_keepalive").apply {
            setReferenceCounted(false)
            acquire(60 * 60 * 1000L)
        }
        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        val lockMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            WifiManager.WIFI_MODE_FULL_LOW_LATENCY
        } else {
            @Suppress("DEPRECATION")
            WifiManager.WIFI_MODE_FULL_HIGH_PERF
        }
        wifiLock = wm.createWifiLock(lockMode, "control:wifi_keepalive").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_MEDIA_PLAY_PAUSE -> {
                broadcastControlAction("media", "playPause")
                return START_STICKY
            }
            ACTION_MEDIA_NEXT -> {
                broadcastControlAction("media", "next")
                return START_STICKY
            }
            ACTION_DISCONNECT -> {
                broadcastControlAction("system", "disconnect")
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
        }

        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "Control Active"
        val status = intent?.getStringExtra(EXTRA_STATUS) ?: "Running in background"
        val notification = buildNotification(title, status)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: RuntimeException) {
        }
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        } catch (_: RuntimeException) {
        }
        super.onDestroy()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Control Background Connection",
                NotificationManager.IMPORTANCE_LOW
            )
            mgr.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(title: String, status: String): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val pending = PendingIntent.getActivity(this, 0, launchIntent, pendingFlags)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder
            .setContentTitle(title)
            .setContentText(status)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentIntent(pending)
            .setOngoing(true)
            .addAction(buildServiceAction(1, "Play/Pause", ACTION_MEDIA_PLAY_PAUSE))
            .addAction(buildServiceAction(2, "Next", ACTION_MEDIA_NEXT))
            .addAction(buildServiceAction(3, "Disconnect", ACTION_DISCONNECT))
            .build()
    }

    @Suppress("DEPRECATION")
    private fun buildServiceAction(
        requestCode: Int,
        label: String,
        action: String,
    ): Notification.Action {
        val intent = Intent(this, ControlBackgroundService::class.java).apply {
            this.action = action
        }
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val pending = PendingIntent.getService(this, requestCode, intent, flags)
        return Notification.Action.Builder(0, label, pending).build()
    }

    private fun broadcastControlAction(type: String, action: String) {
        val intent = Intent(ACTION_NOTIFICATION_CONTROL).apply {
            setPackage(packageName)
            putExtra(EXTRA_CONTROL_TYPE, type)
            putExtra(EXTRA_CONTROL_ACTION, action)
        }
        sendBroadcast(intent)
    }

    companion object {
        private const val CHANNEL_ID = "control_bg_channel"
        private const val NOTIFICATION_ID = 45824
        private const val ACTION_STOP = "dev.jpan.control.STOP_BG"
        private const val ACTION_MEDIA_PLAY_PAUSE = "dev.jpan.control.NOTIF_PLAY_PAUSE"
        private const val ACTION_MEDIA_NEXT = "dev.jpan.control.NOTIF_NEXT"
        private const val ACTION_DISCONNECT = "dev.jpan.control.NOTIF_DISCONNECT"
        const val ACTION_NOTIFICATION_CONTROL = "dev.jpan.control.NOTIFICATION_CONTROL"
        const val EXTRA_CONTROL_TYPE = "control_type"
        const val EXTRA_CONTROL_ACTION = "control_action"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_STATUS = "status"

        fun update(context: Context, active: Boolean, title: String, status: String) {
            if (!active) {
                context.stopService(Intent(context, ControlBackgroundService::class.java))
                return
            }
            val intent = Intent(context, ControlBackgroundService::class.java).apply {
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_STATUS, status)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: RuntimeException) {
                // Ignore if OS blocks background foreground-service start while app is backgrounded.
            }
        }
    }
}
