package com.yang.epubtranslator

import android.app.Activity
import android.content.ContextWrapper
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.util.Collections
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/** Owns one Activity's picker requests, timeout watchdogs and copy executor. */
internal class EpubImportController(private val activity: MainActivity) : ContextWrapper(activity) {
    private val mainHandler = Handler(Looper.getMainLooper())
    /**
     * One pickEpubFile import attempt: the watchdog is armed per attempt and
     * always acts on the attempt's identity — never on [pendingPick], which
     * is cleared when the picker returns while the copy keeps running.
     * Without this, a copy wedged in a provider IPC call before registering
     * its stream (queryDisplayName, getType, the magic-bytes probe,
     * querySourceSize, openInputStream) never got its executor replaced,
     * because the old watchdog keyed the replacement off the (already
     * cleared) pending result.
     */
    private class ImportAttempt(
        val id: Int,
        val result: MethodChannel.Result,
    ) {
        /**
         * Set once the result has been answered (success or any error), so
         * a late watchdog and the copy task can never reply twice — a
         * second reply would throw IllegalStateException.
         */
        val done = AtomicBoolean(false)
        val watchdog = ImportWatchdog()
        var requestCode: Int = -1
    }

    /** The attempt whose picker UI is currently open, if any. Replaces the
     * old pendingPickResult: the result now travels with its attempt. */
    private var pendingPick: ImportAttempt? = null
    private val pickerRequests = PickerRequestRegistry<ImportAttempt>()
    /** Latest import attempt ever started; the watchdog only acts when it
     * is still this attempt (a newer pick supersedes it). */
    private val lastImportAttempt = AtomicReference<ImportAttempt?>(null)
    /** Monotonic id source for [ImportAttempt]; only touched on the UI
     * thread (pickEpubFile), where watchdogs also run. */
    private var importAttemptCounter = 0
    /**
     * Id of the attempt whose copy block is currently executing on
     * [importExecutor], or -1 when none is. Lets the watchdog tell "the
     * copy task will reply by itself" apart from "the task never started
     * (dropped from a replaced executor's queue) and nobody will reply".
     */
    private val runningImportAttemptId = AtomicInteger(-1)
    /** UI-thread registry includes picker, queued and copying attempts so
     * teardown can invalidate and answer all of them. */
    private val importAttempts = mutableSetOf<ImportAttempt>()
    private val importLifecycle = ImportLifecycle()
    private val importsDestroyed get() = importLifecycle.destroyed

    /**
     * Elapsed-realtime timestamp (SystemClock.elapsedRealtime()) of the
     * last pickEpubFile channel call. The copy loop in onActivityResult
     * aborts against pickStartElapsed + PICK_TIMEOUT_MS so a copy that
     * outlives the Dart 5-minute timeout never leaves a non-zero orphan
     * in imports/ whose reply Dart already dropped.
     */
    private var pickStartElapsed: Long = 0

    /**
     * Absolute paths of import targets that have been claimed (via
     * claimUniqueImportTarget) but whose copy hasn't finished yet. They are
     * legitimately zero bytes until the first chunk lands, so
     * cleanupZeroByteImports() must not touch them.
     */
    private val activeImportTargets: MutableSet<String> =
        Collections.synchronizedSet(mutableSetOf<String>())

    /**
     * Runs the SAF/DocumentProvider import copy on its own thread, isolated
     * from the export executor: reading from a cloud provider (Drive, OneDrive)
     * can block inside InputStream.read() indefinitely when the network
     * stalls, and Dart's 5-minute timeout only drops the reply — the native
     * thread stays wedged. On the shared single thread, that wedged import
     * would starve every later saveToDownloads/shareFile call; isolated
     * here, a stalled import can only delay the next import: the pick
     * watchdog closes the wedged stream at the
     * deadline (see [activeImport]), so the executor thread is freed and
     * the next import's copy is never stuck behind it forever.
     *
     * That only covers wedges *after* the stream was registered. The
     * provider IPC calls that run before registration — queryDisplayName(),
     * getType(), the magic-bytes probe, openInputStream() — can wedge the
     * executor's single thread with no stream to close, and shutdownNow()
     * cannot interrupt a thread parked in Binder. So the watchdog
     * additionally replaces the executor outright (see
     * [recreateImportExecutor]) when it fires with no stream registered,
     * and bumps [importGeneration]: newer imports run on the fresh thread
     * while the wedged task aborts via the generation check when its
     * blocking call finally returns. Reassigned only on the UI thread
     * (watchdogs run on [mainHandler]); shut down in onDestroy.
     */
    private var importExecutor = Executors.newSingleThreadExecutor()

