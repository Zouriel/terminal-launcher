package com.zouriel.terminal_launcher

/**
 * Icons and drawn buttons in a picture, for screens whose accessibility tree
 * says nothing (games, canvases): plain image heuristics, no model. Edges are
 * joined into blobs; blobs the size of an icon, or a full outline of a button,
 * are kept. Pure (an ARGB array), so it is unit-tested.
 */
object ShapeFinder {
    /** The picture is scaled to about this width first. */
    const val WIDTH = 360
    const val EDGE = 36
    const val MAX_SHAPES = 40

    /** Boxes in the picture's own pixels, best first. [skip]: areas already explained (text, labels). */
    fun find(argb: IntArray, w: Int, h: Int, skip: List<Box> = emptyList()): List<Box> {
        if (w < 16 || h < 16) return emptyList()
        val mask = BooleanArray(w * h)
        fun far(a: Int, b: Int): Boolean {
            val dr = kotlin.math.abs(((a shr 16) and 255) - ((b shr 16) and 255))
            val dg = kotlin.math.abs(((a shr 8) and 255) - ((b shr 8) and 255))
            val db = kotlin.math.abs((a and 255) - (b and 255))
            return maxOf(dr, dg, db) > EDGE
        }
        for (y in 0 until h - 2) for (x in 0 until w - 2) {
            val i = y * w + x
            // Two pixels apart: soft (anti-aliased) edges count too.
            if (far(argb[i], argb[i + 2]) || far(argb[i], argb[i + 2 * w])) mask[i + w + 1] = true
        }
        for (s in skip) for (y in s.top.coerceAtLeast(0) until s.bottom.coerceAtMost(h)) {
            val a = s.left.coerceIn(0, w); val b = s.right.coerceIn(0, w)
            if (b > a) mask.fill(false, y * w + a, y * w + b)
        }
        // Blobs: edge pixels within 2 px of each other.
        val seen = BooleanArray(w * h)
        val stack = IntArray(w * h)
        val found = ArrayList<Pair<Double, Box>>()
        for (start in mask.indices) {
            if (!mask[start] || seen[start]) continue
            var top = 0
            stack[top++] = start; seen[start] = true
            var x0 = w; var x1 = 0; var y0 = h; var y1 = 0; var n = 0
            var all = IntArray(256); var count = 0
            while (top > 0) {
                val p = stack[--top]
                if (count == all.size) all = all.copyOf(count * 2)
                all[count++] = p
                val px = p % w; val py = p / w
                n++
                if (px < x0) x0 = px; if (px > x1) x1 = px; if (py < y0) y0 = py; if (py > y1) y1 = py
                for (dy in -2..2) for (dx in -2..2) {
                    val qx = px + dx; val qy = py + dy
                    if (qx < 0 || qy < 0 || qx >= w || qy >= h) continue
                    val q = qy * w + qx
                    if (mask[q] && !seen[q]) { seen[q] = true; stack[top++] = q }
                }
            }
            val bw = x1 - x0 + 1; val bh = y1 - y0 + 1
            val box = Box(x0, y0, x1 + 1, y1 + 1)
            val small = w * .03
            if (bw < small || bh < small) continue
            val ratio = bw.toDouble() / bh
            val iconSized = bw <= w * .3 && bh <= w * .3 && ratio in .33..3.0 && n >= (bw + bh) * .7
            // How much of the outline is drawn: a button (or a card).
            val cols = BooleanArray(bw * 2); val rowsHit = BooleanArray(bh * 2)
            for (k in 0 until count) {
                val px = all[k] % w - x0; val py = all[k] / w - y0
                if (py <= 3) cols[px] = true
                if (py >= bh - 4) cols[bw + px] = true
                if (px <= 3) rowsHit[py] = true
                if (px >= bw - 4) rowsHit[bh + py] = true
            }
            val rim = cols.count { it } + rowsHit.count { it }
            val outline = rim.toDouble() / (2 * (bw + bh))
            val buttonLike = outline >= .62 && bh in (w * .05).toInt()..(w * .4).toInt() && bw <= w * .96 && ratio >= .8
            if (!iconSized && !buttonLike) continue
            found += (if (buttonLike) 1.0 + outline else minOf(1.0, n.toDouble() / (2 * (bw + bh)))) to box
        }
        // The outer one of nested shapes (a circle with a glyph in it is one button).
        val boxes = found.sortedByDescending { it.second.area }
        val kept = ArrayList<Pair<Double, Box>>()
        for (f in boxes) if (kept.none { it.second.overlap(f.second) > .7 * f.second.area }) kept += f
        // Drawn buttons (wide, with an outline) before icons, then the bigger ones.
        fun wide(f: Pair<Double, Box>) = f.first > 1 && f.second.width >= 1.5 * f.second.height
        return kept.sortedWith(compareByDescending<Pair<Double, Box>> { wide(it) }.thenByDescending { it.second.area }).take(MAX_SHAPES).map { it.second }
    }
}
