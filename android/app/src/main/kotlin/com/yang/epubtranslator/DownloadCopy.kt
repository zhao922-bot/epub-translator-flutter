package com.yang.epubtranslator

import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * Finish the data write before clearing MediaStore's pending flag or returning
 * the legacy path. The caller owns the stream and removes failed downloads.
 */
internal fun writeDownload(source: File, expectedBytes: Long, output: FileOutputStream) {
    if (expectedBytes <= 0) throw IOException("Cannot save an empty EPUB.")
    val copied = source.inputStream().use { it.copyTo(output, 64 * 1024) }
    output.flush()
    if (copied != expectedBytes || output.channel.size() != expectedBytes) {
        throw IOException("Incomplete EPUB copy in Downloads.")
    }
    output.fd.sync()
}
