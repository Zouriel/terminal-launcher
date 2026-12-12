package com.zouriel.terminal_launcher

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.TimeZone

class RootfsTimezoneTest {
    private lateinit var root: File

    @Before fun setUp() { root = Files.createTempDirectory("rootfs-timezone").toFile() }
    @After fun tearDown() { root.deleteRecursively() }

    @Test fun `uses the phone zoneinfo path when the rootfs has it`() {
        File(root, "usr/share/zoneinfo/Indian/Maldives").apply { parentFile!!.mkdirs(); writeText("tzif") }
        val result = RootfsTimezone.resolve(root, "Indian/Maldives", 5 * 60 * 60 * 1000)
        assertEquals("Indian/Maldives", result.zoneId)
        assertEquals("/usr/share/zoneinfo/Indian/Maldives", result.localtimeTarget)
        RootfsTimezone.sync(root, TimeZone.getTimeZone("Indian/Maldives"))
        assertTrue(Files.isSymbolicLink(File(root, "etc/localtime").toPath()))
        assertEquals("Indian/Maldives\n", File(root, "etc/timezone").readText())
    }

    @Test fun `missing phone zone falls back to inverse signed Etc GMT`() {
        File(root, "usr/share/zoneinfo/Etc/GMT-5").apply { parentFile!!.mkdirs(); writeText("tzif") }
        val result = RootfsTimezone.resolve(root, "Missing/Zone", 5 * 60 * 60 * 1000)
        assertEquals("Missing/Zone", result.zoneId)
        assertEquals("/usr/share/zoneinfo/Etc/GMT-5", result.localtimeTarget)
    }

    @Test fun `fractional missing zone leaves localtime unset but retains the id`() {
        val result = RootfsTimezone.resolve(root, "Missing/Zone", (5 * 60 + 30) * 60 * 1000)
        assertEquals("Missing/Zone", result.zoneId)
        assertNull(result.localtimeTarget)
    }
}
