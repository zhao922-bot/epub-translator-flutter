package com.yang.epubtranslator

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.util.concurrent.Executors

internal const val GLOSSARY_BYTES = 1048576

internal fun readGlossaryBytes(input: InputStream): ByteArray {
    val output = ByteArrayOutputStream()
    val buffer = ByteArray(8192)
    while (true) {
        val n = input.read(buffer)
        if (n == -1) break
        require(n > 0 && n <= GLOSSARY_BYTES - output.size())
        output.write(buffer, 0, n)
    }
    return output.toByteArray()
}

/** SAF grants access only to the document the user selects. No storage permission. */
internal class GlossaryDocuments(private val activity: Activity) {
    private companion object {
        const val PICK = 4840
        const val CREATE = 4841
    }
    private data class Request(val reply: MethodChannel.Result, val data: ByteArray?)
    private var pending: Request? = null
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val timeout = Runnable { fail() }

    fun start(call: MethodCall, reply: MethodChannel.Result) {
        if (pending != null) {
            reply.error("BUSY", null, null)
            return
        }
        val save = call.method == "exportGlossary"
        val bytes = call.argument<ByteArray>("data")
        if (save && (bytes == null || bytes.size > GLOSSARY_BYTES)) {
            reply.error("INVALID", null, null)
            return
        }
        pending = Request(reply, if (save) bytes else null)
        try {
            val intent = Intent(if (save) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
            if (save) {
                val name = requireNotNull(call.argument<String>("name"))
                intent.type = when (name.substringAfterLast('.')) {
                    "json" -> "application/json"
                    "tsv" -> "text/tab-separated-values"
                    else -> "text/plain"
                }
                intent.putExtra(Intent.EXTRA_TITLE, name)
            } else {
                // Providers often label TSV and TXT as application/octet-stream.
                intent.type = "*/*"
            }
            activity.startActivityForResult(intent, if (save) CREATE else PICK)
        } catch (_: Exception) {
            fail()
        }
    }

    private fun fail() {
        val request = pending ?: return
        pending = null
        request.reply.error("GLOSSARY_IO", null, null)
    }

    fun complete(code: Int, result: Int, uri: Uri?): Boolean {
        if (code != PICK && code != CREATE) return false
        val request = pending ?: return true
        if ((code == CREATE) != (request.data != null)) return true
        if (result != Activity.RESULT_OK) {
            pending = null
            request.reply.success(null)
            return true
        }
        if (uri == null || uri.scheme != "content") {
            fail()
            return true
        }
        val resolver = activity.applicationContext.contentResolver
        main.postDelayed(timeout, 60000)
        io.execute {
            val value = try {
                if (request.data != null) {
                    requireNotNull(resolver.openOutputStream(uri, "wt")).use { it.write(request.data) }
                    true
                } else {
                    val column = OpenableColumns.DISPLAY_NAME
                    val name = resolver.query(uri, arrayOf(column), null, null, null)?.use {
                        if (it.moveToFirst()) it.getString(0) else null
                    } ?: error("No document name")
                    require(name.substringAfterLast('.').lowercase() in setOf("json", "tsv", "txt"))
                    val bytes = requireNotNull(resolver.openInputStream(uri)).use(::readGlossaryBytes)
                    mapOf("name" to name, "data" to bytes)
                }
            } catch (_: Exception) {
                null
            }
            main.post {
                if (pending === request) {
                    main.removeCallbacks(timeout)
                    if (value == null) fail() else {
                        pending = null
                        request.reply.success(value)
                    }
                }
            }
        }
        return true
    }

    fun dispose() {
        main.removeCallbacks(timeout)
        io.shutdownNow()
        fail()
    }
}