    /**
     * Bumped every time the pick watchdog replaces [importExecutor]. Import
     * tasks capture the value at submit time and abort quietly when they
     * observe a newer generation after a blocking provider call returns:
     * their pick already failed with PICK_TIMEOUT, so anything they did now
     * would only corrupt a newer pick's state. Volatile because the bump
     * happens on the UI thread while the checks run on executor threads.
     */
    private val importGeneration get() = importLifecycle.generation

    /**
     * Absolute paths of import files referenced by job history, synced from
     * Dart ("setProtectedImportPaths"). cleanupStaleImports() never deletes
     * them, so a history entry retried weeks later still finds its source
     * file (bug: the 7-day sweep used to delete it out from under the
     * retry).
     */
    lateinit var protectedImportPaths: ProtectedImportPaths

    /**
     * The import copy currently reading on [importExecutor], if any, with
     * the pick deadline it must respect. A read() wedged inside a stalled
     * cloud provider never reaches the copy loop's deadline check, so the
     * pick watchdog closes this stream when its deadline passes: read()
     * then throws IOException and the executor thread is freed for the
     * next import.
     *
     * Stream and deadline travel in one holder so the watchdog's
     * check-and-close is atomic: it only ever closes the exact holder it
     * inspected, never a newer pick's stream registered in between
     * (compareAndSet fails and the new stream is left alone).
     */
    private data class ActiveImport(
        val stream: InputStream,
        val deadlineElapsed: Long,
    )
    private val activeImport = AtomicReference<ActiveImport?>(null)


    fun restore(savedInstanceState: android.os.Bundle?) {
        savedInstanceState?.getIntArray(PICKER_REQUEST_CODES_STATE)?.let {
            pickerRequests.restoreAbandoned(it)
        }
    }

    fun save(outState: android.os.Bundle) {
        outState.putIntArray(PICKER_REQUEST_CODES_STATE, pickerRequests.outstandingCodes())
    }

    fun dispose() {
        // A pending picker timeout must not fire after teardown: the reply
        // would go nowhere and the runnable would leak with the looper.
        importLifecycle.destroy()
        pendingPick = null
        importAttempts.toList().forEach { attempt ->
            cancelPickTimeout(attempt)
            // The watchdog is cancelled above, so this is the only path
            // that can still answer this attempt: mark it done so a
            // concurrently-firing watchdog can't double-reply.
            if (attempt.done.compareAndSet(false, true)) {
                try {
                    attempt.result.error(
                        "ACTIVITY_DESTROYED",
                        "The activity was destroyed before the picker returned.",
                        null
                    )
                } catch (_: Exception) {
                }
            }
        }
        importAttempts.clear()
        // Un-wedge a copy stuck in InputStream.read() before shutting the
        // executor down: otherwise shutdown() would wait forever on the
        // wedged thread (and the process would keep it alive).
        activeImport.getAndSet(null)?.let { holder ->
            try {
                holder.stream.close()
            } catch (_: Exception) {
            }
        }
        importExecutor.shutdownNow()
    }

    /**
     * Atomically re-checks the task's generation and registers its holder
     * (P2-#16). The P2-#9 check-then-set ([checkImportRegistration] followed
     * by [activeImport].set) had a race: a watchdog executor replacement
     * landing between the check and the set let a stale task overwrite a
     * newer import's holder, orphaning the newer stream from watchdog
     * un-wedging. Both halves run under [ImportLifecycle.registrationLock],
     * which [recreateImportExecutor] also holds while bumping the
     * generation, so a stale generation can never register after a
     * replacement.
     */
    private fun registerImportHolder(taskGeneration: Int, holder: ActiveImport) {
        synchronized(importLifecycle.registrationLock) {
            checkImportRegistration(importLifecycle, taskGeneration)
            activeImport.set(holder)
        }
    }

