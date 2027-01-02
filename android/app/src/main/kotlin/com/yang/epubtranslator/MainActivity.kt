package com.yang.epubtranslator

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Collections
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** General (non-secret) preferences. */
internal const val PREFS_NAME = "epub_translator_prefs"

class MainActivity : FlutterActivity() {
    private val glossaryDocuments = GlossaryDocuments(this)
    private val imports = EpubImportController(this)
    private val downloads by lazy { DownloadStore(this) }
    private var pendingSaveCall: MethodCall? = null
    private var pendingSaveResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var engineHost: TranslationEngineHost? = null
    private var reusingEngine = false

    /**
     * Same idea as activeImportTargets, but for share staging claims: a
     * freshly claimed staging file is legitimately zero bytes until the
     * copy lands, so cleanupOldShareStaging() must not sweep it.
     */
    private val activeShareTargets: MutableSet<String> =
        Collections.synchronizedSet(mutableSetOf<String>())

    /**
     * Guards the Downloads save path against double-taps on Android 10+,
     * where no permission round-trip serializes the calls (the Android
     * 6-9 branch has its own pendingSaveResult guard). Set before the IO
     * work is queued, cleared when it finishes.
     */
    private val saveInFlight = AtomicBoolean(false)

    /** Runs file IO (Downloads save, share staging) on a single background
     * thread: avoids unbounded thread creation and keeps IO serialized.
     * Shut down in onDestroy. The SAF import copy runs on [importExecutor]
     * instead (see below). */
    private val ioExecutor = Executors.newSingleThreadExecutor()

    /** Runs chooser-failure cleanup on a process-lifetime daemon worker.
     * Never shut down in onDestroy: queued shares may fail after teardown. */
    private val shareRollbackExecutor = ShareRollbackExecutor

    /**
     * Posts a MethodChannel reply on the UI thread. Background work must never
     * hold the Activity: it is posted via the main looper instead, and the
     * reply is dropped quietly if the engine is already gone (e.g. the
     * activity was destroyed while a large file was copying).
     */
    internal fun replyOnUiThread(result: MethodChannel.Result, reply: () -> Unit) {
        mainHandler.post {
            try {
                reply()
            } catch (error: Exception) {
                Log.w(TAG, "Dropped platform reply after teardown: ${error.message}")
            }
        }
    }

    // Reattach to the existing Dart isolate. Do not launch a second run or
    // restore a screen snapshot over live Riverpod state.
    override fun provideFlutterEngine(context: Context): FlutterEngine? {
        val engine = TranslationEngineHost.current?.engine
        reusingEngine = engine != null
        return engine
    }

