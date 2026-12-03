package com.zouriel.terminal_launcher

/** One node of Snapchat's screen, as the accessibility service reads it. */
data class SnapNode(
    /** Short view id ("spotlight_container"), or null. Snapchat 14.x hides most as "0_resource_name_obfuscated". */
    val id: String?,
    val text: String?,
    val desc: String?,
    val visible: Boolean,
    val left: Int,
    val top: Int,
    val right: Int,
    val bottom: Int,
    /** Used by `phone screen` only. */
    val clickable: Boolean = false,
    val editable: Boolean = false,
)

/**
 * Decides whether Snapchat is showing reels, from a flat list of its screen's
 * nodes. Pure (no Android types), so it is tested against recorded screens.
 *
 * Snapchat 14.31 hides most view ids and never marks a tab as selected, so:
 *  - the Spotlight tab is its full-screen `spotlight_container`;
 *  - a reel opened inside Stories/Discover is the player showing an on-screen
 *    "Original Sound · <creator>" label (friends' stories don't have one).
 */
object SnapchatDetector {
    enum class Verdict { NONE, SPOTLIGHT_TAB, REEL_IN_VIEWER }

    fun classify(nodes: List<SnapNode>, rules: SnapchatRules, screenWidth: Int, screenHeight: Int): Verdict {
        val screenIds = rules.screenViewIds.map { it.substringAfter(":id/") }.toSet()
        for (n in nodes) {
            // Mostly on screen: a Spotlight page sliding away doesn't count.
            if (n.visible && n.id != null && n.id in screenIds && visibleWidth(n, screenWidth) * 2 > screenWidth) {
                return Verdict.SPOTLIGHT_TAB
            }
        }
        for (n in nodes) {
            val text = n.text ?: continue
            if (n.visible && onScreen(n, screenWidth, screenHeight) &&
                rules.reelTextPrefixes.any { text.startsWith(it) }
            ) {
                return Verdict.REEL_IN_VIEWER
            }
        }
        return Verdict.NONE
    }

    private fun visibleWidth(n: SnapNode, width: Int) = (minOf(n.right, width) - maxOf(n.left, 0)).coerceAtLeast(0)

    private fun onScreen(n: SnapNode, width: Int, height: Int) =
        n.left >= 0 && n.right <= width && n.top >= 0 && n.bottom <= height && n.right > n.left && n.bottom > n.top
}
