package com.yang.epubtranslator

import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.ContextWrapper
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import java.io.File
import java.io.FileOutputStream

/**
 * Writing bytes does not publish a MediaStore entry: IS_PENDING must also
 * be cleared on an existing row. Retry a zero-row update once, but never
 * report an invisible/missing download as saved. Provider exceptions are
 * deliberately propagated to the caller's existing delete/error path.
 */
internal fun clearPendingFlag(update: () -> Int, maxAttempts: Int = 2): Boolean {
    require(maxAttempts > 0) { "At least one pending-flag update is required." }
    repeat(maxAttempts) {
        if (update() > 0) return true
    }
    return false
}

/** Thrown when the pre-save free-space check fails; mapped to the
 * SAVE_NO_SPACE channel error so Dart can show a localized message
 * instead of the raw English native text. */
internal class SaveNoSpaceException(message: String) : Exception(message)

/** MediaStore Downloads entries stuck at IS_PENDING=1 older than
 * this are treated as orphans of a killed save and deleted. */
private const val STALE_PENDING_DOWNLOADS_MS = 60L * 60 * 1000

internal class DownloadStore(context: Context) : ContextWrapper(context.applicationContext) {
    @Volatile var latestDownload: Pair<String, Uri>? = null
        private set
    @Volatile var latestLegacyDownload: File? = null
        private set

