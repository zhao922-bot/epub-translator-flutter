package com.yang.epubtranslator

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * User-visible foreground slot for a run in TranslationEngineHost.
 * Losing a screen is harmless. Losing this service must wind down the run.
 */
class TranslationForegroundService : Service() {

    private var lastTitle: String = "FolioFerry"
    private var state = TranslationNotificationState(runId = "", text = "")
    private var pauseLabel: String? = null
    private var resumeLabel: String? = null
    private var stopLabel: String = "Stop"
    private var timeoutText: String =
        "Background time limit reached — reopen the app to continue."
    private var hasStarted: Boolean = false

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        lastTitle = getString(R.string.app_name)
        instance = this
        createNotificationChannel()
    }

    override fun onDestroy() {
        if (instance === this) {
            instance = null
        }
        if (hasStarted) {
            // A normal stop already relinquished this run on the Dart channel.
            TranslationEngineHost.current?.interrupt(state.runId, timedOut = false)
        }
        hasStarted = false
        super.onDestroy()
    }

    /**
     * Android 15+ (API 35): the system invokes this when a dataSync
     * foreground service exhausts its background runtime budget (about 6
     * hours per 24h while the app stays in the background). If the service
     * does not stop promptly, the system kills the whole process with a
     * RemoteServiceException — losing the in-memory translation. This
     * callback is never invoked below API 35, so overriding it is safe on
     * every release (compileSdk 36). Reopening the app resets the budget,
     * so the final notification tells the user exactly that.
     */
    override fun onTimeout(startId: Int, fgsType: Int) {
        hasStarted = false
        state = state.copy(text = timeoutText)
        // Stop new paid requests even when no Activity is attached.
        TranslationEngineHost.current?.interrupt(state.runId, timedOut = true)
        try {
            // This overload is called only on API 35+. Keep a dismissible
            // notice after releasing the foreground slot.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(Service.STOP_FOREGROUND_DETACH)
            }
            val manager = NotificationManagerCompat.from(this)
            if (manager.areNotificationsEnabled() && isProgressChannelEnabled()) {
                manager.notify(NOTIFICATION_ID, buildNotification(ongoing = false))
            } else {
                rememberTimeout()
            }
        } catch (error: SecurityException) {
            // Notification permission can change between checking and posting.
            rememberTimeout()
        } finally {
            stopSelf()
        }
    }

    private fun rememberTimeout() {
        getSharedPreferences(TIMEOUT_PENDING_PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(KEY_TIMEOUT_PENDING, true)
            .apply()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val runId = intent?.getStringExtra(EXTRA_RUN_ID).orEmpty()
        if (TranslationEngineHost.current?.accepts(runId) != true) {
            // The run may already have completed while Android queued the start.
            if (!hasStarted) stopSelfResult(startId)
            return START_NOT_STICKY
        }
        intent?.getStringExtra(EXTRA_TITLE)?.takeIf { it.isNotBlank() }?.let {
            lastTitle = it
        }
        pauseLabel = intent?.getStringExtra(EXTRA_PAUSE_LABEL)?.takeIf { it.isNotBlank() }
        resumeLabel = intent?.getStringExtra(EXTRA_RESUME_LABEL)?.takeIf { it.isNotBlank() }
        intent?.getStringExtra(EXTRA_STOP_LABEL)?.takeIf { it.isNotBlank() }
            ?.let { stopLabel = it }
        intent?.getStringExtra(EXTRA_TIMEOUT_TEXT)?.takeIf { it.isNotBlank() }
            ?.let { timeoutText = it }
        // Progress can arrive before onStartCommand. Only consume the same
        // run's snapshot, and keep its chapter on a repeated start.
        if (!hasStarted || runId != state.runId) {
            state = TranslationNotificationState(runId, intent?.getStringExtra(EXTRA_TEXT).orEmpty())
            if (runId.isNotEmpty()) {
                pendingUpdate?.let { state = state.updatedBy(it) }
            }
            pendingUpdate = null
            hasStarted = true
        }
        try {
            startAsForeground()
        } catch (error: RuntimeException) {
            Log.w("FolioFerry", "Could not promote the translation service", error)
            hasStarted = false
            TranslationEngineHost.current?.interrupt(runId, timedOut = false)
            stopSelfResult(startId)
        }
        // The translation itself runs in Dart in this process: if the
        // process dies there is nothing for a restarted service to resume.
        return START_NOT_STICKY
    }

    private fun startAsForeground() {
        val notification = buildNotification()
        // FOREGROUND_SERVICE_TYPE_DATA_SYNC only exists on API 29+; older
        // releases use the no-type overload.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun postUpdate(update: TranslationNotificationState) {
        val next = state.updatedBy(update)
        if (next === state) return
        state = next
        NotificationManagerCompat.from(this).notify(NOTIFICATION_ID, buildNotification())
    }

    private fun buildNotification(ongoing: Boolean = true): Notification {
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(lastTitle)
            .setContentText(state.text.ifBlank { null })
            .setStyle(NotificationCompat.BigTextStyle().bigText(state.text))
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setOngoing(ongoing)
            .setOnlyAlertOnce(true)
            .setProgress(100, state.progress.coerceIn(0, 100), false)
            .setContentIntent(launchPendingIntent())
        if (ongoing) {
            if (state.runId.isNotEmpty()) {
                val paused = state.paused
                val label = if (paused) {
                    resumeLabel ?: getString(R.string.translation_resume)
                } else {
                    pauseLabel ?: getString(R.string.translation_pause)
                }
                val icon = if (paused) android.R.drawable.ic_media_play else android.R.drawable.ic_media_pause
                builder.addAction(icon, label, pausePendingIntent())
            }
            builder.addAction(
                android.R.drawable.ic_menu_close_clear_cancel,
                stopLabel,
                controlIntent(ACTION_STOP_TRANSLATION, null),
            )
        }
        return builder.build()
    }

    private fun pausePendingIntent(): PendingIntent = controlIntent(
        if (state.paused) ACTION_RESUME_TRANSLATION else ACTION_PAUSE_TRANSLATION,
        state.pauseRevision,
    )

    private fun controlIntent(command: String, revision: Int?): PendingIntent {
        val intent = Intent(this, TranslationControlReceiver::class.java).apply {
            action = command
            // Extras don't distinguish PendingIntents. Include both tokens in
            // the identity so a late tap can never acquire a new target.
            data = Uri.fromParts("folioferry", state.runId, revision?.toString())
        }
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_IMMUTABLE
        } else {
            0
        }
        return PendingIntent.getBroadcast(this, 2, intent, flags)
    }

    private fun launchPendingIntent(): PendingIntent? {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
            ?: return null
        var flags = PendingIntent.FLAG_UPDATE_CURRENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            flags = flags or PendingIntent.FLAG_IMMUTABLE
        }
        return PendingIntent.getActivity(this, 0, launchIntent, flags)
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        // The channel name is frozen by the system after first creation, so
        // localize it up front; a later in-app language switch won't rename
        // it, which matches platform behavior.
        val channelName =
            if (java.util.Locale.getDefault().language.startsWith("zh")) {
                "翻译进度"
            } else {
                "Translation progress"
            }
        val channel = NotificationChannel(
            CHANNEL_ID,
            channelName,
            NotificationManager.IMPORTANCE_LOW
        )
        manager.createNotificationChannel(channel)
    }

    /**
     * Whether the `translation_progress` channel can actually deliver: the
     * app-level `areNotificationsEnabled()` check is not enough, because the
     * user may disable this channel alone in system settings, in which case
     * posting is silently dropped. A deleted channel also counts as
     * undeliverable — the timeout must then take the persisted-flag path so
     * the next app start can surface it in-app.
     */
    private fun isProgressChannelEnabled(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        val manager = getSystemService(NotificationManager::class.java)
            ?: return false
        val channel = manager.getNotificationChannel(CHANNEL_ID)
        return channel != null &&
            channel.importance != NotificationManager.IMPORTANCE_NONE
    }

    companion object {
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_STOP_LABEL = "stopLabel"
        const val EXTRA_PAUSE_LABEL = "pauseLabel"
        const val EXTRA_RESUME_LABEL = "resumeLabel"
        const val EXTRA_TIMEOUT_TEXT = "timeoutText"
        /**
         * Opaque Dart-side run token (see AndroidServiceBridge). Tags
         * stashed notification updates so a start only consumes updates
         * from its own run.
         */
        const val EXTRA_RUN_ID = "runId"

        // All controls go through a private receiver and are scoped to a run.
        const val ACTION_STOP_TRANSLATION =
            "com.yang.epubtranslator.action.STOP_TRANSLATION"
        const val ACTION_PAUSE_TRANSLATION = "com.yang.epubtranslator.action.PAUSE_TRANSLATION"
        const val ACTION_RESUME_TRANSLATION = "com.yang.epubtranslator.action.RESUME_TRANSLATION"
        private const val CHANNEL_ID = "translation_progress"
        private const val NOTIFICATION_ID = 7001

        // Read and cleared via TranslationEngineHost when a screen is attached.
        const val TIMEOUT_PENDING_PREFS = "epub_translator_prefs"
        const val KEY_TIMEOUT_PENDING = "fgs_timeout_pending"

        @Volatile
        private var instance: TranslationForegroundService? = null

        private var pendingUpdate: TranslationNotificationState? = null

        // Channel calls, receiver actions and service events share the main thread.
        internal fun protects(runId: String?): Boolean {
            val service = instance ?: return false
            return TranslationEngineHost.current?.accepts(runId) == true &&
                service.hasStarted && service.state.runId == runId
        }

        internal fun requestPause(runId: String, revision: Int, target: Boolean) {
            val service = instance ?: return
            if (service.hasStarted && service.state.acceptsPauseRequest(runId, revision, target)) {
                TranslationEngineHost.current?.requestPause(runId, revision, target)
            }
        }

        /** Channel calls and service lifecycle callbacks run on the main thread. */
        internal fun updateNotification(update: TranslationNotificationState) {
            val service = instance
            if (service != null && service.hasStarted && service.state.runId == update.runId) {
                service.postUpdate(update)
            } else {
                // The previous service can still be alive until the new run's
                // onStartCommand arrives. Never post its successor's progress there.
                pendingUpdate = pendingUpdate?.takeIf { it.runId == update.runId }
                    ?.updatedBy(update) ?: update
            }
        }
    }
}

/** A tap can reach the live Dart run without launching an activity or starting a service. */
class TranslationControlReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val data = intent.data ?: return
        val runId = data.schemeSpecificPart ?: return
        if (!TranslationForegroundService.protects(runId)) return
        val target = when (intent.action) {
            TranslationForegroundService.ACTION_STOP_TRANSLATION -> {
                TranslationEngineHost.current?.requestStop(runId)
                return
            }
            TranslationForegroundService.ACTION_PAUSE_TRANSLATION -> true
            TranslationForegroundService.ACTION_RESUME_TRANSLATION -> false
            else -> return
        }
        val revision = data.fragment?.toIntOrNull() ?: return
        TranslationForegroundService.requestPause(runId, revision, target)
    }
}
