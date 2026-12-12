package com.zouriel.terminal_launcher

import android.view.MotionEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.assertNull
import org.junit.Test

class TaskTouchTrackerTest {
    @Test fun `classifies tap swipe and pinch`() {
        val tracker = TaskTouchTracker()
        assertNull(tracker.on(MotionEvent.ACTION_DOWN, 100, listOf(TouchPoint(10f, 20f))))
        assertEquals("touch_tap", tracker.on(MotionEvent.ACTION_UP, 180, listOf(TouchPoint(11f, 20f)))?.type)

        tracker.on(MotionEvent.ACTION_DOWN, 200, listOf(TouchPoint(0f, 0f)))
        val swipe = tracker.on(MotionEvent.ACTION_UP, 500, listOf(TouchPoint(100f, 0f)))
        assertEquals("touch_swipe", swipe?.type)
        assertEquals(300L, swipe?.durationMs)
        assertEquals(2, swipe?.paths?.single()?.size)
        assertEquals(300L, swipe?.paths?.single()?.last()?.tMs)

        tracker.on(MotionEvent.ACTION_DOWN, 600, listOf(TouchPoint(80f, 100f)))
        tracker.on(MotionEvent.ACTION_POINTER_DOWN, 620, listOf(TouchPoint(80f, 100f), TouchPoint(120f, 100f)))
        val pinch = tracker.on(MotionEvent.ACTION_UP, 900, listOf(TouchPoint(40f, 100f), TouchPoint(160f, 100f)))
        assertEquals("touch_pinch", pinch?.type)
        assertEquals(120f, pinch?.endSpan)
    }

    @Test fun `touch tap deduplicates click and only real swipes permit scroll`() {
        val session = TaskRecorderSession("x", "x", startedAtMs = 0)
        session.onClicked(100, "app", "Send", "", "", null)
        session.onTouch(CapturedTouch("touch_tap", 150, 40, 20f, 30f), "app", "", "", "", null)
        session.onScrolled(200, "app", "", "down")
        var actions = session.finish()
        assertEquals(1, actions.size)
        assertEquals("touch_tap", actions.single().type)
        assertEquals("Send", actions.single().text)

        session.onTouch(CapturedTouch("touch_swipe", 300, 200, 0f, 0f, 100f, 0f), "app", "", "", "", null)
        session.onScrolled(350, "app", "", "down")
        actions = session.finish()
        assertTrue(actions.any { it.type == "scroll" })
    }
}
