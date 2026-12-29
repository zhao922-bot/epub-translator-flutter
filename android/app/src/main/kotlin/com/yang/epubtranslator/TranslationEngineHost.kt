package com.yang.epubtranslator

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Own the running Flutter engine, never a second translation isolate. Android
 * may remove or replace the Activity while a foreground translation is live.
 * Only UI operations require an attached host. All calls run on the main looper.
 */
internal class TranslationEngineHost private constructor(
    private val app: Context,
    val engine: FlutterEngine,
) : MethodChannel.MethodCallHandler {
    private val owner = TranslationEngineOwner<MainActivity>()
    private val main = Handler(Looper.getMainLooper())
    val protectedImports = ProtectedImportPaths()
    private val channel = MethodChannel(
        engine.dartExecutor.binaryMessenger,
        "epub_translator_flutter/android_export",
    ).also { it.setMethodCallHandler(this) }

    fun detach(activity: MainActivity) {
        owner.clearIfBound(activity)
        releaseIfIdle()
    }

    private fun releaseIfIdle() {
        if (!owner.canRelease) return
        // Flutter still needs the engine during its own detach sequence.
        // A replacement screen can attach before this message runs.
        main.post {
            if (current === this && owner.canRelease) {
                current = null
                // A scheduled interruption fallback must not retain this engine.
                main.removeCallbacksAndMessages(null)
                channel.setMethodCallHandler(null)
                engine.destroy()
            }
        }
    }

    fun accepts(runId: String?): Boolean = owner.accepts(runId)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val activity = owner.current
        when (call.method) {
            "appDocumentsDirectory" -> result.success(app.filesDir.absolutePath)
            "setProtectedImportPaths" -> {
                protectedImports.replace(call.argument<List<String>>("paths").orEmpty())
                result.success(null)
            }
            "startTranslationService" -> {
                val id = call.argument<String>("runId").orEmpty()
                if (activity == null || id.isBlank()) {
                    result.error("START_SERVICE_BACKGROUND_DENIED", "No attached screen or run", null)
                } else {
                    activity.startTranslationService(call, result) { owner.start(id) }
                }
            }
            "isTranslationServiceRunning" ->
                result.success(TranslationForegroundService.protects(call.argument<String>("runId")))
            "updateTranslationNotification" -> {
                val id = call.argument<String>("runId").orEmpty()
                if (owner.accepts(id)) {
                    TranslationForegroundService.updateNotification(
                        TranslationNotificationState(
                            runId = id,
                            progress = (call.argument<Int>("progress") ?: 0).coerceIn(0, 100),
                            text = call.argument<String>("text").orEmpty(),
                            paused = call.argument<Boolean>("paused") ?: false,
                            pauseRevision = call.argument<Int>("pauseRevision") ?: 0,
                        )
                    )
                }
                result.success(null)
            }
            "stopTranslationService" -> {
                if (!owner.finish(call.argument<String>("runId"))) {
                    result.success(null)
                    return
                }
                try {
                    app.stopService(Intent(app, TranslationForegroundService::class.java))
                    result.success(null)
                } catch (error: Exception) {
                    result.error("STOP_SERVICE_FAILED", error.message, null)
                } finally {
                    releaseIfIdle()
                }
            }
            "consumePendingForegroundServiceTimeout" -> {
                // A headless cancellation will release the engine shortly.
                // Its log cannot replace the notice for the next cold start.
                if (activity == null) {
                    result.success(false)
                    return
                }
                val prefs = app.getSharedPreferences(
                    TranslationForegroundService.TIMEOUT_PENDING_PREFS,
                    Context.MODE_PRIVATE,
                )
                val key = TranslationForegroundService.KEY_TIMEOUT_PENDING
                val pending = prefs.getBoolean(key, false)
                if (pending) prefs.edit().remove(key).apply()
                result.success(pending)
            }
            else -> if (activity == null) {
                result.error("ACTIVITY_DETACHED", "This action requires a visible screen", null)
            } else {
                activity.handleUiCall(call, result)
            }
        }
    }

    fun requestPause(id: String, revision: Int, paused: Boolean) {
        if (owner.accepts(id)) {
            send(
                "setTranslationPausedFromNotification",
                mapOf("runId" to id, "pauseRevision" to revision, "paused" to paused),
            )
        }
    }

    fun requestStop(id: String) {
        if (owner.accepts(id)) send("cancelTranslationFromNotification", mapOf("runId" to id))
    }

    fun interrupt(id: String, timedOut: Boolean) {
        if (!owner.interrupt(id)) return
        send(
            if (timedOut) "foregroundServiceTimeout" else "foregroundServiceLost",
            mapOf("runId" to id),
        )
        // Bound a lost callback. Normally Dart stops issuing requests, saves
        // its final history entry and acknowledges via stopTranslationService.
        main.postDelayed({
            if (owner.finish(id)) releaseIfIdle()
        }, 30_000L)
    }

    private fun send(method: String, args: Map<String, Any>) {
        try {
            channel.invokeMethod(method, args)
        } catch (error: Exception) {
            Log.w("FolioFerry", "Could not deliver $method", error)
        }
    }

    companion object {
        var current: TranslationEngineHost? = null
            private set

        fun attach(activity: MainActivity, engine: FlutterEngine): TranslationEngineHost {
            val host = current ?: TranslationEngineHost(activity.applicationContext, engine)
                .also { current = it }
            check(host.engine === engine)
            host.owner.bind(activity)
            return host
        }
    }
}
