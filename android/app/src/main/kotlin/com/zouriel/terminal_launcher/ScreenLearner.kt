package com.zouriel.terminal_launcher

/**
 * Teach mode: learns what a reels screen looks like from examples, so a
 * blocking rule survives app updates without code changes.
 *
 * A screen becomes a set of features (view ids that aren't obfuscated,
 * content descriptions, short UI texts). When the user marks a screen
 * ("Block this screen"), the learner keeps the features that every taught
 * example shares and that the ordinary screens it has seen don't have.
 * Pure (no Android types): tested against recorded screens.
 */
object ScreenLearner {
    /** Most rules need one marker; two when one alone also shows up on ordinary screens. */
    private const val MAX_MARKERS = 3

    /** Features of one screen: only nodes that are visible and on screen. */
    fun features(nodes: List<SnapNode>, width: Int, height: Int): Set<String> {
        val out = HashSet<String>()
        for (n in nodes) {
            if (!n.visible || n.right <= n.left || n.bottom <= n.top) continue
            if (n.left < 0 || n.top < 0 || n.right > width || n.bottom > height) continue
            val id = n.id
            if (!id.isNullOrBlank() && !id.startsWith("0_resource_name_obfuscated")) out += "id:$id"
            n.desc?.trim()?.let { d -> if (isUiWord(d)) out += "desc:$d" }
            n.text?.trim()?.let { raw ->
                // "Original Sound · creator" -> "Original Sound": the stable part.
                val t = raw.substringBefore(" · ").trim()
                if (isUiWord(t)) out += "text:$t"
            }
        }
        return out
    }

    /** Short, letter-based, no digits: labels like "Reels" or "Like", not counts, times or captions. */
    private fun isUiWord(s: String) =
        s.length in 2..28 && s.none { it.isDigit() } && s.count { it.isLetter() } >= 2 && s.split(' ').size <= 4

    private fun priority(feature: String) = when {
        feature.startsWith("id:") -> 3
        feature.startsWith("desc:") -> 2
        else -> 1
    }

    /**
     * Markers that identify the taught screens: present on every one of
     * [taught], and (together) on at most [tolerance] of [normal] screens
     * (a little slack for transition frames). Null when it can't tell them apart.
     */
    fun learn(
        taught: List<Set<String>>,
        normal: List<Set<String>>,
        tolerance: Double = 0.05,
        /** Screens the user said to allow: never matched, no slack. */
        forbidden: List<Set<String>> = emptyList(),
    ): List<String>? {
        if (taught.isEmpty()) return null
        val common = taught.reduce { a, b -> a intersect b }
        if (common.isEmpty()) return null
        val allowed = (normal.size * tolerance).toInt()
        fun hits(markers: List<String>) =
            if (forbidden.any { s -> markers.all { it in s } }) Int.MAX_VALUE
            else normal.count { s -> markers.all { it in s } }
        // Prefer stable kinds (ids, then labels), then the rarest on ordinary screens.
        val ranked = common.sortedWith(
            compareByDescending<String> { priority(it) }
                .thenBy { f -> normal.count { f in it } }
                .thenBy { it },
        )
        val markers = mutableListOf<String>()
        for (f in ranked) {
            if (hits(markers) <= allowed && markers.isNotEmpty()) break
            if (markers.size >= MAX_MARKERS) break
            // Only add what narrows the match.
            if (markers.isEmpty() || hits(markers + f) < hits(markers)) markers += f
        }
        return markers.takeIf { it.isNotEmpty() && hits(it) <= allowed }
    }

    fun matches(markers: List<String>, screen: Set<String>) = markers.isNotEmpty() && markers.all { it in screen }

    /** How alike two screens are (shared features / all features). */
    fun similarity(a: Set<String>, b: Set<String>): Double =
        if (a.isEmpty() && b.isEmpty()) 1.0 else (a intersect b).size.toDouble() / (a union b).size

}