    /**
     * Best-effort free space on the volume that hosts Downloads. Android 9
     * and below: the public Downloads directory itself. Android 10+:
     * MediaStore offers no File handle, so the primary shared-storage root
     * (where Downloads lives) is used instead. Returns null when the free
     * space cannot be determined — the save then proceeds and write errors
     * still surface as SAVE_FAILED.
     */
    @Suppress("DEPRECATION")
    private fun downloadsUsableSpace(): Long? {
        return try {
            val root = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                Environment.getExternalStorageDirectory()
            } else {
                Environment.getExternalStoragePublicDirectory(
                    Environment.DIRECTORY_DOWNLOADS
                )
            }
            val usable = root.usableSpace
            // usableSpace returns 0 when the path is missing/unmounted;
            // treat that as "unknown", not as "definitely full".
            if (usable <= 0) null else usable
        } catch (_: Exception) {
            null
        }
    }

    fun copyFileToDownloads(
        sourcePath: String,
        displayName: String,
        mimeType: String
    ): String {
        val source = File(sourcePath)
        require(source.exists()) { "Source file does not exist: $sourcePath" }
        val safeName = sanitizeFileName(displayName.ifBlank { source.name })

        // Fail fast when the disk clearly cannot hold the save: without
        // this the copy runs until ENOSPC and only then fails, wasting the
        // user's wait (the Q+ branch deletes the half-written entry, but
        // the legacy branch would leave a truncated file without the
        // catch below). Unknown free space (null) falls through to the
        // copy, whose write errors still surface as SAVE_FAILED.
        val sourceSize = source.length()
        if (sourceSize > 0) {
            val usableSpace = downloadsUsableSpace()
            if (usableSpace != null &&
                usableSpace < sourceSize + IMPORT_SPACE_MARGIN_BYTES
            ) {
                throw SaveNoSpaceException(
                    "Not enough free space to save this EPUB to Downloads " +
                        "(needs about ${sourceSize / 1024 / 1024} MB)."
                )
            }
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // Best-effort sweep of this app's own orphaned IS_PENDING=1
            // entries (e.g. the process died between writing the file and
            // flipping the flag). They are invisible and can never be
            // completed or removed by hand. Never blocks the save.
            cleanupStalePendingDownloads()
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                put(MediaStore.Downloads.MIME_TYPE, mimeType)
                put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = requireNotNull(
                contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ) { "Unable to create Downloads entry." }
            try {
                // Own the newly inserted pending row. "rw" requests a seekable
                // file so we can check its length and sync it before publishing.
                val descriptor = requireNotNull(contentResolver.openFileDescriptor(uri, "rw")) {
                    "Unable to write Downloads entry."
                }
                ParcelFileDescriptor.AutoCloseOutputStream(descriptor).use { output ->
                    writeDownload(source, sourceSize, output)
                }
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                // A zero-row update did not publish the download. Retry once
                // before failing; the enclosing catch removes the partial
                // entry and the channel reports SAVE_FAILED instead of success.
                check(clearPendingFlag({ contentResolver.update(uri, values, null, null) })) {
                    "Unable to publish Downloads entry after two attempts."
                }
                // MediaStore may rename a colliding file. Read the published
                // entry rather than reporting the requested (possibly old) name.
                return DownloadsSaveLocation.resolve(uri.toString()) {
                    contentResolver.query(
                        uri,
                        arrayOf(MediaStore.Downloads.DISPLAY_NAME),
                        null,
                        null,
                        null
                    )?.use { cursor ->
                        if (cursor.moveToFirst()) cursor.getString(0) else null
                    }
                }.also { latestDownload = it to uri }
            } catch (error: Exception) {
                try {
                    contentResolver.delete(uri, null, null)
                } catch (_: Exception) {
                    // Deleting the half-written entry is best effort; the
                    // original failure is what must surface.
                }
                throw error
            }
        }

        val downloads = Environment.getExternalStoragePublicDirectory(
            Environment.DIRECTORY_DOWNLOADS
        )
        downloads.mkdirs()
        // Never silently overwrite an existing file in Downloads; claim a
        // unique name atomically, same as the imports/ flow above.
        val target = claimUniqueImportTarget(downloads, safeName)
        try {
            FileOutputStream(target).use { output ->
                writeDownload(source, sourceSize, output)
            }
        } catch (error: Exception) {
            // Don't leave a truncated file in Downloads.
            target.delete()
            throw error
        }
        latestLegacyDownload = target
        return target.absolutePath
    }

    /**
     * Deletes this app's own MediaStore Downloads entries that are stuck at
     * IS_PENDING=1 and older than STALE_PENDING_DOWNLOADS_MS — orphans left
     * behind when the process died between writing the file and clearing
     * the pending flag. Such entries are invisible to the user and can
     * never be completed. Best effort only.
     */
    private fun cleanupStalePendingDownloads() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return
        }
        try {
            val cutoffSec = (System.currentTimeMillis() - STALE_PENDING_DOWNLOADS_MS) / 1000
            contentResolver.query(
                MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                arrayOf(MediaStore.Downloads._ID, MediaStore.Downloads.DATE_ADDED),
                "${MediaStore.Downloads.IS_PENDING} = 1 AND " +
                    "${MediaStore.Downloads.OWNER_PACKAGE_NAME} = ?",
                arrayOf(packageName),
                null
            )?.use { cursor ->
                val idIndex = cursor.getColumnIndexOrThrow(MediaStore.Downloads._ID)
                val dateIndex = cursor.getColumnIndex(MediaStore.Downloads.DATE_ADDED)
                val staleIds = mutableListOf<Long>()
                while (cursor.moveToNext()) {
                    val dateAddedSec = if (dateIndex >= 0) cursor.getLong(dateIndex) else 0L
                    // dateAddedSec <= 0 means the provider didn't report a
                    // date; don't assume such entries are stale.
                    if (dateAddedSec > 0 && dateAddedSec < cutoffSec) {
                        staleIds.add(cursor.getLong(idIndex))
                    }
                }
                for (id in staleIds) {
                    try {
                        contentResolver.delete(
                            ContentUris.withAppendedId(
                                MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                                id
                            ),
                            null,
                            null
                        )
                    } catch (_: Exception) {
                        // One bad entry must not stop the sweep.
                    }
                }
            }
        } catch (_: Exception) {
            // A failed sweep must not block saving.
        }
    }
}
