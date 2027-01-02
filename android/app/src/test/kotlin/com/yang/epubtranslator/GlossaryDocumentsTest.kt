package com.yang.epubtranslator

import org.junit.Assert.assertEquals
import org.junit.Test

class GlossaryDocumentsTest {
    @Test fun acceptsExactLimit() {
        assertEquals(GLOSSARY_BYTES, readGlossaryBytes(ByteArray(GLOSSARY_BYTES).inputStream()).size)
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsOverLimit() {
        readGlossaryBytes(ByteArray(GLOSSARY_BYTES + 1).inputStream())
    }
}
