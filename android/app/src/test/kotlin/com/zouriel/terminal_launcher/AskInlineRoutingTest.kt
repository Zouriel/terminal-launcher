package com.zouriel.terminal_launcher

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AskInlineRoutingTest {
    private fun ask(kind: AskKind = AskKind.TEXT, options: List<String> = emptyList(), image: String? = null, images: List<String> = emptyList(), dismissAuth: Boolean = false) =
        AskRequest("Which one?", kind, options, 600, image, dismissAuth, images)

    @Test fun homeInFrontWithFlutterListeningIsInline() {
        assertEquals(AskSurface.INLINE, AskSurfaceRules.route(homeInFront = true, flutterListening = true))
    }

    @Test fun anotherAppInFrontIsThePill() {
        assertEquals(AskSurface.PILL, AskSurfaceRules.route(homeInFront = false, flutterListening = true))
    }

    @Test fun homeWithoutFlutterListeningIsThePill() {
        assertEquals(AskSurface.PILL, AskSurfaceRules.route(homeInFront = true, flutterListening = false))
    }

    @Test fun leavingHomeMovesToThePillAndReturningMovesBack() {
        val t = AskSurfaceTracker()
        assertEquals(AskSurface.INLINE, t.start(homeInFront = true, flutterListening = true))
        assertTrue(t.leavingHome(homeInFront = false, flutterListening = true))
        assertEquals(AskSurface.PILL, t.update(homeInFront = false, flutterListening = true))
        assertEquals(AskSurface.PILL, t.current)
        assertFalse(t.leavingHome(homeInFront = true, flutterListening = true))
        assertEquals(AskSurface.INLINE, t.update(homeInFront = true, flutterListening = true))
        assertEquals(AskSurface.INLINE, t.current)
    }

    @Test fun startingOverAnotherAppIsThePillThenHomeTakesIt() {
        val t = AskSurfaceTracker()
        assertEquals(AskSurface.PILL, t.start(homeInFront = false, flutterListening = true))
        assertNull(t.update(homeInFront = false, flutterListening = true))
        assertEquals(AskSurface.INLINE, t.update(homeInFront = true, flutterListening = true))
    }

    @Test fun noChangeIsNull() {
        val t = AskSurfaceTracker()
        t.start(homeInFront = true, flutterListening = true)
        assertNull(t.update(homeInFront = true, flutterListening = true))
        assertEquals(AskSurface.INLINE, t.current)
    }

    @Test fun flutterStoppingListeningMovesToThePill() {
        val t = AskSurfaceTracker()
        t.start(homeInFront = true, flutterListening = true)
        assertTrue(t.leavingHome(homeInFront = true, flutterListening = false))
        assertEquals(AskSurface.PILL, t.update(homeInFront = true, flutterListening = false))
        assertEquals(AskSurface.INLINE, t.update(homeInFront = true, flutterListening = true))
    }

    @Test fun browsingPhotosKeepsTheQuestionWhereItIs() {
        val t = AskSurfaceTracker()
        t.start(homeInFront = true, flutterListening = true)
        assertFalse(t.leavingHome(homeInFront = false, flutterListening = true, browsing = true))
        assertNull(t.update(homeInFront = false, flutterListening = true, browsing = true))
        assertEquals(AskSurface.INLINE, t.current)
        // The picker closed without a pick and another app is in front: now the pill.
        assertEquals(AskSurface.PILL, t.update(homeInFront = false, flutterListening = true, browsing = false))
    }

    @Test fun endedQuestionNeverMoves() {
        val t = AskSurfaceTracker()
        t.start(homeInFront = true, flutterListening = true)
        t.end()
        assertNull(t.current)
        assertNull(t.update(homeInFront = false, flutterListening = true))
        assertFalse(t.leavingHome(homeInFront = false, flutterListening = true))
    }

    @Test fun exactlyOneSurfaceThroughManyTransitions() {
        val t = AskSurfaceTracker()
        t.start(homeInFront = false, flutterListening = true)
        val states = listOf(true, false, false, true, true, false, true)
        for (home in states) {
            t.update(homeInFront = home, flutterListening = true)
            assertEquals(if (home) AskSurface.INLINE else AskSurface.PILL, t.current)
        }
    }

    @Test fun homeTracksResumedScreens() {
        AskHome.listener = null
        var changes = 0
        AskHome.listener = { changes++ }
        try {
            assertFalse(AskHome.inFront)
            AskHome.resumed(1)
            assertTrue(AskHome.inFront)
            AskHome.resumed(2) // a rebuilt screen resumes before the old one pauses
            AskHome.paused(1)
            assertTrue(AskHome.inFront)
            AskHome.paused(2)
            assertFalse(AskHome.inFront)
            AskHome.paused(2) // twice: no change
            assertEquals(4, changes)
        } finally {
            AskHome.listener = null
        }
    }

    @Test fun showEventCarriesTheQuestionAndItsAnswerUi() {
        val event = AskInlineEvents.show(1234567890123456789L, ask(AskKind.OPTIONS, listOf("Red", "Blue")))
        assertTrue(event.startsWith(AskInlineEvents.SHOW))
        val json = JSONObject(event.removePrefix(AskInlineEvents.SHOW))
        assertEquals("1234567890123456789", json.getString("token"))
        assertEquals("Which one?", json.getString("question"))
        assertEquals("options", json.getString("kind"))
        assertEquals(listOf("Red", "Blue"), (0 until json.getJSONArray("options").length()).map { json.getJSONArray("options").getString(it) })
        assertEquals(0, json.getInt("images"))
    }

    @Test fun showEventForPictures() {
        val one = JSONObject(AskInlineEvents.show(1, ask(image = "/tmp/a.jpg")).removePrefix(AskInlineEvents.SHOW))
        assertEquals(1, one.getInt("images"))
        assertTrue(one.getBoolean("confirm"))
        val many = JSONObject(AskInlineEvents.show(1, ask(images = listOf("/a.jpg", "/b.jpg"))).removePrefix(AskInlineEvents.SHOW))
        assertEquals(2, many.getInt("images"))
        assertFalse(many.getBoolean("confirm"))
        val auth = JSONObject(AskInlineEvents.show(1, ask(AskKind.AUTH, image = "/a.jpg")).removePrefix(AskInlineEvents.SHOW))
        assertEquals("auth", auth.getString("kind"))
        assertEquals(0, auth.getInt("images"))
    }

    @Test fun endEventNamesTheToken() {
        assertEquals("phoneAskEnd:42", AskInlineEvents.end(42))
    }

    @Test fun inlineAnswersMatchThePillsResults() {
        assertEquals(PhoneAskText.result("Blue"), AskInlineEvents.result(ask(AskKind.OPTIONS, listOf("Red", "Blue")), "answer", "Blue", null))
        assertEquals(AskTerminalResult("two lines", 0, ""), AskInlineEvents.result(ask(), "answer", "two\nlines", null))
        assertEquals(PhoneAskText.result("done"), AskInlineEvents.result(ask(AskKind.AUTH), "answer", "done", null))
        assertEquals(PhoneAskText.result("/b.jpg"), AskInlineEvents.result(ask(images = listOf("/a.jpg", "/b.jpg")), "image", null, 1))
        assertEquals(PhoneAskText.result("yes"), AskInlineEvents.result(ask(image = "/a.jpg"), "answer", "yes", null))
        assertEquals(PhoneAskText.result("no: the red one"), AskInlineEvents.result(ask(image = "/a.jpg"), "answer", "no: the red one", null))
        assertNull(AskInlineEvents.result(ask(images = listOf("/a.jpg")), "image", null, 5))
        assertNull(AskInlineEvents.result(ask(), "answer", null, null))
        assertNull(AskInlineEvents.result(ask(), "touch", null, null))
    }

    @Test fun dismissMatchesThePillsCross() {
        assertEquals(PhoneAskText.dismissed(), AskInlineEvents.result(ask(), "dismiss", null, null))
        assertEquals(PhoneAskText.result("done"), AskInlineEvents.result(ask(AskKind.AUTH), "dismiss", null, null))
        assertEquals(PhoneAskText.dismissed(), AskInlineEvents.result(ask(AskKind.AUTH, dismissAuth = true), "dismiss", null, null))
    }
}
