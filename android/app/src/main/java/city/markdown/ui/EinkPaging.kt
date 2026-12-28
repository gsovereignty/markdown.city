package city.markdown.ui

/** One measured line (or table row) inside a markdown block. Offsets are character offsets for
 *  text blocks and row-line indices for tables. Heights are in pixels. */
data class FlowLine(val start: Int, val end: Int, val height: Float)

/** A measured markdown block ready for pagination. [keepWithNext] keeps headings with the first
 *  line of the following block; [repeatLeadingPx] reserves repeated table-header height when a
 *  block continues onto a new page. */
data class FlowBlock(
    val blockIndex: Int,
    val keepWithNext: Boolean,
    val gapBefore: Float,
    val lines: List<FlowLine>,
    val repeatLeadingPx: Float = 0f,
)

/** A contiguous slice of one block placed on a page. [continuation] is true when the block began
 *  on an earlier page (so list markers are omitted). [gapBefore] is the block spacing in pixels. */
data class PageItem(
    val blockIndex: Int,
    val start: Int,
    val end: Int,
    val continuation: Boolean,
    val gapBefore: Float,
)

data class PagedPage(val items: List<PageItem>) {
    val anchorBlock: Int get() = items.firstOrNull()?.blockIndex ?: 0
    val anchorOffset: Int get() = items.firstOrNull()?.start ?: 0
}

/** Pure page packer: fits measured lines into fixed-height pages without splitting a line. */
object EinkPaging {
    fun paginate(blocks: List<FlowBlock>, pageHeight: Float): List<PagedPage> {
        if (blocks.isEmpty()) return emptyList()
        val safeHeight = if (pageHeight.isFinite() && pageHeight > 1f) pageHeight else 1f
        val pages = ArrayList<PagedPage>()
        var items = ArrayList<PageItem>()
        var used = 0f
        fun flush() {
            if (items.isNotEmpty()) {
                pages.add(PagedPage(items.toList()))
                items = ArrayList()
                used = 0f
            }
        }
        for ((blockPos, block) in blocks.withIndex()) {
            if (block.lines.isEmpty()) continue
            if (block.keepWithNext && items.isNotEmpty()) {
                val blockHeight = block.lines.sumOf { it.height.toDouble() }.toFloat()
                val next = blocks.drop(blockPos + 1).firstOrNull { it.lines.isNotEmpty() }
                val nextHeight = next?.let { it.gapBefore + (it.lines.firstOrNull()?.height ?: 0f) } ?: 0f
                if (used + block.gapBefore + blockHeight + nextHeight > safeHeight) flush()
            }
            var blockStarted = false
            var firstLineOfBlockPlaced = false
            var continuedFromPrevPage = false
            for (line in block.lines) {
                if (!firstLineOfBlockPlaced && items.isNotEmpty()) {
                    val gap = block.gapBefore
                    if (used + gap + line.height > safeHeight) flush()
                }
                if (blockStarted && continuedFromPrevPage && items.isEmpty()) {
                    // Continuation page of a table: reserve the repeated header height.
                    used += block.repeatLeadingPx
                }
                if (items.isNotEmpty()) {
                    val gap = if (!firstLineOfBlockPlaced) block.gapBefore else 0f
                    if (used + gap + line.height > safeHeight) {
                        flush()
                        if (blockStarted) continuedFromPrevPage = true
                        if (continuedFromPrevPage) used += block.repeatLeadingPx
                    }
                }
                val actualGap = if (!firstLineOfBlockPlaced && items.isNotEmpty()) block.gapBefore else 0f
                val last = items.lastOrNull()
                if (last != null && last.blockIndex == block.blockIndex) {
                    items[items.lastIndex] = last.copy(end = line.end)
                } else {
                    items.add(
                        PageItem(
                            blockIndex = block.blockIndex,
                            start = line.start,
                            end = line.end,
                            continuation = continuedFromPrevPage,
                            gapBefore = actualGap,
                        )
                    )
                }
                used += actualGap + line.height
                blockStarted = true
                firstLineOfBlockPlaced = true
            }
        }
        flush()
        return pages
    }

    /** Distributes table width across columns without squeezing any column below its widest
     *  word when the available width allows it. Falls back to proportional minimums otherwise. */
    fun distributeColumnWidths(naturals: List<Float>, minimums: List<Float>, available: Float): List<Float> {
        val count = naturals.size
        if (count == 0) return emptyList()
        val avail = if (available.isFinite() && available > 1f) available else 1f
        val natural = naturals.map { if (it.isFinite() && it > 0f) it else 1f }
        val mins = minimums.mapIndexed { i, m -> if (m.isFinite() && m > 0f) m else natural.getOrElse(i) { 1f } }
        val naturalSum = natural.sum()
        if (naturalSum <= avail) return natural.map { it * avail / naturalSum }
        val minSum = mins.sum()
        if (minSum >= avail) {
            val total = minSum.coerceAtLeast(1f)
            return mins.map { it * avail / total }
        }
        val extraBudget = avail - minSum
        val extraNatural = natural.mapIndexed { i, value -> (value - mins[i]).coerceAtLeast(0f) }
        val extraSum = extraNatural.sum()
        if (extraSum <= 0f) {
            val add = extraBudget / count
            return mins.map { it + add }
        }
        return mins.mapIndexed { i, minimum -> minimum + extraBudget * extraNatural[i] / extraSum }
    }

    /** Index of the page that contains (or most recently starts before) the anchor. */
    fun pageForAnchor(pages: List<PagedPage>, block: Int, offset: Int): Int {
        if (pages.isEmpty()) return 0
        var result = 0
        for (i in pages.indices) {
            val page = pages[i]
            val before = page.anchorBlock < block || (page.anchorBlock == block && page.anchorOffset <= offset)
            if (before) result = i else break
        }
        return result.coerceIn(0, pages.lastIndex)
    }
}
