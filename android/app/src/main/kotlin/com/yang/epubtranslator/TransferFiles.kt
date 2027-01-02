package com.yang.epubtranslator

import java.io.File

/** Headroom added to the reported source size in the pre-copy
 * free-space check. */
internal const val IMPORT_SPACE_MARGIN_BYTES = 10L * 1024 * 1024

/** File names are truncated to this many UTF-8 bytes (ext4 caps a
 * single path component at 255). */
private const val MAX_FILE_NAME_BYTES = 200

internal fun claimUniqueImportTarget(directory: File, fileName: String): File {
    val dotIndex = fileName.lastIndexOf('.')
    val baseName = if (dotIndex > 0) fileName.substring(0, dotIndex) else fileName
    val extension = if (dotIndex > 0) fileName.substring(dotIndex) else ""
    var counter = 1
    while (true) {
        val candidate = if (counter <= 1) {
            File(directory, fileName)
        } else {
            File(directory, "$baseName ($counter)$extension")
        }
        // createNewFile() is atomic (O_CREAT|O_EXCL): exactly one racing
        // thread gets `true`. An IOException (e.g. unwritable dir)
        // propagates to the caller instead of looping forever.
        if (candidate.createNewFile()) {
            return candidate
        }
        counter += 1
    }
}

internal fun sanitizeFileName(name: String): String {
    // Beyond the classic illegal characters, also strip C0 controls
    // and DEL: a document provider's display name can legally contain
    // '\n' (it is valid on Linux file systems and in Java strings),
    // and that name flows straight into the foreground-service
    // notification text and log lines, breaking their layout. NUL is
    // rejected by every file system, so it goes too.
    val sanitized = name.replace(Regex("[\\\\/:*?\"<>|\u0000-\u001f\u007f]"), "_").trim()
    // "." and ".." survive the character filter but are directory
    // references, not file names; fall back to the default instead of
    // resolving against the staging/downloads directory.
    if (sanitized.isBlank() || sanitized == "." || sanitized == "..") {
        return "translated.epub"
    }
    return truncateFileNameBytes(sanitized)
}

/**
 * Truncates a file name to MAX_FILE_NAME_BYTES UTF-8 bytes: a single
 * path component is capped at 255 bytes on ext4, and an overlong name
 * would otherwise fail deep inside MediaStore with PICK_FAILED. The
 * cut never splits a multi-byte character (it backs off to the last
 * complete character), and the extension is preserved when it is short
 * enough to be worth keeping.
 */
private fun truncateFileNameBytes(name: String): String {
    val bytes = name.toByteArray(Charsets.UTF_8)
    if (bytes.size <= MAX_FILE_NAME_BYTES) {
        return name
    }
    val dot = name.lastIndexOf('.')
    val suffix = if (dot > 0) name.substring(dot) else ""
    val suffixBytes = suffix.toByteArray(Charsets.UTF_8).size
    if (suffixBytes > MAX_FILE_NAME_BYTES / 2) {
        // Pathological "extension": not worth preserving, just cut.
        return cutUtf8Bytes(bytes, MAX_FILE_NAME_BYTES)
    }
    val baseBudget = (MAX_FILE_NAME_BYTES - suffixBytes).coerceAtLeast(1)
    return cutUtf8Bytes(bytes, baseBudget) + suffix
}

/** Cuts a UTF-8 byte array to at most [maxBytes] bytes, backing off to
 * the last complete character so no multi-byte sequence is split. A
 * cut landing exactly on a character boundary keeps that character;
 * only a character genuinely split by the cut is dropped. */
private fun cutUtf8Bytes(bytes: ByteArray, maxBytes: Int): String {
    val limit = maxBytes.coerceAtMost(bytes.size)
    if (limit <= 0) {
        return ""
    }
    // Find the lead byte of the last character at or before the limit.
    var lead = limit - 1
    while (lead > 0 && (bytes[lead].toInt() and 0xC0) == 0x80) {
        lead--
    }
    val expectedLen = when (bytes[lead].toInt() and 0xF0) {
        0xC0, 0xD0 -> 2
        0xE0 -> 3
        0xF0 -> 4
        else -> 1 // ASCII (or a malformed lead, which can't occur here)
    }
    // Keep the character only when it ends at or before the limit.
    // A zero cut is legitimate (no complete character fits in the
    // budget, e.g. maxBytes=1 with a multibyte lead): decoding zero
    // bytes yields "", while forcing at least 1 byte would decode a
    // lone lead byte as U+FFFD.
    val cut = if (lead + expectedLen <= limit) limit else lead
    return String(bytes, 0, cut, Charsets.UTF_8)
}

/** Thrown when the pre-copy free-space check fails; mapped to the
 * PICK_NO_SPACE channel error so Dart can show a localized message. */
internal class ImportNoSpaceException(message: String) : Exception(message)
