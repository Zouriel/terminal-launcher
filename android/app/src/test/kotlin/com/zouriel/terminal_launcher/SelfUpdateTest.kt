package com.zouriel.terminal_launcher

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

class SelfUpdateTest {
    @Test
    fun versionsCompareByNumberNotText() {
        assertTrue(UpdateLogic.isNewer("v1.10.56", "1.10.50"))
        assertTrue(UpdateLogic.isNewer("1.10.100", "1.10.99"))
        assertTrue(UpdateLogic.isNewer("2.0.0", "1.99.99"))
        assertFalse(UpdateLogic.isNewer("1.10.56", "1.10.56+4098"))
        assertFalse(UpdateLogic.isNewer("1.10.9", "1.10.56"))
        assertEquals(0, UpdateLogic.compare("v1.10", "1.10.0"))
        assertNull(UpdateLogic.compare("rootfs-20261203", "1.10.56"))
        assertFalse(UpdateLogic.isNewer("nightly", "1.0.0"))
    }

    private val releaseJson = """
        {"tag_name":"v1.10.56","name":"1.10.56","draft":false,"prerelease":false,
         "body":"- inbox\n- more",
         "assets":[
          {"name":"terminal-launcher-1.10.56-arm64.apk","browser_download_url":"https://github.com/o/r/releases/download/v1.10.56/terminal-launcher-1.10.56-arm64.apk"},
          {"name":"terminal-launcher-1.10.56-x86_64.apk","browser_download_url":"https://github.com/o/r/releases/download/v1.10.56/terminal-launcher-1.10.56-x86_64.apk"},
          {"name":"SHA256SUMS","browser_download_url":"https://github.com/o/r/releases/download/v1.10.56/SHA256SUMS"}]}
    """.trimIndent()

    @Test
    fun parsesAPublishedRelease() {
        val r = UpdateLogic.parseRelease(releaseJson)!!
        assertEquals("1.10.56", r.version)
        assertEquals("- inbox\n- more", r.notes)
        assertEquals(3, r.assets.size)
        assertEquals("SHA256SUMS", UpdateLogic.sumsAsset(r)?.name)
    }

    @Test
    fun draftsPrereleasesAndOtherTagsAreIgnored() {
        assertNull(UpdateLogic.parseRelease(releaseJson.replace("\"draft\":false", "\"draft\":true")))
        assertNull(UpdateLogic.parseRelease(releaseJson.replace("\"prerelease\":false", "\"prerelease\":true")))
        assertNull(UpdateLogic.parseRelease(releaseJson.replace("v1.10.56\",\"name", "rootfs-20261203\",\"name")))
        assertNull(UpdateLogic.parseRelease("not json"))
    }

    @Test
    fun picksTheApkForThePreferredAbi() {
        val r = UpdateLogic.parseRelease(releaseJson)!!
        assertEquals("terminal-launcher-1.10.56-arm64.apk", UpdateLogic.pickApk(r, listOf("arm64-v8a", "armeabi-v7a"))?.name)
        assertEquals("terminal-launcher-1.10.56-x86_64.apk", UpdateLogic.pickApk(r, listOf("x86_64", "x86", "arm64-v8a"))?.name)
        // An ABI without a build is skipped for the next one.
        assertEquals("terminal-launcher-1.10.56-arm64.apk", UpdateLogic.pickApk(r, listOf("armeabi-v7a", "arm64-v8a"))?.name)
        assertNull(UpdateLogic.pickApk(r, listOf("armeabi-v7a", "x86")))
    }

    @Test
    fun readsTheHashFromSha256Sums() {
        val a = "a".repeat(64)
        val b = "B".repeat(64)
        val sums = "$a  terminal-launcher-1.10.56-arm64.apk\n$b *terminal-launcher-1.10.56-x86_64.apk\n"
        assertEquals(a, UpdateLogic.sha256For(sums, "terminal-launcher-1.10.56-arm64.apk"))
        assertEquals("b".repeat(64), UpdateLogic.sha256For(sums, "terminal-launcher-1.10.56-x86_64.apk"))
        assertNull(UpdateLogic.sha256For(sums, "terminal-launcher-1.10.55-arm64.apk"))
        assertNull(UpdateLogic.sha256For("garbage", "x"))
    }

    @Test
    fun verifiesTheDownloadAgainstItsHash() {
        val f = File.createTempFile("apk", ".apk").apply { writeText("abc"); deleteOnExit() }
        val abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        assertTrue(UpdateLogic.verified(f, abc))
        assertTrue(UpdateLogic.verified(f, abc.uppercase()))
        assertFalse(UpdateLogic.verified(f, "0".repeat(64)))
        // No SHA256SUMS in the release: nothing to check against.
        assertTrue(UpdateLogic.verified(f, null))
    }

    @Test
    fun notifiesOncePerNewerVersion() {
        assertTrue(UpdateLogic.shouldNotify("1.10.56", "1.10.50", null))
        assertFalse(UpdateLogic.shouldNotify("1.10.56", "1.10.50", "1.10.56"))
        assertTrue(UpdateLogic.shouldNotify("1.10.57", "1.10.50", "1.10.56"))
        assertFalse(UpdateLogic.shouldNotify("1.10.56", "1.10.56", null))
    }

    @Test
    fun dailyAlarmStartsADayAfterTheLastCheck() {
        val day = 86_400_000L
        // Never checked: in a minute.
        assertEquals(10 * day + 60_000L, UpdateLogic.firstAlarmAt(10 * day, 0L, day))
        assertEquals(5 * day, UpdateLogic.firstAlarmAt(4 * day + 10, 4 * day, day))
    }
}
