package com.zouriel.terminal_launcher

import com.zouriel.terminal_launcher.SnapchatDetector.Verdict
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Against Snapchat 14.31.0.56's real screens, recorded on the owner's phone
 * with `reels snapchat record` (names replaced; resources/snapchat-14.31-screens.txt).
 */
class SnapchatDetectorTest {
    private val width = 1080
    private val height = 2340

    /** Screens in recording order: time -> nodes. */
    private val screens by lazy { RecordedScreens.load("snapchat-14.31-screens.txt") }

    private fun verdictAt(time: String) =
        SnapchatDetector.classify(screens.first { it.first == time }.second, SnapchatRules(), width, height)

    @Test fun theRecordingParses() {
        assertEquals(18, screens.size)
        // Every screen has Snapchat's bottom tab bar.
        for ((time, nodes) in screens) {
            assert(nodes.any { it.desc == "Spotlight" && it.id == "ngs_spotlight_icon_container" }) { time }
        }
    }

    @Test fun theSpotlightTabIsSpotlight() {
        for (time in listOf("05:12:57", "05:12:59", "05:13:01")) {
            assertEquals(time, Verdict.SPOTLIGHT_TAB, verdictAt(time))
        }
    }

    @Test fun aReelOpenedFromStoriesIsAReel() {
        assertEquals(Verdict.REEL_IN_VIEWER, verdictAt("05:13:05"))
    }

    @Test fun chatStoriesAndFriendsStoriesAreLeftAlone() {
        // Chat, the Stories page, leaving Spotlight (its page sliding away), and friends' stories.
        for (time in listOf("05:12:52", "05:12:53", "05:12:54", "05:13:02", "05:13:04") +
            (6..14).map { "05:13:%02d".format(it) }
        ) {
            assertEquals(time, Verdict.NONE, verdictAt(time))
        }
    }

    @Test fun rulesFromJsonKeepTheReelLabels() {
        val rules = SnapchatRules.fromJson("""{"reels":{"textPrefixes":["Son original"]}}""")
        assertEquals(listOf("Son original"), rules.reelTextPrefixes)
        assertEquals(listOf("Original Sound"), SnapchatRules.fromJson("{}").reelTextPrefixes)
    }
}
