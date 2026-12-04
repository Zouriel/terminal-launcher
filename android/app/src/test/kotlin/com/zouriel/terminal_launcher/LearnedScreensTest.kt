package com.zouriel.terminal_launcher

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

class LearnedScreensTest {
    private val pkg = "com.snapchat.android"
    private lateinit var dir: File
    private var now = 1_000_000L
    private val screens by lazy {
        RecordedScreens.load("snapchat-14.31-screens.txt").associate { (t, n) -> t to ScreenLearner.features(n, 1080, 2340) }
    }
    private val spotlight = listOf("05:12:57", "05:12:59", "05:13:01")
    private val ordinary = listOf("05:12:52", "05:12:53", "05:12:54", "05:13:02", "05:13:04") +
        (6..14).map { "05:13:%02d".format(it) }

    @Before fun setUp() { dir = Files.createTempDirectory("learned").toFile() }
    @After fun tearDown() { dir.deleteRecursively() }

    private fun store() = LearnedScreens(File(dir, "screen-rules.json")) { now }

    /** Using the app normally for a while: ordinary screens get sampled. */
    private fun browse(s: LearnedScreens, times: List<String>) {
        for (t in times) {
            s.sample(pkg, screens.getValue(t))
            now += 3_000
        }
    }

    @Test fun teachOnceThenSpotlightIsBlockedAndOrdinaryScreensAreNot() {
        val s = store()
        browse(s, ordinary)
        now += 60_000
        val r = s.teach(pkg, screens.getValue("05:12:57"))
        assertTrue(r.toString(), r is LearnedScreens.Result.Learned)
        for (t in spotlight) assertNotNull(t, s.blocking(pkg, screens.getValue(t)))
        for (t in ordinary) assertNull(t, s.blocking(pkg, screens.getValue(t)))
    }

    @Test fun reelsWatchedBeforeTeachingDontSpoilTheLesson() {
        val s = store()
        browse(s, ordinary)
        // Watched Spotlight for a while (these get sampled too), then taught.
        browse(s, spotlight + spotlight)
        now += 60_000
        val r = s.teach(pkg, screens.getValue("05:12:57"))
        assertTrue(r.toString(), r is LearnedScreens.Result.Learned)
        for (t in ordinary) assertNull(t, s.blocking(pkg, screens.getValue(t)))
    }

    @Test fun rulesSurviveARestart() {
        val s = store()
        browse(s, ordinary)
        now += 60_000
        s.teach(pkg, screens.getValue("05:13:05"))
        val again = store()
        assertEquals(1, again.rules(pkg).size)
        assertNotNull(again.blocking(pkg, screens.getValue("05:13:05")))
        assertNull(again.blocking(pkg, screens.getValue("05:13:06")))
    }

    @Test fun allowingAScreenStopsAnyRuleFromBlockingIt() {
        val s = store()
        // Taught after little use: the rule may be broad.
        browse(s, listOf("05:12:52", "05:12:53", "05:12:54", "05:13:02", "05:13:04", "05:12:52", "05:12:53"))
        now += 60_000
        val r = s.teach(pkg, screens.getValue("05:13:05"))
        assertTrue(r.toString(), r is LearnedScreens.Result.Learned)
        val friendsStory = screens.getValue("05:13:06")
        if (s.blocking(pkg, friendsStory) != null) {
            s.allow(pkg, friendsStory)
            assertNull(s.blocking(pkg, friendsStory))
        }
        // And after allowing, a new lesson can't produce a rule that blocks it.
        s.allow(pkg, friendsStory)
        s.teach(pkg, screens.getValue("05:13:05"))
        assertNull(s.blocking(pkg, friendsStory))
    }

    @Test fun anIdenticalOrdinaryScreenCannotBeTaught() {
        val s = store()
        browse(s, ordinary)
        now += 60_000
        s.allow(pkg, screens.getValue("05:12:52"))
        assertEquals(LearnedScreens.Result.CannotTell, s.teach(pkg, screens.getValue("05:12:52")))
    }

    @Test fun teachingRightAwayIsRefusedUntilTheAppWasUsed() {
        val s = store()
        // Opened the app and taught within seconds: nothing ordinary seen yet.
        browse(s, ordinary.take(3))
        val r = s.teach(pkg, screens.getValue("05:12:57"))
        assertTrue(r.toString(), r is LearnedScreens.Result.NeedMoreUse)
        assertTrue(s.rules(pkg).isEmpty())
        // Screens from the last 20 s don't count (they may be the reels themselves).
        browse(s, ordinary.take(6))
        assertTrue(s.teach(pkg, screens.getValue("05:12:57")) is LearnedScreens.Result.NeedMoreUse)
        browse(s, ordinary)
        now += 60_000
        assertTrue(s.teach(pkg, screens.getValue("05:12:57")) is LearnedScreens.Result.Learned)
    }

    @Test fun sameReel10TimesKeepsRule() {
        val s = store()
        browse(s, ordinary)
        now += 60_000
        s.teach(pkg, screens.getValue("05:12:57"))
        val rule = s.rules(pkg).single()
        val reel = screens.getValue("05:12:57")
        repeat(10) { assertFalse(s.noteBlocked(pkg, rule, reel)) }
        assertEquals(1, s.rules(pkg).size)

        // Ordinary screens in between still reset the streak.
        repeat(10) {
            assertFalse(s.noteBlocked(pkg, rule, reel))
            s.noteOrdinary(pkg)
        }
        assertEquals(1, s.rules(pkg).size)
    }

    @Test fun ordinaryLookingScreensRemoveRule() {
        val s = store()
        browse(s, ordinary)
        now += 60_000
        s.teach(pkg, screens.getValue("05:12:57"))
        val rule = s.rules(pkg).single()
        val blockedOrdinary = ordinary.take(LearnedScreens.RUNAWAY_BLOCKS).map(screens::getValue)
        for (screen in blockedOrdinary.dropLast(1)) assertFalse(s.noteBlocked(pkg, rule, screen))
        assertTrue(s.noteBlocked(pkg, rule, blockedOrdinary.last()))
        assertTrue(s.rules(pkg).isEmpty())
        assertTrue(store().rules(pkg).isEmpty())
    }

    @Test fun differentReelScreensBlocked10TimesKeepRule() {
        val s = store()
        browse(s, ordinary)
        now += 60_000
        s.teach(pkg, screens.getValue("05:12:57"))
        val rule = s.rules(pkg).single()
        val differentReels = spotlight.map(screens::getValue)

        repeat(10) { assertFalse(s.noteBlocked(pkg, rule, differentReels[it % differentReels.size])) }
        assertEquals(1, s.rules(pkg).size)
    }

    @Test fun forgetDropsEverythingForThatApp() {
        val s = store()
        browse(s, ordinary)
        now += 60_000
        s.teach(pkg, screens.getValue("05:12:57"))
        s.forget(pkg)
        assertTrue(s.rules(pkg).isEmpty())
        assertTrue(store().rules(pkg).isEmpty())
    }
}
