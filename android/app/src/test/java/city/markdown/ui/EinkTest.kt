package city.markdown.ui

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class EinkTest {
    @Test
    fun detectsKnownEinkVendors() {
        assertTrue(EinkDetector.isEinkDevice("ONYX", "ONYX", "Go7", "Go7", "Go7"))
        assertTrue(EinkDetector.isEinkDevice("Onyx International", "BOOX", "Note Air", "noteair", "noteair"))
        assertTrue(EinkDetector.isEinkDevice("Kobo", "Kobo", "Libra Colour", "libra", "libra"))
        assertTrue(EinkDetector.isEinkDevice("PocketBook", "PocketBook", "InkPad 4", "inkpad", "inkpad"))
        assertTrue(EinkDetector.isEinkDevice("reMarkable", "reMarkable", "Paper Pro", "ferrari", "ferrari"))
        assertTrue(EinkDetector.isEinkDevice("Mudita", "Mudita", "Kompakt", "kompakt", "kompakt"))
        assertTrue(EinkDetector.isEinkDevice("Supernote", "Supernote", "A5X", "supernote", "a5x"))
        assertTrue(EinkDetector.isEinkDevice("Dasung", "Dasung", "Paperlike", "paperlike", "paperlike"))
        assertTrue(EinkDetector.isEinkDevice("Bigme", "Bigme", "Galaxy", "bigme", "galaxy"))
        assertTrue(EinkDetector.isEinkDevice("Moaan", "Moaan", "InkPalm", "inkpalm", "inkpalm"))
    }

    @Test
    fun detectsHisenseEinkPhonesButNotTvs() {
        assertTrue(EinkDetector.isEinkDevice("Hisense", "Hisense", "A9", "hlte", "a9"))
        assertTrue(EinkDetector.isEinkDevice("Hisense", "Hisense", "Hi Reader", "reader", "reader"))
        assertFalse(EinkDetector.isEinkDevice("Hisense", "Hisense", "H55E3G", "tv", "h55e3g"))
    }

    @Test
    fun genericPhonesAreStandardDisplays() {
        assertFalse(EinkDetector.isEinkDevice("Google", "google", "Pixel 7a", "lynx", "lynx"))
        assertFalse(EinkDetector.isEinkDevice("samsung", "samsung", "SM-S911B", "dm3q", "dm3q"))
        assertFalse(EinkDetector.isEinkDevice("Xiaomi", "Redmi", "220733SG", "rubens", "rubens"))
        assertFalse(EinkDetector.isEinkDevice(null, null, null, null, null))
        assertTrue(EinkDetector.isEinkDevice("Acme", "acme", "EPD Reader", "x", "x"))
        assertTrue(EinkDetector.isEinkDevice("Acme", "acme", "eink note", "x", "x"))
    }

    @Test
    fun displayModeParsesSavedKeys() {
        assertEquals(DisplayMode.AUTO, DisplayMode.fromKey(null))
        assertEquals(DisplayMode.AUTO, DisplayMode.fromKey("bogus"))
        assertEquals(DisplayMode.AUTO, DisplayMode.fromKey("auto"))
        assertEquals(DisplayMode.EINK, DisplayMode.fromKey("eink"))
        assertEquals(DisplayMode.STANDARD, DisplayMode.fromKey("standard"))
    }

    @Test
    fun readerPreferencesClampAndStep() {
        assertEquals(ReaderPrefsLimits.MIN_TEXT_SIZE, ReaderPrefsLimits.clampTextSize(2))
        assertEquals(ReaderPrefsLimits.MAX_TEXT_SIZE, ReaderPrefsLimits.clampTextSize(999))
        assertEquals(18, ReaderPrefsLimits.adjustedTextSize(20, -1))
        assertEquals(ReaderPrefsLimits.MAX_TEXT_SIZE, ReaderPrefsLimits.adjustedTextSize(32, 1))
        assertEquals(ReaderPrefsLimits.MIN_LINE_SPACING_TENTHS, ReaderPrefsLimits.clampLineSpacingTenths(1))
        assertEquals(14, ReaderPrefsLimits.adjustedLineSpacingTenths(15, -1))
        assertEquals(16, ReaderPrefsLimits.adjustedLineSpacingTenths(15, 1))
        assertEquals(ReaderPrefsLimits.MIN_MARGIN, ReaderPrefsLimits.clampMargin(-20))
        assertEquals(24, ReaderPrefsLimits.adjustedMargin(16, 1))
        assertEquals(ReaderPrefsLimits.MAX_MARGIN, ReaderPrefsLimits.adjustedMargin(40, 1))
    }

    @Test
    fun paginationPacksLinesAndContinuesBlocks() {
        val blocks = listOf(
            FlowBlock(
                blockIndex = 0,
                keepWithNext = false,
                gapBefore = 0f,
                lines = listOf(
                    FlowLine(0, 5, 40f),
                    FlowLine(6, 10, 40f),
                    FlowLine(11, 15, 40f),
                ),
            ),
            FlowBlock(
                blockIndex = 1,
                keepWithNext = false,
                gapBefore = 10f,
                lines = listOf(FlowLine(0, 4, 30f)),
            ),
        )
        val pages = EinkPaging.paginate(blocks, 100f)
        assertEquals(2, pages.size)
        assertEquals(listOf(PageItem(0, 0, 10, continuation = false, gapBefore = 0f)), pages[0].items)
        // Block 0 continues on page 2, then block 1 fits after it only if it fits; 40 + 10 + 30 = 80.
        assertEquals(
            listOf(
                PageItem(0, 11, 15, continuation = true, gapBefore = 0f),
                PageItem(1, 0, 4, continuation = false, gapBefore = 10f),
            ),
            pages[1].items,
        )
        assertEquals(0, pages[0].anchorBlock)
        assertEquals(11, pages[1].anchorOffset)
    }

    @Test
    fun headingStaysWithFollowingLine() {
        val blocks = listOf(
            FlowBlock(0, keepWithNext = false, gapBefore = 0f, lines = listOf(FlowLine(0, 5, 50f))),
            FlowBlock(1, keepWithNext = true, gapBefore = 14f, lines = listOf(FlowLine(0, 7, 30f))),
            FlowBlock(2, keepWithNext = false, gapBefore = 8f, lines = listOf(FlowLine(0, 9, 30f))),
        )
        val pages = EinkPaging.paginate(blocks, 100f)
        assertEquals(2, pages.size)
        assertEquals(listOf(0), pages[0].items.map { it.blockIndex })
        assertEquals(listOf(1, 2), pages[1].items.map { it.blockIndex })
    }

    @Test
    fun tableContinuationReservesRepeatedHeaderHeight() {
        val blocks = listOf(
            FlowBlock(
                blockIndex = 0,
                keepWithNext = false,
                gapBefore = 0f,
                lines = listOf(
                    FlowLine(0, 1, 20f),
                    FlowLine(1, 2, 50f),
                    FlowLine(2, 3, 50f),
                ),
                repeatLeadingPx = 20f,
            ),
        )
        val pages = EinkPaging.paginate(blocks, 80f)
        assertEquals(2, pages.size)
        assertEquals(listOf(PageItem(0, 0, 2, false, 0f)), pages[0].items)
        assertEquals(listOf(PageItem(0, 2, 3, true, 0f)), pages[1].items)
        // With a repeated 20px header, page 2 uses 20 + 50 = 70 of 80px; a 15px next block still fits.
        val withNext = blocks + FlowBlock(1, false, 0f, listOf(FlowLine(0, 1, 9f)))
        val pages2 = EinkPaging.paginate(withNext, 80f)
        assertEquals(2, pages2.size)
        assertEquals(listOf(0, 1), pages2[1].items.map { it.blockIndex })
    }

    @Test
    fun pageForAnchorClampsAndFindsContainingPage() {
        val pages = listOf(
            PagedPage(listOf(PageItem(0, 0, 10, false, 0f))),
            PagedPage(listOf(PageItem(0, 10, 20, true, 0f))),
            PagedPage(listOf(PageItem(1, 0, 5, false, 0f))),
        )
        assertEquals(0, EinkPaging.pageForAnchor(pages, 0, 0))
        assertEquals(1, EinkPaging.pageForAnchor(pages, 0, 12))
        assertEquals(2, EinkPaging.pageForAnchor(pages, 1, 0))
        assertEquals(2, EinkPaging.pageForAnchor(pages, 9, 99))
        assertEquals(0, EinkPaging.pageForAnchor(emptyList(), 3, 4))
    }

    @Test
    fun parsesMarkdownBlocks() {
        val md = """
            # Title
            Intro line one
            intro line two

            - bullet item
            1. numbered item

            > quoted text

            ```
            val x = 1
            ```
            ---
            | A | B |
            |---|---|
            | 1 | 2 |
        """.trimIndent()
        val blocks = parseEinkBlocks(md)
        assertEquals(EinkBlock.Heading(1, "Title"), blocks[0])
        assertEquals(EinkBlock.Paragraph("Intro line one\nintro line two"), blocks[1])
        assertEquals(EinkBlock.ListItem("•", "bullet item"), blocks[2])
        assertEquals(EinkBlock.ListItem("1.", "numbered item"), blocks[3])
        assertEquals(EinkBlock.Quote("quoted text"), blocks[4])
        assertEquals(EinkBlock.Code("val x = 1"), blocks[5])
        assertEquals(EinkBlock.Rule, blocks[6])
        val table = blocks[7] as EinkBlock.Table
        assertEquals(listOf("A", "B"), table.table.header)
        assertEquals(listOf(listOf("1", "2")), table.table.rows)
    }

    @Test
    fun columnWidthsKeepMinimumsAndFillAvailable() {
        val widths = EinkPaging.distributeColumnWidths(
            naturals = listOf(400f, 1200f, 300f),
            minimums = listOf(100f, 150f, 80f),
            available = 1000f,
        )
        assertEquals(1000f, widths.sum(), 0.5f)
        assertTrue(widths[0] >= 100f)
        assertTrue(widths[1] >= 150f)
        assertTrue(widths[2] >= 80f)
        assertTrue(widths[1] > widths[0] && widths[0] > widths[2])
        // When even minimums do not fit, columns shrink proportionally to their minimums.
        val tight = EinkPaging.distributeColumnWidths(
            naturals = listOf(400f, 1200f),
            minimums = listOf(200f, 600f),
            available = 400f,
        )
        assertEquals(400f, tight.sum(), 0.5f)
        assertEquals(100f, tight[0], 0.5f)
        assertEquals(300f, tight[1], 0.5f)
        // Natural widths that fit simply fill the width proportionally.
        val roomy = EinkPaging.distributeColumnWidths(listOf(100f, 100f), listOf(80f, 80f), 400f)
        assertEquals(listOf(200f, 200f), roomy)
    }

    @Test(timeout = 2000)
    fun hashLinesThatAreNotHeadingsParseAsParagraphsWithoutStalling() {
        val samples = listOf(
            "#hashtag",
            "#1 priority",
            "#",
            "####### seven hashes",
            " # indented heading",
            "#tag and #another",
        )
        samples.forEach { sample ->
            val blocks = parseEinkBlocks(sample)
            assertEquals(
                sample,
                listOf(EinkBlock.Paragraph(sample)),
                blocks,
            )
        }
        // A paragraph still ends at a real heading, and the heading renders as a heading.
        val blocks = parseEinkBlocks("first line\n# Real heading\n#hashtag line")
        assertEquals(EinkBlock.Paragraph("first line"), blocks[0])
        assertEquals(EinkBlock.Heading(1, "Real heading"), blocks[1])
        assertEquals(EinkBlock.Paragraph("#hashtag line"), blocks[2])
    }

    @Test(timeout = 2000)
    fun longTokensWrapWithZeroWidthSpaces() {
        val token = "npub166yh9hg85x0kf82v25ygcyycl9u6elalvantdsfxam0m8p7ypz0szq6xh8"
        val wrapped = wrapLongToken(token, 8)
        assertTrue(wrapped.contains('\u200B'))
        assertEquals(token, wrapped.replace("\u200B", ""))
        val chunks = wrapped.split('\u200B')
        assertEquals(8, chunks.first().length)
        assertEquals("short", wrapLongToken("short", 8))
    }
}