    /**
     * Replaces [importExecutor] with a fresh single thread. Called by the
     * pick watchdog when it fires with no stream registered (see
     * [activeImport]): the copy is then wedged in a provider IPC call that
     * runs before openInputStream() — queryDisplayName(), getType(), the
     * magic-bytes probe — and shutdownNow() cannot interrupt a thread
     * parked in Binder, so the wedged thread is abandoned together with the
     * old executor. [importGeneration] is bumped so the abandoned task (and
     * any task submitted before the replacement) aborts quietly when its
     * blocking call returns, instead of copying over a newer pick's file.
     *
     * Tasks queued on the old executor but not yet running are dropped by
     * shutdownNow(): their picks still fail correctly, because each pick's
     * own watchdog fires PICK_TIMEOUT independently of the copy task ever
     * running.
     *
     * Runs on the UI thread: pick watchdogs are the only callers and they
     * always run on [mainHandler]. The generation bump itself is additionally
     * serialized under [ImportLifecycle.registrationLock] so it cannot land
     * between a task's generation re-check and its holder registration
     * (P2-#16).
     */
    private fun recreateImportExecutor() {
        val old = importExecutor
        synchronized(importLifecycle.registrationLock) {
            importExecutor = Executors.newSingleThreadExecutor()
            importLifecycle.invalidate()
        }
        old.shutdownNow()
    }

    fun pickEpubFile(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error("PICK_IN_PROGRESS", "An EPUB picker is already open.", null)
            return
        }

        // NOTE: the stale-imports sweep used to run here, on the UI thread.
        // It now runs at the head of the import copy block below (on
        // importExecutor): listFiles() over imports/ can stall on slow
        // storage and must never wedge the platform thread.

