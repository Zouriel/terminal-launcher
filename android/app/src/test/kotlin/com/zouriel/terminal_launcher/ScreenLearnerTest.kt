package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Teach mode against Snapchat 14.31's real screens (names removed). */
class ScreenLearnerTest {
    private val w = 1080
    private val h = 2340
    private val screens by lazy {
        RecordedScreens.load("snapchat-14.31-screens.txt").associate { (t, n) -> t to ScreenLearner.features(n, w, h) }
    }
    private val spotlight = listOf("05:12:57", "05:12:59", "05:13:01")
    private val reel = "05:13:05"
    /** Chat, the Stories page, leaving Spotlight, friends' stories. */
    private val ordinary = listOf("05:12:52", "05:12:53", "05:12:54", "05:13:02", "05:13:04") +
        (6..14).map { "05:13:%02d".format(it) }

    private fun normals() = ordinary.map { screens.getValue(it) }

    @Test fun teachingOneSpotlightScreenCatchesTheOthersAndNothingOrdinary() {
        val markers = ScreenLearner.learn(listOf(screens.getValue("05:12:57")), normals())
        assertNotNull(markers)
        println("spotlight markers: $markers")
        for (t in spotlight) assertTrue(t, ScreenLearner.matches(markers!!, screens.getValue(t)))
        for (t in ordinary) assertFalse(t, ScreenLearner.matches(markers!!, screens.getValue(t)))
    }

    @Test fun teachingTheReelInStoriesLeavesFriendsStoriesAlone() {
        val markers = ScreenLearner.learn(listOf(screens.getValue(reel)), normals())
        assertNotNull(markers)
        println("reel markers: $markers")
        assertTrue(ScreenLearner.matches(markers!!, screens.getValue(reel)))
        for (t in ordinary) assertFalse(t, ScreenLearner.matches(markers, screens.getValue(t)))
    }

    @Test fun teachingTwoKindsTogetherKeepsWhatTheyShare() {
        // Spotlight tab + the reel in Stories: whatever both have, still not ordinary screens.
        val markers = ScreenLearner.learn(listOf(screens.getValue("05:12:57"), screens.getValue(reel)), normals())
        if (markers != null) {
            for (t in ordinary) assertFalse(t, ScreenLearner.matches(markers, screens.getValue(t)))
            assertTrue(ScreenLearner.matches(markers, screens.getValue(reel)))
        }
    }

    @Test fun anOrdinaryScreenCannotBeTaughtAgainstItself() {
        assertNull(ScreenLearner.learn(listOf(screens.getValue("05:12:52")), listOf(screens.getValue("05:12:52"))))
    }

    @Test fun featuresSkipCountsTimesHiddenAndOffScreenNodes() {
        val f = ScreenLearner.features(
            listOf(
                SnapNode("spotlight_container", null, null, true, 0, 0, w, h),
                SnapNode("0_resource_name_obfuscated", "Original Sound · someone", null, true, 57, 2055, 349, 2096),
                SnapNode(null, "632k", "21h ago", true, 0, 0, 100, 100),
                SnapNode("gone", "Hidden", null, false, 0, 0, 100, 100),
                SnapNode("left", "Offscreen", null, true, -900, 0, -100, 100),
            ),
            w, h,
        )
        assertEquals(setOf("id:spotlight_container", "text:Original Sound"), f)
    }
}
