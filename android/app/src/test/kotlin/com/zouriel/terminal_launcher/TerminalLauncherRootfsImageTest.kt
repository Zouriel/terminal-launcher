package com.zouriel.terminal_launcher

import com.zouriel.asl.core.RootfsExtractor
import java.io.File
import java.nio.file.Files
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume
import org.junit.Before
import org.junit.Test

/** Application image contract; generic extraction safety lives in asl_core. */
class TerminalLauncherRootfsImageTest {
    private lateinit var dir: File
    @Before fun setUp() { dir = Files.createTempDirectory("terminal-launcher-rootfs").toFile() }
    @After fun tearDown() { dir.deleteRecursively() }

    /** The real image (set TL_ROOTFS_ARCHIVE): unpacks, with links and modes intact. */
    @Test fun unpacksTheRealArchImage() {
        val archive = System.getenv("TL_ROOTFS_ARCHIVE")?.let(::File)
        Assume.assumeTrue("TL_ROOTFS_ARCHIVE not set", archive?.isFile == true)
        val staging = File(dir, "staging")
        RootfsExtractor().extract(archive!!, staging)
        assertTrue(File(staging, "usr/bin/fish").canExecute())
        assertTrue(File(staging, "usr/bin/pacman").canExecute())
        assertTrue(File(staging, "usr/local/libexec/tl-login").canExecute())
        assertTrue(Files.isSymbolicLink(File(staging, "bin").toPath()))
        assertEquals("usr/bin", Files.readSymbolicLink(File(staging, "bin").toPath()).toString())
        assertEquals(File(staging, "usr/bin/fish").length(), File(staging, "usr/bin/fish_indent").length())
        assertTrue(File(staging, "etc/pacman.conf").readText().contains("DisableSandboxFilesystem"))
        assertFalse(File(staging, "etc/pacman.d/gnupg").exists())
        listOf(
            "archlinux.gpg", "archlinux-trusted", "archlinux-revoked",
            "archlinuxarm.gpg", "archlinuxarm-trusted", "archlinuxarm-revoked",
        ).forEach { keyring ->
            assertTrue(File(staging, "usr/share/pacman/keyrings/$keyring").isFile)
        }
        assertTrue(File(staging, "usr/share").canWrite())
    }
}