    override fun shouldRestoreAndSaveState(): Boolean =
        !reusingEngine && super.shouldRestoreAndSaveState()

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val host = TranslationEngineHost.attach(this, flutterEngine)
        engineHost = host
        imports.protectedImportPaths = host.protectedImports
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        engineHost?.detach(this)
        engineHost = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    internal fun handleUiCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "importGlossary", "exportGlossary" -> glossaryDocuments.start(call, result)
            "pickEpubFile" -> imports.pickEpubFile(result)
            "saveToDownloads" -> saveToDownloads(call, result)
            "openSavedDownload" -> {
                val location = call.argument<String>("location")
                val target = downloads.latestLegacyDownload
                if (target != null && target.absolutePath == location) {
                    shareFile(call, result, target)
                } else {
                    result.success(openSavedDownload(location))
                }
            }
            "shareFile" -> shareFile(call, result)
            "legacyProxy" -> runSecretOp(result, "SECRET_READ_FAILED") {
                LegacyProxy.read(applicationContext, call.argument<Boolean>("retire") == true)
            }
            "readSecret" -> readSecret(call, result)
            "writeSecret" -> writeSecret(call, result)
            "deleteSecret" -> deleteSecret(call, result)
            "moveTranslationToBackground" -> result.success(
                TranslationForegroundService.protects(call.argument<String>("runId")) &&
                    !isFinishing && moveTaskToBack(true)
            )
            "openAppSettings" -> openAppSettings(result)
            else -> result.notImplemented()
        }
    }

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        imports.restore(savedInstanceState)
        super.onCreate(savedInstanceState)
    }

    override fun onSaveInstanceState(outState: android.os.Bundle) {
        imports.save(outState)
        super.onSaveInstanceState(outState)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (glossaryDocuments.complete(requestCode, resultCode, data?.data)) return
        imports.onActivityResult(requestCode, resultCode, data)
    }

    // Only the actual, successfully published MediaStore row may be opened.
    // The label from Flutter is never treated as a path or parsed into a URI.
    private fun openSavedDownload(location: String?): Boolean {
        val receipt = downloads.latestDownload ?: return false
        if (location != receipt.first) return false
        return try {
            startActivity(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(receipt.second, "application/epub+zip")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            })
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    private fun saveToDownloads(call: MethodCall, result: MethodChannel.Result) {
        if (
            requiresLegacyDownloadsWritePermission() &&
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            if (pendingSaveResult != null) {
                result.error("SAVE_IN_PROGRESS", "A Downloads save is already pending.", null)
                return
            }
            pendingSaveCall = call
            pendingSaveResult = result
            try {
                requestPermissions(
                    arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                    REQUEST_WRITE_DOWNLOADS
                )
            } catch (error: Exception) {
                // The activity may be in a state where no permission dialog
                // can be shown; don't leak the pending result (the Dart side
                // also has a timeout as a backstop).
                pendingSaveCall = null
                pendingSaveResult = null
                result.error(
                    "SAVE_FAILED",
                    "Unable to request storage permission: ${error.message}",
                    null
                )
            }
            return
        }

        performSaveToDownloads(call, result)
    }

    private fun performSaveToDownloads(call: MethodCall, result: MethodChannel.Result) {
        // Double-taps on the save button would otherwise queue two identical
        // saves (the Android 6-9 permission round-trip serializes them, but
        // Android 10+ reaches straight for the IO thread).
        if (!saveInFlight.compareAndSet(false, true)) {
            result.error(
                "SAVE_IN_PROGRESS",
                "A Downloads save is already in progress.",
                null
            )
            return
        }
        // Writing to Downloads can take a while for large books; keep it off
        // the UI thread so the app never hits an ANR while exporting.
        ioExecutor.execute {
            try {
                val sourcePath = call.argument<String>("sourcePath").orEmpty()
                val displayName = sanitizeFileName(call.argument<String>("displayName").orEmpty())
                val mimeType = call.argument<String>("mimeType") ?: "application/epub+zip"
                val savedPath = downloads.copyFileToDownloads(sourcePath, displayName, mimeType)
                replyOnUiThread(result) { result.success(savedPath) }
            } catch (error: Exception) {
                replyOnUiThread(result) {
                    if (error is SaveNoSpaceException) {
                        result.error("SAVE_NO_SPACE", error.message, null)
                    } else {
                        result.error("SAVE_FAILED", error.message, null)
                    }
                }
            } finally {
                saveInFlight.set(false)
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_WRITE_DOWNLOADS) {
            return
        }

        val result = pendingSaveResult ?: return
        val call = pendingSaveCall
        pendingSaveCall = null
        pendingSaveResult = null

        if (grantResults.firstOrNull() != PackageManager.PERMISSION_GRANTED || call == null) {
            if (!shouldShowRequestPermissionRationale(Manifest.permission.WRITE_EXTERNAL_STORAGE)) {
                // The user picked "Don't ask again": another request would be
                // silently denied, so point the Dart side at the system
                // settings page (openAppSettings) instead of retrying.
                result.error(
                    "PERMISSION_PERMANENTLY_DENIED",
                    "Storage permission was permanently denied. " +
                        "Grant it in the app settings to save to Downloads.",
                    null
                )
            } else {
                result.error(
                    "SAVE_PERMISSION_DENIED",
                    "Storage permission is required to save to Downloads on this Android version.",
                    null
                )
            }
            return
        }

        performSaveToDownloads(call, result)
    }

    override fun onDestroy() {
        glossaryDocuments.dispose()
        // If the activity is destroyed while a picker/permission dialog is
        // open ("Don't keep activities", extreme memory pressure), the
        // recreated activity has no reference to the pending Dart call and
        // it would hang forever. Reply with an error so the Dart side can
        // move on (it also has a timeout as a backstop). Teardown-time
        // reply failures are swallowed: the engine may already be gone.
        imports.dispose()
        pendingSaveResult?.let { pending ->
            pendingSaveResult = null
            pendingSaveCall = null
            try {
                pending.error(
                    "ACTIVITY_DESTROYED",
                    "The activity was destroyed before the permission result returned.",
                    null
                )
            } catch (_: Exception) {
            }
        }
        // SecretExecutor is process-lifetime and never shut down here: an old
        // Activity's queued secret ops must still serialize with the new
        // Activity's (P2-#10).
        // Queued IO finishes; only new submissions are rejected.
        ioExecutor.shutdown()
        // The engine host releases idle engines after Flutter detaches the view.
        super.onDestroy()
    }

    private fun shareFile(call: MethodCall, result: MethodChannel.Result, view: File? = null) {
        // Capture the application context up front: the worker thread must
        // not hold the Activity, which may be destroyed while a large book
        // is being staged.
        val appContext = applicationContext
        val chooserTitle = call.argument<String>("chooserTitle")
            ?.takeIf { it.isNotBlank() } ?: "Share EPUB"
        // Staging the share copy can take a while for large books; keep it
        // off the UI thread so the app never hits an ANR while sharing.
        ioExecutor.execute {
            try {
                val sourcePath = call.argument<String>("sourcePath").orEmpty()
                val displayName = sanitizeFileName(call.argument<String>("displayName").orEmpty())
                val mimeType = call.argument<String>("mimeType") ?: "application/epub+zip"
                val source = view ?: File(sourcePath)
                if (view != null) {
                    require(view.isFile && view.canonicalFile == view.absoluteFile &&
                        view.extension.equals("epub", ignoreCase = true))
                }
                require(source.exists()) { "Source file does not exist: $sourcePath" }

                // Stage copies in a dedicated subdir (covered by the
                // FileProvider <cache-path>) and sweep stale copies so they
                // don't accumulate forever.
                val stagingDir = File(appContext.cacheDir, "share_staging").apply { mkdirs() }
                cleanupOldShareStaging(stagingDir)
                // ALWAYS share a snapshot, even when the source is already
                // FileProvider-served and its name matches. Export paths are
                // deterministic: commitTempFile replaces that live path on
                // the next export, while the receiver may open the URI much
                // later. Exposing source directly would let an earlier share
                // read a later export's bytes. The dedicated staging root is
                // FileProvider-served regardless of the source's location.
                // createNewFile() claims each snapshot atomically
                // (O_CREAT|O_EXCL), so racing/same-name shares cannot overwrite
                // one another. A blank display name keeps the source's name.
                val shareFile = claimUniqueImportTarget(
                    stagingDir,
                    displayName.ifBlank { source.name }
                )
                // The claim is legitimately zero bytes until copying starts;
                // preserve the existing in-flight protection and sweep quotas.
                activeShareTargets.add(shareFile.absolutePath)
                try {
                    // Fail fast when the disk clearly cannot hold the
                    // snapshot: mirrors the import pre-check — without this
                    // the copy runs until an ENOSPC write fails it mid-way,
                    // wasting the user's wait on a doomed copy.
                    val sourceSize = source.length()
                    if (sourceSize > 0 &&
                        stagingDir.usableSpace < sourceSize + IMPORT_SPACE_MARGIN_BYTES
                    ) {
                        throw ImportNoSpaceException(
                            "Not enough free space to share this EPUB " +
                                "(needs about ${sourceSize / 1024 / 1024} MB)."
                        )
                    }
                    source.copyTo(shareFile, overwrite = true)
                } catch (error: Exception) {
                    // Don't leave a truncated staging file behind.
                    shareFile.delete()
                    throw error
                } finally {
                    activeShareTargets.remove(shareFile.absolutePath)
                }
                // Record the URI grant here on ioExecutor, before the chooser
                // starts and before leaving this thread. The staging snapshot
                // is protected within the grant exemption caps; cleanup
                // revokes its grant before age/quota deletion:
                // - if the process dies between startActivity and the record,
                //   the grant is lost and a later sweep may delete the
                //   snapshot under the live chooser;
                // - the ledger read-modify-write must serialize with
                //   cleanupOldShareStaging and rollback under grantLock —
                //   recording it on mainHandler.post lost-update against a
                //   concurrent cleanup's read-modify-write.
                // FileProvider.getUriForFile is thread-safe; only the
                // startActivity call itself stays on the main thread.
                val uri = FileProvider.getUriForFile(
                    appContext,
                    "${appContext.packageName}.fileprovider",
                    shareFile,
                )
                try {
                    synchronized(ShareRollbackExecutor.grantLock) {
                        val prefs = appContext.getSharedPreferences(
                            PREFS_NAME,
                            Context.MODE_PRIVATE,
                        )
                        val entries =
                            prefs.getStringSet(SHARE_GRANTS_PREF_KEY, emptySet())
                                ?: emptySet()
                        prefs.edit().putStringSet(
                            SHARE_GRANTS_PREF_KEY,
                            recordShareGrant(
                                entries,
                                uri.toString(),
                                shareFile.absolutePath,
                                System.currentTimeMillis(),
                            ),
                        ).apply()
                    }
                } catch (_: Exception) {
                    // Best effort: without a ledger entry the file
                    // falls back to the grace-period heuristic.
                }
                mainHandler.post {
                    try {
                        val intent = if (view != null) {
                            Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/epub+zip")
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                        } else {
                            val shareIntent = Intent(Intent.ACTION_SEND).apply {
                                type = mimeType
                                putExtra(Intent.EXTRA_STREAM, uri)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            Intent.createChooser(shareIntent, chooserTitle)
                        }
                        appContext.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(if (view != null) true else null)
                    } catch (error: Exception) {
                        // Survive teardown; grantLock serializes ledger updates
                        // with grant recording and staging cleanup on ioExecutor.
                        try {
                            shareRollbackExecutor.execute {
                                try {
                                    val prefs = appContext.getSharedPreferences(
                                        PREFS_NAME,
                                        Context.MODE_PRIVATE,
                                    )
                                    ShareRollback.rollbackFailedShare(
                                        readGrants = {
                                            prefs.getStringSet(SHARE_GRANTS_PREF_KEY, emptySet())
                                                ?: emptySet()
                                        },
                                        writeGrants = { grants ->
                                            prefs.edit().putStringSet(SHARE_GRANTS_PREF_KEY, grants)
                                                .apply()
                                        },
                                        shareFile = shareFile,
                                    )
                                } catch (_: Exception) {
                                    Log.w(TAG, "Failed to roll back share staging.")
                                }
                            }
                        } catch (_: Exception) {
                            Log.w(TAG, "Dropped share rollback after teardown.")
                        }
                        try {
                            result.error("SHARE_FAILED", error.message, null)
                        } catch (_: Exception) {
                            Log.w(TAG, "Dropped share reply after teardown.")
                        }
                    }
                }
            } catch (error: Exception) {
                replyOnUiThread(result) {
                    when (error) {
                        is ImportNoSpaceException ->
                            result.error("SHARE_NO_SPACE", error.message, null)
                        else ->
                            result.error("SHARE_FAILED", error.message, null)
                    }
                }
            }
        }
    }

    /** Android-free rollback helper kept beside the share flow for JVM tests. */
    internal object ShareRollback {
        internal fun rollbackFailedShare(
            readGrants: () -> Set<String>,
            writeGrants: (Set<String>) -> Unit,
            shareFile: File,
        ): Boolean = synchronized(ShareRollbackExecutor.grantLock) {
            val entries = readGrants()
            val remaining = dropShareGrant(entries, shareFile.absolutePath)
            writeGrants(remaining)
            try {
                if (shareFile.exists()) shareFile.delete()
            } catch (_: Exception) {
                // Snapshot deletion is best effort; the ledger no longer protects it.
            }
            remaining.size < entries.size
        }
    }

    /**
     * Sweeps share_staging/ so snapshots don't accumulate forever.
     *
     * Deletion follows the URI grants' lifetime, not a fixed grace period:
     * every share records its grant in the ledger, a snapshot with a live
     * grant is quota-protected within the count/byte exemption caps. Both
     * quota eviction and the 7-day backstop delete the file and drop its
     * ledger entry first, revoking the grant only after the delete
     * succeeded — so a grant is never revoked for a file that survived
     * (P2-#11).
     * The count/size quota counts ALL surviving snapshots (a burst of
     * shares inside the grace period cannot silently exceed it). Best
     * effort only: a failed cleanup must not block sharing.
     */
    private fun cleanupOldShareStaging(stagingDir: File) = synchronized(ShareRollbackExecutor.grantLock) {
        try {
            val appCtx = applicationContext
            val prefs = appCtx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            fun readGrants(): Set<String> =
                prefs.getStringSet(SHARE_GRANTS_PREF_KEY, emptySet()) ?: emptySet()
            fun writeGrants(grants: Set<String>) {
                prefs.edit().putStringSet(SHARE_GRANTS_PREF_KEY, grants).apply()
            }
            val now = System.currentTimeMillis()
            // Drop zero-byte orphans: a claim whose copy died mid-flight
            // (e.g. the process was killed) leaves an empty file that
            // would otherwise squat the original name — and force a "(2)"
            // suffix on the next same-name share — until the 7-day sweep.
            // Skip files younger than the grace period: an in-flight
            // share's claim is legitimately zero bytes until the first
            // chunk lands. Also skip claims registered in
            // activeShareTargets: same-millisecond clock granularity must
            // never let the sweep win over a live claim.
            var grants = readGrants()
            stagingDir.listFiles()?.forEach { file ->
                if (file.isFile && file.length() == 0L &&
                    file.absolutePath !in activeShareTargets &&
                    now - file.lastModified() >= SHARE_STAGING_CAP_GRACE_MS
                ) {
                    // Keep its ledger entry until the orphan revoke pass below
                    // succeeds. Failed revokes must remain retryable.
                    file.delete()
                }
            }
            val liveFiles = stagingDir.listFiles()?.filter { it.isFile } ?: return@synchronized
            val livePaths = liveFiles.mapTo(mutableSetOf()) { it.absolutePath }
            // P2-#17: retry revokes for grants whose files are already gone
            // (a previous sweep deleted the file while its revoke failed,
            // or the process died in between). Entries are dropped only
            // when their revoke succeeds; the rest stay for the next sweep.
            val (remainingGrants, failedRevokePaths) = retryOrphanedGrantRevokes(grants, livePaths) { uri ->
                appCtx.revokeUriPermission(
                    Uri.parse(uri),
                    Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            }
            // Failed orphan revokes must remain recorded for the next sweep.
            grants = dropStaleShareGrants(remainingGrants, livePaths + failedRevokePaths)
            writeGrants(grants)
            val grantUriByPath = loadShareGrants(grants).mapValues { it.value.uri }
            val plan = planShareStagingCleanup(
                liveFiles.map { file ->
                    ShareStagingEntry(
                        path = file.absolutePath,
                        lastModified = file.lastModified(),
                        length = file.length(),
                    )
                },
                grantUriByPath,
                now,
                // Snapshot: the planner is pure and must not hold the live
                // mutable set. Everything here already runs on ioExecutor.
                activeSharePaths = activeShareTargets.toSet(),
            )
            grants = executeShareStagingCleanup(
                plan = plan,
                grantUriByPath = grantUriByPath,
                grants = grants,
                deleteFile = { path -> File(path).delete() },
                revokeUri = { uri ->
                    appCtx.revokeUriPermission(
                        Uri.parse(uri),
                        Intent.FLAG_GRANT_READ_URI_PERMISSION,
                    )
                },
            )
            writeGrants(grants)
        } catch (_: Exception) {
            // A failed cleanup must not block sharing.
        }
    }

    private fun requiresLegacyDownloadsWritePermission(): Boolean {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.M &&
            Build.VERSION.SDK_INT < Build.VERSION_CODES.Q
    }

    companion object {
        private const val TAG = "EpubTranslator"
        private const val REQUEST_WRITE_DOWNLOADS = 6002
    }
}
