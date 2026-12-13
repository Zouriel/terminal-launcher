package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail

/** Agent-facing permission control.  Keeping names identical to `permissions`
 * means a failure can tell the agent one deterministic recovery command. */
interface PhonePermissionHost {
    fun knownPermissions(): List<String>
    fun granted(name: String): Boolean
    /** Opens Android's prompt/settings page and waits at most two minutes. */
    fun request(name: String, timeoutMs: Long = 120_000L): Boolean
}

class PhonePermissionCommands(private val host: PhonePermissionHost) : PhoneCommandHandler {
    override val names = setOf("permission")

    override fun handle(args: List<String>): PhoneReply {
        val action = args.getOrNull(1) ?: phoneFail(USAGE)
        return when (action) {
            "status" -> {
                val requested = args.drop(2).joinToString(" ").trim()
                val names = if (requested.isBlank()) host.knownPermissions() else listOf(canonical(requested))
                names.forEach(::requireKnown)
                val text = names.joinToString("\n") { "$it: ${if (host.granted(it)) "granted" else "missing"}" }
                PhoneReply.done(text, mapOf("permissions" to names.associateWith(host::granted)))
            }
            "request" -> {
                val name = canonical(args.drop(2).joinToString(" "))
                requireKnown(name)
                val granted = host.granted(name) || host.request(name)
                PhoneReply.done("$name: ${if (granted) "granted" else "denied"}", mapOf("permission" to name, "granted" to granted))
            }
            else -> phoneFail(USAGE)
        }
    }

    private fun canonical(raw: String) = when (raw.trim().lowercase()) {
        "call log", "calllog" -> "callLog"
        else -> raw.trim()
    }
    private fun requireKnown(name: String) {
        if (name !in host.knownPermissions()) phoneFail("unknown permission '$name'; $USAGE")
    }
    companion object { const val USAGE = "usage: phone permission request <name> | permission status [name]" }
}
