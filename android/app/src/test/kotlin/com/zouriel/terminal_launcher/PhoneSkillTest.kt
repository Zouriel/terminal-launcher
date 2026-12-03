package com.zouriel.terminal_launcher

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Claude Code and Codex in Arch find the phone through this skill. */
class PhoneSkillTest {
    private val overlay = File("src/main/assets/rootfs-overlay")

    @Test fun theSkillShipsWithFrontMatterTheAgentsRead() {
        val skill = File(overlay, "usr/share/terminal-launcher/skills/phone/SKILL.md").readText()
        val front = skill.substringAfter("---\n").substringBefore("\n---")
        assertTrue(skill.startsWith("---\n"))
        assertTrue(front, Regex("(?m)^name: phone$").containsMatchIn(front))
        val description = Regex("(?m)^description: (.+)$").find(front)?.groupValues?.get(1).orEmpty()
        // Specific enough to be picked for phone requests.
        for (word in listOf("notifications", "SMS", "Bluetooth", "location", "phone help".substringBefore(" "))) {
            assertTrue(word, description.contains(word))
        }
        assertTrue(skill.contains("phone help"))
    }

    @Test fun everyTabLinksTheSkillForClaudeAndCodex() {
        val login = File(overlay, "usr/local/libexec/tl-login").readText()
        assertTrue(login.contains("\$HOME/.claude/skills"))
        assertTrue(login.contains("\$HOME/.codex/skills"))
        assertTrue(login.contains("ln -sfn /usr/share/terminal-launcher/skills/phone"))
    }
}
