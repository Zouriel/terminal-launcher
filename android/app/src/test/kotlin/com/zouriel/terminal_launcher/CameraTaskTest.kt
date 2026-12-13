package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar
import java.util.TimeZone

/** The image task's camera: caption burn-in geometry, zoom, flash and names. */
class CameraTaskTest {
    private val eps = 0.01f

    @Test
    fun aCaptionOnATallScreenLandsWhereItWasOnThePhoto() {
        // A 4:3 portrait photo (1920 × 2560) filling a 1080 × 2400 screen: scaled
        // to the screen's height, its sides cropped.
        val scale = CaptionBurn.scale(1920, 2560, 1080, 2400)
        assertEquals(2400f / 2560f, scale, 1e-6f)
        val bar = CaptionBurn.bar(1920, 2560, 1080, 2400, barTop = 1200f, barH = 120f, textSize = 48f)
        assertEquals(1200f / scale, bar.top, eps)
        assertEquals(120f / scale, bar.height, eps)
        assertEquals(48f / scale, bar.textSize, eps)
        // The text wraps to the part of the photo that was on screen.
        assertEquals(1080f / scale, bar.textWidth, eps)
        assertTrue(bar.textWidth < 1920f)
    }

    @Test
    fun aCaptionOnAWideScreenAccountsForTheCroppedTop() {
        // A 16:9 portrait photo (1440 × 2560) on a 1200 × 1600 screen: scaled to
        // the width, the top and bottom cropped.
        val scale = CaptionBurn.scale(1440, 2560, 1200, 1600)
        assertEquals(1200f / 1440f, scale, 1e-6f)
        val offsetY = (1600 - 2560 * scale) / 2f
        assertTrue(offsetY < 0)
        val bar = CaptionBurn.bar(1440, 2560, 1200, 1600, barTop = 0f, barH = 100f, textSize = 40f)
        assertEquals(-offsetY / scale, bar.top, eps)
        assertEquals(1440f, bar.textWidth, eps)
        // The bar's middle stays at the same place relative to the photo.
        val mid = CaptionBurn.bar(1440, 2560, 1200, 1600, barTop = 750f, barH = 100f, textSize = 40f)
        assertEquals((800f - offsetY) / scale, mid.top + mid.height / 2f, eps)
    }

    @Test
    fun theBurnedBarAlwaysStaysOnThePhoto() {
        val low = CaptionBurn.bar(1000, 1000, 1000, 1000, barTop = 990f, barH = 100f, textSize = 30f)
        assertEquals(900f, low.top, eps)
        val high = CaptionBurn.bar(1000, 1000, 1000, 1000, barTop = -50f, barH = 100f, textSize = 30f)
        assertEquals(0f, high.top, eps)
        val huge = CaptionBurn.bar(100, 100, 1000, 1000, barTop = 0f, barH = 5000f, textSize = 30f)
        assertEquals(100f, huge.height, eps)
        assertEquals(0f, huge.top, eps)
    }

    @Test
    fun theBarDragsWithinTheScreenAndRisesAboveTheKeyboardWhileTyping() {
        assertEquals(0f, CaptionBurn.clampTop(-30f, 100f, 2000f), eps)
        assertEquals(1900f, CaptionBurn.clampTop(1990f, 100f, 2000f), eps)
        assertEquals(500f, CaptionBurn.clampTop(500f, 100f, 2000f), eps)
        // No keyboard: where it is.
        assertEquals(1500f, CaptionBurn.editingTop(1500f, 100f, 2000f, 0f, 16f), eps)
        // Keyboard 800 high: just above it.
        assertEquals(2000f - 800f - 100f - 16f, CaptionBurn.editingTop(1500f, 100f, 2000f, 800f, 16f), eps)
        // Already above the keyboard: unchanged.
        assertEquals(300f, CaptionBurn.editingTop(300f, 100f, 2000f, 800f, 16f), eps)
    }

    @Test
    fun photosAreKeptAtMost2560OnTheirLongestSide() {
        assertEquals(1920 to 2560, CaptionBurn.fit(1920, 2560))
        assertEquals(2560 to 1920, CaptionBurn.fit(4000, 3000))
        assertEquals(1440 to 2560, CaptionBurn.fit(2250, 4000))
        assertEquals(640 to 480, CaptionBurn.fit(640, 480))
    }

    @Test
    fun pinchZoomStaysWithinTheCamerasRange() {
        assertEquals(2f, CameraZoom.next(1f, 2f, 1f, 8f), eps)
        assertEquals(8f, CameraZoom.next(6f, 2f, 1f, 8f), eps)
        assertEquals(1f, CameraZoom.next(1.2f, 0.5f, 1f, 8f), eps)
        assertEquals(0.6f, CameraZoom.next(1f, 0.5f, 0.6f, 10f), eps)
    }

    @Test
    fun theFlashToggleCyclesOffOnAuto() {
        assertEquals(FlashSetting.ON, FlashSetting.OFF.next())
        assertEquals(FlashSetting.AUTO, FlashSetting.ON.next())
        assertEquals(FlashSetting.OFF, FlashSetting.AUTO.next())
    }

    @Test
    fun photosAreNamedByTimeInTheLinuxHomesImagesFolder() {
        val saved = TimeZone.getDefault()
        try {
            TimeZone.setDefault(TimeZone.getTimeZone("UTC"))
            val date = Calendar.getInstance().apply { clear(); set(2026, Calendar.DECEMBER, 13, 9, 5, 7) }.time
            val name = CaptionBurn.fileName(date)
            assertEquals("photo-20261213-090507.jpg", name)
            assertEquals("/root/images/photo-20261213-090507.jpg", CaptionBurn.linuxPath(name))
        } finally {
            TimeZone.setDefault(saved)
        }
    }

    @Test
    fun theShotGoesToFlutterAsAMap() {
        val shot = CameraShot("/root/images/a.jpg", null, "what is this?")
        assertEquals(mapOf("path" to "/root/images/a.jpg", "galleryUri" to null, "caption" to "what is this?"), shot.toMap())
        assertNull(shot.toMap()["galleryUri"])
    }
}
