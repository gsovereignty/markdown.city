package city.markdown.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NoteDiffTest {
    @Test
    fun unifiedBodyDiffMatchesExpectedShapeAndCounts() {
        val d = NoteDiffBuilder.bodyDiff("a\nb\nc", "a\nB\nc")
        assertEquals(
            "--- before\n+++ after\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c",
            d.unified,
        )
        assertFalse(d.truncated)
        assertEquals(1, d.addedLines)
        assertEquals(1, d.removedLines)
        assertEquals(5, d.beforeChars)
        assertEquals(5, d.afterChars)
    }

    @Test
    fun emptyAndUnchangedCases() {
        val insert = NoteDiffBuilder.bodyDiff("", "a")
        assertEquals("--- before\n+++ after\n@@ -0,0 +1 @@\n+a", insert.unified)
        assertEquals(1, insert.addedLines)
        assertEquals(0, insert.removedLines)
        assertEquals(0, insert.beforeChars)

        val remove = NoteDiffBuilder.bodyDiff("a", "")
        assertEquals("--- before\n+++ after\n@@ -1 +0,0 @@\n-a", remove.unified)
        assertEquals(0, remove.addedLines)
        assertEquals(1, remove.removedLines)

        val same = NoteDiffBuilder.bodyDiff("same", "same")
        assertFalse(same.truncated)
        assertEquals("", same.unified)
        assertEquals(0, same.addedLines)
        assertEquals(0, same.removedLines)
    }

    @Test
    fun titleTagsAndTruncationCap() {
        val full = NoteDiffBuilder.diff("Old", "base", listOf("a"), "New", "base\nnew", listOf("a", "b"))
        assertEquals("Old", full.titleBefore)
        assertEquals("New", full.titleAfter)
        assertEquals(listOf("a"), full.tagsBefore)
        assertEquals(listOf("a", "b"), full.tagsAfter)
        assertEquals(1, full.body.addedLines)
        assertTrue(full.body.unified.contains("+new"))

        val bigBefore = (1..3000).joinToString("\n") { "old line $it " + "x".repeat(40) }
        val bigAfter = (1..3000).joinToString("\n") { "new line $it " + "x".repeat(40) }
        val big = NoteDiffBuilder.bodyDiff(bigBefore, bigAfter)
        assertTrue(big.truncated)
        assertTrue(big.unified.toByteArray(Charsets.UTF_8).size <= NoteDiffBuilder.DIFF_CAP_BYTES)
        assertEquals(3000, big.addedLines)
        assertEquals(3000, big.removedLines)
        assertEquals(bigBefore.codePointCount(0, bigBefore.length), big.beforeChars)
        assertEquals(bigAfter.codePointCount(0, bigAfter.length), big.afterChars)
    }
}
