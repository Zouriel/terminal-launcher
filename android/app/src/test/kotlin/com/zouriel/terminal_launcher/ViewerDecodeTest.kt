package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The over-app viewer's decode size: never a bitmap the canvas refuses. */
class ViewerDecodeTest {
    private val screenLongest = 2400 // a 1080x2400 phone

    private fun decodedBytes(w: Int, h: Int, sample: Int): Long =
        ((w + sample - 1L) / sample) * ((h + sample - 1L) / sample) * 4

    private fun assertFits(w: Int, h: Int, sample: Int) {
        assertTrue("power of two", sample > 0 && sample and (sample - 1) == 0)
        val longest = maxOf((w + sample - 1L) / sample, (h + sample - 1L) / sample)
        assertTrue("longest $longest", longest <= 2 * screenLongest)
        assertTrue("bytes", decodedBytes(w, h, sample) <= ViewerDecode.MAX_BYTES)
    }

    @Test fun fiftyMegapixelPhotoIsShrunk() {
        val sample = ViewerDecode.sampleSize(8000, 6000, screenLongest)
        assertEquals(2, sample) // 4000x3000, about 46 MiB
        assertFits(8000, 6000, sample)
        assertTrue(ViewerDecode.drawable(decodedBytes(8000, 6000, sample)))
        // The old loop decoded this one whole: 192 MB.
        assertFalse(ViewerDecode.drawable(decodedBytes(8000, 6000, 1)))
    }

    @Test fun bigButNarrowPhotosAreCappedByMemoryToo() {
        // 4800x4800 is inside the side limit but 88 MiB decoded.
        val sample = ViewerDecode.sampleSize(4800, 4800, screenLongest)
        assertEquals(2, sample)
        assertFits(4800, 4800, sample)
    }

    @Test fun smallImagesAreDecodedWhole() {
        assertEquals(1, ViewerDecode.sampleSize(640, 480, screenLongest))
        assertEquals(1, ViewerDecode.sampleSize(1080, 2400, screenLongest))
        assertEquals(1, ViewerDecode.sampleSize(4000, 3000, screenLongest))
        assertEquals(1, ViewerDecode.sampleSize(1, 1, screenLongest))
    }

    @Test fun hugePanoramasAreShrunkBySide() {
        for ((w, h) in listOf(30000 to 2000, 2000 to 30000, 100000 to 500, 60000 to 60000)) {
            assertFits(w, h, ViewerDecode.sampleSize(w, h, screenLongest))
        }
        assertEquals(8, ViewerDecode.sampleSize(30000, 2000, screenLongest))
    }

    @Test fun oddInputsDoNotLoop() {
        assertEquals(1, ViewerDecode.sampleSize(0, 0, screenLongest))
        assertEquals(1, ViewerDecode.sampleSize(-1, 5, screenLongest))
        assertFits(Int.MAX_VALUE, Int.MAX_VALUE, ViewerDecode.sampleSize(Int.MAX_VALUE, Int.MAX_VALUE, screenLongest))
        assertTrue(ViewerDecode.sampleSize(5000, 5000, 0) >= 1)
    }

    @Test fun drawGuard() {
        assertFalse(ViewerDecode.drawable(0))
        assertTrue(ViewerDecode.drawable(ViewerDecode.MAX_BYTES))
        assertFalse(ViewerDecode.drawable(ViewerDecode.MAX_BYTES + 1))
    }
}
