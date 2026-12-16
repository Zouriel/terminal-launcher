package com.zouriel.terminal_launcher

import android.os.Handler
import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

/**
 * `phone voice off|status`: the agent turns the launcher's voice mode off (before a phone
 * call, say) or asks whether it is on. Voice mode lives in Dart, which answers ([dart]: the
 * action -> its reply, or null when Dart can't be reached); [activeFallback] is what the
 * bridge last heard from Dart about voice (`phoneVoiceState`) for when it can't answer.
 */
class PhoneVoiceCommands(
    private val dart: (String) -> String?,
    private val activeFallback: () -> Boolean = { false },
) : PhoneCommandHandler {
    override val names = setOf("voice")

    override fun handle(args: List<String>): PhoneReply {
        val action = args.getOrNull(1)
        if (args.size != 2 || action !in ACTIONS) return PhoneReply.fail(USAGE)
        val reply = dart(action!!)?.trim()?.takeIf { it.isNotEmpty() }
        if (reply != null) {
            if (reply.startsWith("error: ")) return PhoneReply.fail(reply.removePrefix("error: "))
            return PhoneReply(reply, mapOf("voice" to if (reply == "on") "on" else "off", "message" to reply))
        }
        // Dart didn't answer (the launcher's UI isn't up): what it last said about voice.
        val on = activeFallback()
        return when {
            !on && action == "status" -> PhoneReply("off", mapOf("voice" to "off", "message" to "off"))
            !on -> PhoneReply(OFF_ALREADY, mapOf("voice" to "off", "message" to OFF_ALREADY))
            action == "status" -> PhoneReply("on", mapOf("voice" to "on", "message" to "on"))
            else -> PhoneReply.fail("couldn't reach the launcher to turn voice off; try again")
        }
    }

    companion object {
        val ACTIONS = setOf("off", "status")
        const val USAGE = "usage: phone voice off|status"
        const val OFF_ALREADY = "voice is off"

        /**
         * [dart] for the app: asks Dart (`phoneVoice` on [channel], on the main thread) and
         * waits up to [timeoutMs] (turning off a voice server waits for its ssh to end).
         */
        fun viaChannel(channel: MethodChannel, main: Handler, timeoutMs: Long = 20_000): (String) -> String? = { action ->
            val future = CompletableFuture<String?>()
            main.post {
                try {
                    channel.invokeMethod("phoneVoice", mapOf("action" to action), object : MethodChannel.Result {
                        override fun success(result: Any?) { future.complete(result as? String) }
                        override fun error(code: String, message: String?, details: Any?) { future.complete(null) }
                        override fun notImplemented() { future.complete(null) }
                    })
                } catch (_: Throwable) {
                    future.complete(null)
                }
            }
            try { future.get(timeoutMs, TimeUnit.MILLISECONDS) } catch (_: Exception) { null }
        }
    }
}