        importAttemptCounter += 1
        val attempt = ImportAttempt(id = importAttemptCounter, result = result)
        val requestCode = pickerRequests.register(attempt)
        if (requestCode == null) {
            result.error("PICK_REQUESTS_EXHAUSTED", "Too many outstanding file pickers.", null)
            return
        }
        attempt.requestCode = requestCode
        importAttempts.add(attempt)
        lastImportAttempt.set(attempt)
        pendingPick = attempt
        // The whole pick operation (picker UI + copy) shares the Dart
        // side's 5-minute budget, measured from the channel call.
        pickStartElapsed = SystemClock.elapsedRealtime()
        // Native-side backstop for the Dart 5-minute timeout. It doubles as
        // the copy watchdog: unlike the old version it is NOT cancelled in
        // onActivityResult, because a copy wedged inside InputStream.read()
        // (stalled cloud provider) never reaches the copy loop's deadline
        // check. The watchdog keys everything off the attempt identity:
        // pendingPick is cleared when the picker returns while the copy
        // keeps running, so keying off it (as the old code did) missed the
        // executor replacement for copies wedged in a provider IPC call
        // before registering their stream.
        //
        // Guards that keep a stale watchdog from harming a newer pick:
        //  - it no-ops unless it is still the latest attempt (a newer pick
        //    supersedes it) and its result hasn't been answered;
        //  - the stream is only closed when the registered holder's own
        //    deadline has passed (compareAndSet fails for a newer pick's
        //    holder and leaves it alone);
        //  - executor replacement also fails a running streamless copy
        //    immediately: provider IPC may never return. replyToImport's
        //    done-guard prevents a late copy completion from replying twice.
        // Each attempt retains its own watchdog until completion/teardown.
        val timeout = Runnable {
            if (lastImportAttempt.get() !== attempt || attempt.done.get()) {
                return@Runnable
            }
            // Free a copy wedged in InputStream.read(): closing the stream
            // makes read() throw IOException, which frees the single
            // importExecutor thread. Without this, every later import's
            // copy would queue behind the wedged one forever.
            var closedStream = false
            val current = activeImport.get()
            if (current != null &&
                SystemClock.elapsedRealtime() >= current.deadlineElapsed
            ) {
                if (activeImport.compareAndSet(current, null)) {
                    closedStream = true
                    try {
                        current.stream.close()
                    } catch (_: Exception) {
                        // Best effort: the copy is already doomed.
                    }
                }
            }
            // No stream registered (and none just closed): the copy — if it
            // started — is wedged in a provider IPC call that runs before
            // openInputStream() (queryDisplayName(), getType(), the
            // magic-bytes probe, querySourceSize()), or the picker never
            // returned. shutdownNow() cannot interrupt a thread parked in
            // Binder, so the wedged thread is abandoned together with the
            // old executor; the wedged task aborts via the generation check
            // when its blocking call returns. Skipped when a stream was just
            // closed above: the close already freed the thread, so replacing
            // would be pointless churn.
            val pickerOpen = pendingPick === attempt
            if (!closedStream && activeImport.get() == null) {
                recreateImportExecutor()
                attempt.watchdog.onExecutorReplaced(
                    pickerOpen, runningImportAttemptId.get(), attempt.id,
                ) { replyImportTimeout(attempt) }
            }
            // Fail the result only when nobody else will answer it: the
            // picker still open for this attempt (the copy never started),
            // or the copy task never started because a replacement dropped
            // it from the old executor's queue. A running streamless copy
            // was answered above; a copy whose stream was closed reports
            // PICK_TIMEOUT itself. All paths are guarded against double replies.
            if (pickerOpen || runningImportAttemptId.get() != attempt.id) {
                if (attempt.done.compareAndSet(false, true)) {
                    if (pickerOpen) {
                        pendingPick = null
                        pickerRequests.abandon(attempt.requestCode)
                    }
                    result.error(
                        "PICK_TIMEOUT",
                        "The file picker timed out after 5 minutes.",
                        null
                    )
                    cancelPickTimeout(attempt)
                    importAttempts.remove(attempt)
                }
            }
        }
        attempt.watchdog.callback = timeout
        mainHandler.postDelayed(timeout, PICK_TIMEOUT_MS)
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf("application/epub+zip", "application/octet-stream")
            )
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            activity.startActivityForResult(intent, attempt.requestCode)
        } catch (error: Exception) {
            // No app can handle the picker (e.g. stripped-down ROMs without
            // DocumentsUI). Clear the pending slot, otherwise every later
            // import would wrongly report PICK_IN_PROGRESS until the
            // process dies.
            cancelPickTimeout(attempt)
            importAttempts.remove(attempt)
            pickerRequests.consume(attempt.requestCode)
            pendingPick = null
            attempt.done.set(true)
            result.error(
                "PICK_NO_PICKER",
                "No app available to pick EPUB files: ${error.message}",
                null
            )
        }
    }

    private fun cancelPickTimeout(attempt: ImportAttempt) {
        attempt.watchdog.cancel { mainHandler.removeCallbacks(it) }
    }

    @Deprecated("Deprecated in Android, still supported by FlutterActivity.")
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        // Consume the attempt attached to this request. A timeout leaves a
        // tombstone: its late result can never consume the new pending pick.
        val attempt = pickerRequests.consume(requestCode) ?: return
        if (pendingPick !== attempt || attempt.done.get()) return
        // NOTE: the pick watchdog is deliberately NOT cancelled here. It
        // doubles as the copy watchdog: a copy wedged in InputStream.read()
        // never reaches the loop's deadline check, so the watchdog must stay
        // armed to close the stream at the deadline (see pickEpubFile). It
        // is a no-op once its attempt is answered, never touches a newer
        // attempt, and only fails the result when nobody else will answer
        // it (see the watchdog in pickEpubFile). The user-cancelled branch
        // below is the exception: with no copy task submitted, it answers
        // via replyToImport(), which drops the watchdog.

        pendingPick = null
        val result = attempt.result

        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            // Cancelled by the user (or an empty result): no copy task was
            // submitted on this path, so the watchdog has nothing to guard.
            // Answer through the shared funnel so it is dropped from the
            // main queue (see replyToImport). The RESULT_OK path below must
            // NOT do this: the watchdog doubles as the copy watchdog there.
            replyToImport(attempt) { result.success(null) }
            return
        }

        val uri = data.data!!

        // Copying an EPUB can take a while for large books; keep it off the
        // UI thread so the app never hits an ANR while importing. The
        // display-name query runs here too: a slow document provider can
        // block inside contentResolver.query().
        //
        // Only the intent's one-shot read grant is used: the file is copied
        // immediately, so no persistable URI permission is taken (and none
        // needs releasing afterwards).
        // Capture this pick's deadline NOW (on the UI thread): the executor
        // block below runs later, and a second pick started in between
        // would otherwise overwrite pickStartElapsed and give this copy
        // the wrong deadline — defeating the orphan cleanup at the end.
        val copyDeadlineElapsed = pickStartElapsed + PICK_TIMEOUT_MS
        // Generation guard for the pre-registration wedge (see
        // [recreateImportExecutor]): if the watchdog replaced the executor
        // while this task was blocked in a provider IPC call, this pick is
        // past its deadline — answer PICK_TIMEOUT instead of copying.
        val taskGeneration = importGeneration
        // The import copy runs on importExecutor, isolated from ioExecutor:
        // a stalled cloud-provider stream would wedge the thread inside
        // InputStream.read(), and must never starve save/share calls.
        importExecutor.execute {
            runningImportAttemptId.set(attempt.id)
            try {
                // The watchdog may have failed this attempt while it was
                // still queued (an executor replacement dropped it from the
                // old queue): never copy for an already-answered attempt.
                if (attempt.done.get() || !importLifecycle.isCurrent(taskGeneration)) {
                    return@execute
                }
                // The stale-imports sweep runs here, off the UI thread (it
                // used to run in pickEpubFile on the platform thread, where a
                // slow storage listing could wedge it).
                cleanupStaleImports()
                try {
                    val selectedName = queryDisplayName(uri)
                    if (!importLifecycle.isCurrent(taskGeneration)) {
                        // The watchdog replaced the executor while we were
                        // blocked: this pick is past its deadline, so answer
                        // PICK_TIMEOUT (if nobody did) instead of copying.
                        replyImportTimeout(attempt)
                        return@execute
                    }
                // Some document providers don't report a display name (or any
                // extension); fall back to the provider-declared MIME type,
                // then to the file's magic bytes, so a valid EPUB isn't
                // rejected just because the URI has no suffix. Note the
                // magic-bytes check must NOT be gated on a blank name:
                // queryDisplayName() falls back to the URI's last path
                // segment (never blank), which used to make this branch
                // unreachable for exactly the providers it was written for.
                val mimeType = contentResolver.getType(uri)
                if (!importLifecycle.isCurrent(taskGeneration)) {
                    replyImportTimeout(attempt)
                    return@execute
                }
                val looksLikeEpub = selectedName.endsWith(".epub", ignoreCase = true) ||
                    mimeType.equals("application/epub+zip", ignoreCase = true) ||
                    hasZipMagicBytes(uri, taskGeneration, copyDeadlineElapsed)
                if (!importLifecycle.isCurrent(taskGeneration)) {
                    // Same guard after the second round of blocking
                    // provider IPC calls.
                    replyImportTimeout(attempt)
                    return@execute
                }
                if (!looksLikeEpub) {
                    replyToImport(attempt) {
                        result.error(
                            "INVALID_FILE_TYPE",
                            "Please choose a file with the .epub extension.",
                            null
                        )
                    }
                    return@execute
                }
                // The deadline was captured on the UI thread before this
                // block was queued, so a newer pick cannot shift it.
                val path = copyUriToAppFile(
                    uri,
                    selectedName,
                    copyDeadlineElapsed,
                    taskGeneration
                )
                if (!importLifecycle.isCurrent(taskGeneration)) {
                    // The executor was replaced mid-copy (a watchdog fired
                    // while we were blocked): this pick is past its
                    // deadline, so delete the finished file instead of
                    // leaving an orphan nobody references, and answer
                    // PICK_TIMEOUT (if nobody did).
                    File(path).delete()
                    replyImportTimeout(attempt)
                    return@execute
                }
                if (SystemClock.elapsedRealtime() > copyDeadlineElapsed) {
                    // Dart already gave up: delete the finished file instead
                    // of leaving a non-zero orphan nobody references.
                    File(path).delete()
                    replyImportTimeout(attempt)
                } else {
                    replyToImport(attempt) { result.success(path) }
                }
            } catch (error: ImportStaleException) {
                // The watchdog replaced the executor mid-copy (see
                // copyUriToAppFile's generation checks): this pick is
                // past its deadline — answer PICK_TIMEOUT if nobody
                // did. copyUriToAppFile cleaned up its own claim and
                // sidecar on the way out.
                replyImportTimeout(attempt)
            } catch (error: Exception) {
                replyToImport(attempt) {
                    when {
                        error is ImportNoSpaceException ->
                            result.error("PICK_NO_SPACE", error.message, null)
                        error is ImportTooLargeException ->
                            result.error("PICK_TOO_LARGE", error.message, null)
                        SystemClock.elapsedRealtime() > copyDeadlineElapsed ->
                            // Past the deadline — most likely the
                            // watchdog closed our stream, so report the
                            // timeout rather than the raw "stream
                            // closed" IOException.
                            result.error(
                                "PICK_TIMEOUT",
                                "The file picker timed out after 5 minutes.",
                                null
                            )
                        else ->
                            result.error("PICK_FAILED", error.message, null)
                    }
                }
            }
            } finally {
                runningImportAttemptId.compareAndSet(attempt.id, -1)
            }
        }
    }

    /**
     * Answers an import attempt's MethodChannel result at most once. The
     * watchdog may already have failed it with PICK_TIMEOUT (see
     * pickEpubFile), and a second reply would throw IllegalStateException
     * — so every import reply path goes through here.
     */
    private fun replyToImport(attempt: ImportAttempt, reply: () -> Unit) {
        attempt.watchdog.replyOnce(attempt.done) {
            // Cancel this attempt's callback on main, where registration and
            // teardown also run. A newer attempt's watchdog is never touched.
            activity.replyOnUiThread(attempt.result) {
                cancelPickTimeout(attempt)
                importAttempts.remove(attempt)
                if (!importsDestroyed) reply()
            }
        }
    }

    /** Timed-out branches answer with the same PICK_TIMEOUT the watchdog
     * sends, guarded so they never double-reply (see [replyToImport]). */
    private fun replyImportTimeout(attempt: ImportAttempt) {
        replyToImport(attempt) {
            attempt.result.error(
                "PICK_TIMEOUT",
                "The file picker timed out after 5 minutes.",
                null
            )
        }
    }


    /**
     * Sweeps imports/ so it can't grow without bound: every import copies a
     * whole EPUB here, and nothing else ever deletes them.
     *
     * - Zero-byte files: leftovers of imports that died mid-copy (a valid
     *   EPUB is never empty). Skips targets claimed by in-flight copies.
     * - "*.part" sidecars: a killed copy's truncated data (see
     *   copyUriToAppFile). Only swept when older than IMPORT_PART_GRACE_MS
     *   and not belonging to an in-flight claim: same-millisecond clock
     *   granularity must never let the sweep win over a live copy.
     * - Files older than IMPORT_MAX_AGE_MS: deleted unconditionally,
     *   EXCEPT paths in [protectedImportPaths] (job history references:
     *   retrying a weeks-old task must find its source file).
     * - Count/size cap (newest win, oldest evicted first): only files older
     *   than IMPORT_CAP_GRACE_MS are evictable, so a book imported minutes
     *   ago — e.g. one mid-translation, whose source is re-read at repack
     *   time — is never taken by the cap. Protected paths are exempt from
     *   the cap as well.
     *
     * Best effort only: a failed cleanup must not block importing. */
    private fun cleanupStaleImports() {
        try {
            val importsDir = File(filesDir, "imports")
            val now = System.currentTimeMillis()
            importsDir.listFiles()?.forEach { file ->
                if (!file.isFile) {
                    return@forEach
                }
                val age = now - file.lastModified()
                val isPart = file.name.endsWith(IMPORT_PART_SUFFIX)
                val inFlight = file.absolutePath.let { path ->
                    path in activeImportTargets ||
                        (isPart && path.removeSuffix(IMPORT_PART_SUFFIX) in activeImportTargets)
                }
                if (file.length() == 0L && !inFlight) {
                    // Zero-byte leftover of a dead import. The residual race
                    // — the sweep listing a file in the instant between
                    // createNewFile() and the claim being registered — is
                    // harmless: the copy writes to the ".part" sidecar
                    // (created after registration) and renames it onto the
                    // claim on success, so a deleted zero-byte claim is
                    // simply reclaimed by the rename.
                    file.delete()
                    return@forEach
                }
                if (isPart && !inFlight && age >= IMPORT_PART_GRACE_MS) {
                    file.delete()
                    return@forEach
                }
                if (age >= IMPORT_MAX_AGE_MS &&
                    file.absolutePath !in protectedImportPaths
                ) {
                    file.delete()
                }
            }
            // Enforce the cap over evictable files only (see doc comment).
            // Protected paths are never evictable: the cap must not delete
            // a source a history entry may still retry.
            val evictable = importsDir.listFiles()
                ?.filter {
                    it.isFile && it.exists() &&
                        now - it.lastModified() >= IMPORT_CAP_GRACE_MS &&
                        it.absolutePath !in protectedImportPaths
                }
                ?.sortedBy { it.lastModified() }
                ?: return
            var totalBytes = evictable.sumOf { it.length() }
            var count = evictable.size
            for (file in evictable) {
                // Protection may have been replaced after building this list.
                if (file.absolutePath in protectedImportPaths) {
                    totalBytes -= file.length()
                    count -= 1
                    continue
                }
                if (count <= MAX_IMPORT_FILES && totalBytes <= MAX_IMPORT_BYTES) {
                    break
                }
                val size = file.length()
                if (!file.delete()) {
                    break
                }
                totalBytes -= size
                count -= 1
            }
        } catch (_: Exception) {
            // Best effort only; a failed cleanup must not block importing.
        }
    }

    private fun copyUriToAppFile(
        uri: Uri,
        displayName: String,
        deadlineElapsed: Long,
        taskGeneration: Int,
    ): String {
        val safeName = confirmedEpubName(sanitizeFileName(displayName))
        val importsDir = File(filesDir, "imports").apply { mkdirs() }
        // Fail fast when the disk clearly cannot hold the import: without
        // this the copy runs to completion before the first ENOSPC write
        // fails, wasting the user's wait. Size unknown (-1) means "can't
        // tell" — fall through to the copy, whose write errors still
        // surface as PICK_FAILED.
        val sourceSize = querySourceSize(uri)
        if (!importLifecycle.isCurrent(taskGeneration)) {
            // The watchdog replaced the executor while we were blocked in
            // the provider query above: this pick is past its deadline —
            // abort before claiming a target (the caller answers
            // PICK_TIMEOUT).
            throw ImportStaleException()
        }
        val sizeLimit = ImportSizeLimit()
        sizeLimit.checkKnownSize(sourceSize)
        if (sourceSize > 0 && importsDir.usableSpace < sourceSize + IMPORT_SPACE_MARGIN_BYTES) {
            throw ImportNoSpaceException(
                "Not enough free space to import this EPUB " +
                    "(needs about ${sourceSize / 1024 / 1024} MB)."
            )
        }
        // Atomically claim a unique target: createNewFile() only succeeds for
        // the thread that wins the race, so two concurrent imports of the
        // same file name can never end up writing to the same path.
        val target = claimUniqueImportTarget(importsDir, safeName)
        // Mark the claim as in-flight so a second import's
        // cleanupStaleImports() doesn't mistake it for a leftover.
        activeImportTargets.add(target.absolutePath)
        // Write to a ".part" sidecar and rename onto the claim on success:
        // if the process is killed mid-copy only the sidecar is left behind
        // (swept by cleanupStaleImports), while the claimed final name is
        // never occupied by a truncated copy — so the next same-name import
        // reuses the original name instead of being forced onto
        // "name (2).epub". renameTo() within one directory is an atomic
        // rename(2) on Linux, replacing the zero-byte claim file.
        val partFile = File(target.absolutePath + IMPORT_PART_SUFFIX)
        try {
            contentResolver.openInputStream(uri).use { input ->
                requireNotNull(input) { "Unable to open selected EPUB." }
                if (!importLifecycle.isCurrent(taskGeneration)) {
                    // The watchdog replaced the executor while openInputStream()
                    // was blocked: abort before registering the stream —
                    // this pick is past its deadline (the caller answers
                    // PICK_TIMEOUT).
                    throw ImportStaleException()
                }
                // Register the stream so the pick watchdog can un-wedge a
                // read() stuck inside a stalled cloud provider: at the
                // deadline it closes exactly this holder (compareAndSet),
                // read() throws IOException, and the single importExecutor
                // thread is freed for the next import.
                val holder = ActiveImport(input, deadlineElapsed)
                // P2-#9/P2-#16: re-check the generation and register
                // atomically. This task may have been suspended between the
                // check above and this registration while the watchdog
                // replaced the executor and a newer import registered its
                // own holder; a stale registration would overwrite it and
                // orphan its stream from watchdog un-wedging.
                registerImportHolder(taskGeneration, holder)
                try {
                    if (!importLifecycle.isCurrent(taskGeneration)) {
                        throw ImportStaleException()
                    }
                    FileOutputStream(partFile).use { output ->
                        // Chunked (not input.copyTo) so the copy can abort when
                        // it outlives the Dart 5-minute timeout: continuing would
                        // produce an orphan whose reply Dart already dropped.
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            if (SystemClock.elapsedRealtime() > deadlineElapsed) {
                                throw IllegalStateException(
                                    "Pick timed out during copy."
                                )
                            }
                            val n = input.read(buffer)
                            if (!importLifecycle.isCurrent(taskGeneration)) {
                                throw ImportStaleException()
                            }
                            if (n <= 0) {
                                break
                            }
                            sizeLimit.acceptChunk(n)
                            output.write(buffer, 0, n)
                        }
                    }
                } finally {
                    activeImport.compareAndSet(holder, null)
                }
            }
            if (!importLifecycle.isCurrent(taskGeneration)) {
                throw ImportStaleException()
            }
            if (!partFile.renameTo(target)) {
                throw IllegalStateException("Unable to finalize imported EPUB.")
            }
        } catch (error: Exception) {
            // Don't leave a truncated sidecar or a zero-byte claim behind.
            removeFailedImport(partFile, target)
            throw error
        } finally {
            activeImportTargets.remove(target.absolutePath)
        }
        return target.absolutePath
    }

    /** Best-effort size of the picked document in bytes, or -1 when the
     * provider doesn't report one. Used for the pre-copy free-space check. */
    private fun querySourceSize(uri: Uri): Long {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (index >= 0 && !cursor.isNull(index)) cursor.getLong(index) else -1L
                } else {
                    -1L
                }
            } ?: -1L
        } catch (_: Exception) {
            -1L
        }
    }

    private fun queryDisplayName(uri: Uri): String {
        contentResolver.query(uri, null, null, null, null).use { cursor ->
            if (cursor != null && cursor.moveToFirst()) {
                val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (index >= 0) {
                    return cursor.getString(index).orEmpty()
                }
            }
        }
        return uri.lastPathSegment.orEmpty()
    }

    /**
     * Last-resort EPUB check when neither the file suffix nor the
     * provider-declared MIME type identifies an EPUB: an EPUB is a ZIP
     * archive, so its first four bytes are PK\x03\x04. A non-EPUB ZIP that
     * slips through is rejected later by the Dart-side structure check.
     *
     * The probe stream is registered in [activeImport]: like the copy
     * stream, a read() wedged inside a stalled cloud provider must be
     * closable by the pick watchdog / onDestroy. Unregistered, the watchdog
     * would see no stream and only replace the executor, leaking the
     * thread, the stream, and the Activity context it pins.
     */
    private fun hasZipMagicBytes(
        uri: Uri,
        taskGeneration: Int,
        deadlineElapsed: Long,
    ): Boolean {
        var holder: ActiveImport? = null
        try {
            val stream = contentResolver.openInputStream(uri) ?: return false
            if (!importLifecycle.isCurrent(taskGeneration)) {
                try {
                    stream.close()
                } catch (_: Exception) {
                }
                return false
            }
            holder = ActiveImport(stream, deadlineElapsed)
            // P2-#16: same generation race as the copy task's registration
            // above — a stale probe must not overwrite a newer import's
            // holder. Check and register atomically; on a stale generation
            // bow out instead (the caller's generation check right after
            // this call still reports PICK_TIMEOUT).
            try {
                registerImportHolder(taskGeneration, holder)
            } catch (_: ImportStaleException) {
                try {
                    stream.close()
                } catch (_: Exception) {
                }
                return false
            }
            return stream.use { input ->
                if (!importLifecycle.isCurrent(taskGeneration)) return@use false
                val header = ByteArray(4)
                var read = 0
                while (read < 4) {
                    val n = input.read(header, read, 4 - read)
                    if (!importLifecycle.isCurrent(taskGeneration)) return@use false
                    if (n <= 0) {
                        break
                    }
                    read += n
                }
                read == 4 &&
                    header[0] == 0x50.toByte() &&
                    header[1] == 0x4B.toByte() &&
                    header[2] == 0x03.toByte() &&
                    header[3] == 0x04.toByte()
            }
        } catch (_: Exception) {
            // The watchdog closes the registered probe stream at the
            // deadline but (unlike the pre-registration wedge) does NOT
            // replace the executor, so the generation check below would not
            // fire: report the deadline expiry explicitly instead of
            // misreporting INVALID_FILE_TYPE. Mirrors the copy loop's own
            // elapsed-time check.
            if (SystemClock.elapsedRealtime() >= deadlineElapsed) {
                throw ImportStaleException()
            }
            return false
        } finally {
            // Only clear our own registration: the watchdog may have taken
            // the holder and closed the stream already (compareAndSet then
            // no-ops here), and a newer pick's stream must never be
            // disturbed.
            holder?.let { activeImport.compareAndSet(it, null) }
        }
    }

    companion object {
        private const val PICKER_REQUEST_CODES_STATE = "epub_picker_request_codes"
        /** Native-side backstop matching the Dart 5-minute picker timeout. */
        private const val PICK_TIMEOUT_MS = 5L * 60 * 1000
        /** imports/ files older than this are deleted unconditionally by
         * cleanupStaleImports. */
        private const val IMPORT_MAX_AGE_MS = 7L * 24 * 60 * 60 * 1000
        /** Cap for imports/: newest files win, oldest evicted first. */
        private const val MAX_IMPORT_FILES = 20
        private const val MAX_IMPORT_BYTES = 1024L * 1024 * 1024
        /** imports/ files younger than this are exempt from the count/size
         * cap: a book imported minutes ago may be mid-translation (its
         * source is re-read at repack time), so the cap must never take it. */
        private const val IMPORT_CAP_GRACE_MS = 24L * 60 * 60 * 1000
        /** "*.part" sidecars younger than this are exempt from the orphan
         * sweep: an in-flight copy's sidecar is legitimately fresh. */
        private const val IMPORT_PART_GRACE_MS = 60L * 60 * 1000
        /** Suffix of the in-progress copy sidecar (see copyUriToAppFile). */
        private const val IMPORT_PART_SUFFIX = ".part"
    }
}
