package com.bennybar.kitzi.data

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import com.bennybar.kitzi.MainActivity
import com.bennybar.kitzi.R
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Long work the person started (saving a series sweep, Library Health's Fix All,
 * Shelfarr requests), carried on when the app goes to the background: a
 * foreground service keeps the app alive while it runs, its progress in a
 * notification. When Android won't start the service (the app is in the
 * background already), the job just runs as it would anyway.
 *
 * ```
 * BackgroundWork.run("Saving series", "12 books") { work ->
 *     for ((i, b) in books.withIndex()) {
 *         if (work.expired) break
 *         work.update(i, books.size, "${i + 1} of ${books.size}")
 *         …
 *     }
 * }
 * ```
 */
class BackgroundWork private constructor(val title: String, subtitle: String) {
    /** Android took the time back (the service's time limit ran out): the job stops as soon as it safely can. */
    @Volatile var expired = false
        internal set
    @Volatile internal var done = 0
    @Volatile internal var total = 0
    @Volatile internal var subtitle = subtitle

    /** The job's progress, shown in the notification. */
    fun update(done: Int, total: Int, subtitle: String) {
        this.done = done
        this.total = total
        this.subtitle = subtitle
        BackgroundWorkService.refresh()
    }

    companion object {
        internal const val CHANNEL = "com.bennybar.kitzi.channel.work"
        // The application's context only (see init): nothing to leak.
        @android.annotation.SuppressLint("StaticFieldLeak")
        internal lateinit var context: Context
            private set
        /** The jobs running now, oldest first (the newest is shown). */
        internal val running = CopyOnWriteArrayList<BackgroundWork>()

        fun init(context: Context) {
            this.context = context.applicationContext
            context.getSystemService(NotificationManager::class.java)
                .createNotificationChannel(NotificationChannel(CHANNEL, "Background work", NotificationManager.IMPORTANCE_LOW))
        }

        /** Runs [job], kept going in the background with its progress in a notification until it returns. */
        suspend fun run(title: String, subtitle: String, job: suspend (BackgroundWork) -> Unit) {
            val work = BackgroundWork(title, subtitle)
            running += work
            if (::context.isInitialized) {
                // Not allowed from the background (Android 12+): the job runs anyway.
                runCatching { ContextCompat.startForegroundService(context, Intent(context, BackgroundWorkService::class.java)) }
            }
            try {
                job(work)
            } finally {
                running -= work
                BackgroundWorkService.refresh()
            }
        }
    }
}

/** Keeps the app alive while [BackgroundWork] jobs run, showing the newest one's progress. */
class BackgroundWorkService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Always in the foreground first: a service started this way must be, even
        // when its job is done already.
        val n = notification()
        runCatching {
            if (Build.VERSION.SDK_INT >= 29) startForeground(ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            else startForeground(ID, n)
        }
        instance = this
        if (BackgroundWork.running.isEmpty()) finish()
        return START_NOT_STICKY
    }

    /** Android 15+: a data sync service's daily time is used up. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        BackgroundWork.running.forEach { it.expired = true }
        finish()
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    private fun finish() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
        if (instance === this) instance = null
    }

    private fun notification() = BackgroundWork.running.lastOrNull().let { w ->
        val open = PendingIntent.getActivity(
            this, ID, Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        NotificationCompat.Builder(this, BackgroundWork.CHANNEL)
            .setSmallIcon(R.drawable.ic_shortcut_book)
            .setContentTitle(w?.title ?: "Kitzi")
            .setContentText(w?.subtitle)
            .setProgress(w?.total ?: 0, w?.done ?: 0, (w?.total ?: 0) <= 0)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setContentIntent(open)
            .build()
    }

    companion object {
        private const val ID = 0x6b77 // "kw"
        @Volatile private var instance: BackgroundWorkService? = null

        /** Shows the newest job's progress; when none is left, the service goes. */
        internal fun refresh() {
            val s = instance ?: return
            if (BackgroundWork.running.isEmpty()) { s.finish(); return }
            runCatching { s.getSystemService(NotificationManager::class.java).notify(ID, s.notification()) }
        }
    }
}
