package com.yang.epubtranslator

import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertThrows
import org.junit.Test

class DownloadCopyTest {
    private fun withFiles(block: (File, File) -> Unit) {
        val source = File.createTempFile("folio-input-", ".epub")
        val target = File.createTempFile("folio-download-", ".epub")
        try {
            source.writeBytes(ByteArray(65537) { it.toByte() })
            block(source, target)
        } finally {
            source.delete()
            target.delete()
        }
    }

    @Test fun completeFileIsReadableWhenWriteReturns() = withFiles { source, target ->
        FileOutputStream(target).use { output ->
            writeDownload(source, source.length(), output)
            assertArrayEquals(source.readBytes(), target.readBytes())
        }
    }

    @Test fun emptySourceDoesNotPublish() = withFiles { source, target ->
        source.writeBytes(byteArrayOf())
        FileOutputStream(target).use { output ->
            assertThrows(IOException::class.java) { writeDownload(source, 0L, output) }
        }
    }

    @Test fun changedSourceLengthDoesNotPublish() = withFiles { source, target ->
        FileOutputStream(target).use { output ->
            assertThrows(IOException::class.java) { writeDownload(source, source.length() + 1, output) }
        }
    }

    @Test fun shortWriteDoesNotPublish() = withFiles { source, target ->
        val dropped = object : FileOutputStream(target) {
            override fun write(bytes: ByteArray, off: Int, len: Int) = Unit
        }
        dropped.use { output ->
            assertThrows(IOException::class.java) { writeDownload(source, source.length(), output) }
        }
    }

    @Test fun flushFailureDoesNotPublish() = withFiles { source, target ->
        val broken = object : FileOutputStream(target) {
            override fun flush() { throw IOException("write failed") }
        }
        broken.use { output ->
            assertThrows(IOException::class.java) { writeDownload(source, source.length(), output) }
        }
    }
}
