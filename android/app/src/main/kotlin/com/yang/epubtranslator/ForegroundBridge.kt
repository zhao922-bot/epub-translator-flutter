package com.yang.epubtranslator

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.app.ActivityCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

private const val REQUEST_POST_NOTIFICATIONS = 6003
/** Set once POST_NOTIFICATIONS has been requested on Android 13+. */
private const val KEY_ASKED_POST_NOTIFICATIONS = "asked_post_notifications"

/**
 * POST_NOTIFICATIONS is requested at most once per install: the
 * translation foreground service is exempt from it, so the service
 * starts regardless of the answer and nagging on every translation
 * would serve nothing.
 */
private fun MainActivity.hasAskedPostNotifications(): Boolean =
    getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        .getBoolean(KEY_ASKED_POST_NOTIFICATIONS, false)

private fun MainActivity.markAskedPostNotifications() {
    getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        .edit()
        .putBoolean(KEY_ASKED_POST_NOTIFICATIONS, true)
        .apply()
}

/** Opens the app's system settings page, so the user can grant a
 * permanently-denied permission by hand. */
internal fun MainActivity.openAppSettings(result: MethodChannel.Result) {
    try {
        val intent = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", packageName, null)
        ).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(intent)
        result.success(null)
    } catch (error: Exception) {
        result.error(
            "OPEN_SETTINGS_FAILED",
            "Unable to open app settings: ${error.message}",
            null
        )
    }
}

/**
 * Requests foreground execution for a translation started by the user.
 * On Android 13+ the notification permission is requested first, but
 * the service starts regardless: the translation itself must never be
 * blocked on that permission.
 */
internal fun MainActivity.startTranslationService(
    call: MethodCall,
    result: MethodChannel.Result,
    onStarted: () -> Unit,
) {
    val title = call.argument<String>("title")?.takeIf { it.isNotBlank() }
        ?: getString(R.string.app_name)
    val text = call.argument<String>("text").orEmpty()
    val stopLabel = call.argument<String>("stopLabel")?.takeIf { it.isNotBlank() }
        ?: "Stop"
    val timeoutText = call.argument<String>("timeoutText")?.takeIf { it.isNotBlank() }
        ?: "Background time limit reached — reopen the app to continue."
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
        PackageManager.PERMISSION_GRANTED &&
        !hasAskedPostNotifications()
    ) {
        // Denial hides notification controls, but does not prohibit
        // foreground execution. Avoid prompting again on every run.
        markAskedPostNotifications()
        try {
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_POST_NOTIFICATIONS
            )
        } catch (_: Exception) {
            // A failed request must not block the service start below.
        }
    }
    try {
        val intent = Intent(this, TranslationForegroundService::class.java).apply {
            putExtra(TranslationForegroundService.EXTRA_TITLE, title)
            putExtra(TranslationForegroundService.EXTRA_TEXT, text)
            putExtra(TranslationForegroundService.EXTRA_STOP_LABEL, stopLabel)
            putExtra(
                TranslationForegroundService.EXTRA_PAUSE_LABEL,
                call.argument<String>("pauseLabel"),
            )
            putExtra(
                TranslationForegroundService.EXTRA_RESUME_LABEL,
                call.argument<String>("resumeLabel"),
            )
            putExtra(TranslationForegroundService.EXTRA_TIMEOUT_TEXT, timeoutText)
            putExtra(
                TranslationForegroundService.EXTRA_RUN_ID,
                call.argument<String>("runId").orEmpty(),
            )
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            startForegroundService(intent)
        } else {
            startService(intent)
        }
        onStarted()
        result.success(null)
    } catch (error: Exception) {
        // Android 12+ throws when a foreground service is started while
        // the app is in the background and no exemption applies
        // (ForegroundServiceStartNotAllowedException, a subclass of
        // IllegalStateException; some OEMs throw SecurityException).
        // Report it distinctly so Dart can warn the user instead of
        // silently losing the keep-alive: the translation itself
        // continues in Dart either way.
        val denied = error is SecurityException ||
            error is IllegalStateException ||
            error.javaClass.simpleName ==
                "ForegroundServiceStartNotAllowedException"
        result.error(
            if (denied) "START_SERVICE_BACKGROUND_DENIED" else "START_SERVICE_FAILED",
            "Unable to start translation service: ${error.message}",
            null
        )
    }
}
