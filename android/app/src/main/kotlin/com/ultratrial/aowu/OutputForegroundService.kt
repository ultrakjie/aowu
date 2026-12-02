package com.ultratrial.aowu

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * 输出期间的前台服务。
 *
 * 存在的唯一理由：BLE 连接与 100ms 帧循环都跑在 Flutter 引擎里。应用退到后台
 * 或锁屏后，没有前台服务的进程会被系统当作「可随时回收」的普通进程 ——
 * 现象就是「锁屏几分钟回来，输出早停了」。前台服务把进程钉在
 * 「用户可感知的运行中」，并顺带提供一个能实时看到强度的常驻通知。
 *
 * **本服务不碰蓝牙**：连接的持有者是 Flutter 侧。它只负责保活与展示，
 * 因此不在原生侧复制一份设备状态（两份状态迟早会不一致）。
 */
class OutputForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: DEFAULT_TITLE
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: ""
        val notification = buildNotification(this, title, text)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // Android 14 起必须显式声明类型；manifest 里也写了同一个值。
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_STICKY
    }

    override fun onDestroy() {
        super.onDestroy()
        stopForeground(STOP_FOREGROUND_REMOVE)
    }

    companion object {
        private const val CHANNEL_ID = "aowu_output"
        private const val NOTIFICATION_ID = 1001
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_TEXT = "text"
        private const val DEFAULT_TITLE = "AOWU"

        /** 启动（或复用）前台服务，并把通知内容换成最新的。 */
        fun start(context: Context, title: String, text: String) {
            val intent = Intent(context, OutputForegroundService::class.java).apply {
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        /**
         * 只更新通知内容，**不经过 startForegroundService**。
         *
         * Android 12+ 禁止在后台启动前台服务（ForegroundServiceStartNotAllowedException），
         * 而状态更新恰恰发生在后台。服务已经在运行时，直接覆盖同一个通知 ID 即可，
         * 既不会触发限制，也不需要重建服务。
         */
        fun update(context: Context, title: String, text: String) {
            ensureChannel(context)
            context.getSystemService(NotificationManager::class.java)
                ?.notify(NOTIFICATION_ID, buildNotification(context, title, text))
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, OutputForegroundService::class.java))
        }

        private fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(NotificationManager::class.java) ?: return
            if (manager.getNotificationChannel(CHANNEL_ID) != null) return
            val channel = NotificationChannel(
                CHANNEL_ID,
                "输出状态",
                // LOW：不出声、不振动、不弹横幅 —— 它是状态板，不是提醒。
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "显示当前通道强度与正在播放的波形"
                setShowBadge(false)
                enableVibration(false)
            }
            manager.createNotificationChannel(channel)
        }

        private fun buildNotification(context: Context, title: String, text: String): Notification {
            val launch = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val contentIntent = PendingIntent.getActivity(context, 0, launch, pendingFlags)

            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context)
            }

            return builder
                .setSmallIcon(R.drawable.ic_stat_output)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .setCategory(Notification.CATEGORY_SERVICE)
                .setContentIntent(contentIntent)
                .build()
        }
    }
}
