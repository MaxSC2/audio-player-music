package com.example.audio_player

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
import android.os.PowerManager

/**
 * Держит процесс приложения в foreground-состоянии, пока идёт проверка
 * дублей (SHA-256) или акустический скан. Сам скан выполняет Dart/Kotlin-мост;
 * сервис нужен только для того, чтобы Android не заморозил приложение при
 * свёрнутом экране.
 *
 * Сервис ничего не удаляет и не перемещает. Остановка скана из уведомления
 * лишь просит Dart прекратить текущую операцию.
 */
class AcousticScanService : Service() {

    companion object {
        private const val CHANNEL_ID = "neonwave_acoustic_scan"
        private const val NOTIFICATION_ID = 7411
        private const val ACTION_START = "com.example.audio_player.acoustic.START"
        private const val ACTION_CANCEL = "com.example.audio_player.acoustic.CANCEL"
        private const val EXTRA_TOTAL = "total"
        private const val EXTRA_TITLE = "title"
        private const val DEFAULT_TITLE = "Сканирование медиатеки"

        /** Вызывается при нажатии «Остановить» в уведомлении. */
        @Volatile
        var cancelHandler: (() -> Unit)? = null

        @Volatile
        private var instance: AcousticScanService? = null

        fun start(context: Context, total: Int, title: String? = null) {
            val intent = Intent(context, AcousticScanService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_TOTAL, total)
                putExtra(EXTRA_TITLE, title)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun update(checked: Int, total: Int, title: String?) {
            val running = instance ?: return
            running.checked = checked
            running.total = total
            running.currentTitle = title
            running.notifyProgress()
        }

        fun stop(context: Context) {
            instance?.stopSelf()
                ?: context.stopService(Intent(context, AcousticScanService::class.java))
        }
    }

    private var checked = 0
    private var total = 0
    private var serviceTitle: String = DEFAULT_TITLE
    private var currentTitle: String? = null
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        createChannel()
        // Декодирование и чтение файлов идут непрерывно, но между
        // операциями CPU не должен засыпать. Таймаут защищает от утечки,
        // если процесс всё же будет убит без onDestroy.
        runCatching {
            val power = getSystemService(PowerManager::class.java)
            wakeLock = power?.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "NeonWave:AcousticScan",
            )?.apply {
                setReferenceCounted(false)
                acquire(6 * 60 * 60 * 1000L)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_START -> {
                total = intent.getIntExtra(EXTRA_TOTAL, total)
                val requestedTitle = intent.getStringExtra(EXTRA_TITLE)?.trim()
                serviceTitle =
                    if (requestedTitle.isNullOrEmpty()) DEFAULT_TITLE
                    else requestedTitle
                checked = 0
                currentTitle = null
                startForegroundCompat(buildNotification())
            }

            ACTION_CANCEL -> {
                cancelHandler?.invoke()
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        runCatching { wakeLock?.release() }
        wakeLock = null
        stopForegroundCompat()
        super.onDestroy()
    }

    /**
     * Android 15+ ограничивает dataSync-сервис по времени. Если лимит
     * исчерпан, система вызывает onTimeout: аккуратно просим Dart остановить
     * скан и убираем уведомление, чтобы приложение не получило ANR.
     */
    override fun onTimeout(startId: Int) {
        cancelHandler?.invoke()
        stopSelf(startId)
    }

    private fun notifyProgress() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        manager.notify(NOTIFICATION_ID, buildNotification())
    }

    private fun startForegroundCompat(notification: Notification) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    private fun buildNotification(): Notification {
        val openIntent = packageManager.getLaunchIntentForPackage(packageName)
        val contentIntent = if (openIntent != null) {
            PendingIntent.getActivity(
                this,
                0,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        } else {
            null
        }
        val cancelIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, AcousticScanService::class.java).setAction(ACTION_CANCEL),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val text = if (total > 0) {
            "Проверено $checked из $total"
        } else {
            "Готовим скан…"
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        builder
            .setSmallIcon(R.drawable.ic_stat_acoustic)
            .setContentTitle(serviceTitle)
            .setContentText(text)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .setProgress(if (total > 0) total else 0, checked, total <= 0)
            .addAction(
                android.R.drawable.ic_media_pause,
                "Остановить",
                cancelIntent,
            )
        if (currentTitle != null) builder.setSubText(currentTitle)
        if (contentIntent != null) builder.setContentIntent(contentIntent)
        return builder.build()
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Сканирование медиатеки",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Прогресс проверки дублей и поиска похожих треков"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }
}
