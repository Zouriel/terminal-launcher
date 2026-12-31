package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail

/** What a call from an agent needs of the phone. Called with the call's lock held: nothing here may wait. */
interface CallHost {
    /** In a phone call or another app's call already. */
    fun onThePhone(): Boolean

    /** Rings and shows the incoming call. */
    fun ring(from: String)

    /** Picked up: the ringing ends, the call screen and the mic stay on. */
    fun talk(from: String)

    /** Over: everything is taken down. [missed]: nobody picked up. */
    fun over(from: String, opening: String, missed: Boolean)

    /** Tells Dart, which has the ears and the voice. */
    fun dart(event: String, text: String = "")

    /** Calls [AgentCall.ringingOver] with [id] after [ms]. */
    fun ringFor(id: Int, ms: Long)

    /** The call's screen shows something else now. */
    fun changed()
}

/**
 * The one call between an agent (`phone talk`) and the user: who calls, whether it rings or is
 * picked up, what the user said that the agent hasn't fetched yet. Dart hears and speaks.
 */
class AgentCall(private val host: CallHost) {
    enum class State { NONE, RINGING, TALKING }
    enum class End { NO_ANSWER, DECLINED, HUNG_UP, BY_AGENT, FAILED }

    /** One line on the call screen. */
    data class Line(val mine: Boolean, val text: String)

    private val lock = Object()
    private var id = 0
    var state = State.NONE; private set
    var from = ""; private set
    var ended: End? = null; private set

    /** Why it ended, or what it speaks with when not the voice server. */
    var note = ""; private set

    /** The voice is up (after picking up it can still be connecting). */
    var up = false; private set

    /** The user spoke last: the agent is thinking. */
    var agentsTurn = false; private set
    var muted = false; private set
    val lines = ArrayList<Line>()
    private var opening = ""
    private val heard = ArrayDeque<String>()

    /** Speaking right now, or just did and it isn't text yet. */
    private var userSpeaking = false

    fun start(who: String, text: String, ringMs: Long): Int = synchronized(lock) {
        if (state != State.NONE) phoneFail("the user is already in a call with $from; try again later")
        if (host.onThePhone()) phoneFail("the user is on the phone; try again later")
        id++
        state = State.RINGING
        from = who; opening = text; note = ""; ended = null; up = false; muted = false; agentsTurn = false; userSpeaking = false
        lines.clear(); heard.clear()
        host.dart("ringing", who)
        host.ring(who)
        host.ringFor(id, ringMs)
        id
    }

    fun ringingOver(call: Int) = synchronized(lock) { if (call == id && state == State.RINGING) end(End.NO_ANSWER) }

    fun answer() = synchronized(lock) {
        if (state != State.RINGING) return@synchronized
        state = State.TALKING
        host.talk(from)
        host.dart("answered")
        speak(opening)
        lock.notifyAll()
    }

    /** The red button: declined while it rings, hung up later. */
    fun hangUp() = synchronized(lock) {
        when (state) {
            State.RINGING -> end(End.DECLINED)
            State.TALKING -> end(End.HUNG_UP)
            State.NONE -> Unit
        }
    }

    fun mute(on: Boolean) = synchronized(lock) {
        if (state != State.TALKING) return@synchronized
        muted = on
        host.dart("mute", if (on) "on" else "off")
        host.changed()
    }

    private fun speak(text: String) {
        agentsTurn = false
        lines += Line(false, text)
        host.dart("say", text)
        host.changed()
    }

    enum class Said { SAID, OVER, USER_FIRST }

    /**
     * The agent's next line, unless the user has said something it doesn't know yet: that was
     * said before this line, so it can't be the answer to it ([Said.USER_FIRST], not spoken).
     */
    fun say(text: String): Said = synchronized(lock) {
        letUserFinish()
        when {
            state != State.TALKING -> Said.OVER
            heard.isNotEmpty() -> Said.USER_FIRST
            else -> { speak(text); Said.SAID }
        }
    }

    private fun letUserFinish() {
        val until = System.nanoTime() + MAX_LISTEN_MS * 1_000_000
        while (state == State.TALKING && userSpeaking && heard.isEmpty()) {
            val left = (until - System.nanoTime()) / 1_000_000
            if (left <= 0) return
            lock.wait(left)
        }
    }

    /** What the user said that the agent hasn't got yet. */
    fun takeHeard(): String = synchronized(lock) { heard.joinToString("\n").also { heard.clear() } }

    /**
     * The agent ends it, after [last] is spoken. Dart answers with [voiceEnded]. False: not
     * ended, the user said something first. Without last words it always ends.
     */
    fun endByAgent(last: String): Boolean = synchronized(lock) {
        if (last.isNotEmpty()) letUserFinish()
        if (last.isNotEmpty() && state == State.TALKING && heard.isNotEmpty()) return@synchronized false
        when (state) {
            State.RINGING -> end(End.BY_AGENT)
            State.TALKING -> {
                if (last.isEmpty()) end(End.BY_AGENT) else {
                    lines += Line(false, last)
                    agentsTurn = false
                    host.dart("end", last)
                    host.changed()
                }
            }
            State.NONE -> Unit
        }
        true
    }

    // ------------------------------------------------------------ from Dart

    fun speaking(on: Boolean) = synchronized(lock) { userSpeaking = on; lock.notifyAll() }

    fun voiceUp(with: String) = synchronized(lock) { up = true; note = with; host.changed() }

    fun userSaid(text: String) = synchronized(lock) {
        if (state != State.TALKING) return@synchronized
        heard += text
        userSpeaking = false
        agentsTurn = true
        lines += Line(true, text)
        host.changed()
        lock.notifyAll()
    }

    fun userHungUp() = synchronized(lock) { if (state == State.TALKING) end(End.HUNG_UP) }

    fun voiceEnded(why: String) = synchronized(lock) {
        if (state != State.TALKING) return@synchronized
        note = why
        end(if (why.isEmpty()) End.BY_AGENT else End.FAILED)
    }

    private fun end(how: End) {
        ended = how
        state = State.NONE
        host.dart("stopped")
        host.over(from, opening, missed = how == End.NO_ANSWER)
        host.changed()
        lock.notifyAll()
    }

    /**
     * What an agent that waits gets: `heard` and what was said, else `ringing` or `quiet` after
     * [waitMs], else how it ended.
     */
    fun poll(waitMs: Long): PhoneReply = synchronized(lock) {
        val until = System.nanoTime() + waitMs * 1_000_000
        val before = state
        while (heard.isEmpty() && state == before && state != State.NONE) {
            val left = (until - System.nanoTime()) / 1_000_000
            if (left <= 0) break
            lock.wait(left)
        }
        if (heard.isNotEmpty()) {
            val said = takeHeard()
            return PhoneReply("heard\n$said", mapOf("heard" to said))
        }
        when (state) {
            State.RINGING -> PhoneReply("ringing", mapOf("state" to "ringing"))
            State.TALKING -> PhoneReply("quiet", mapOf("state" to "talking"))
            State.NONE -> when (ended) {
                null -> phoneFail("there is no call; start one: phone talk \"<what you say first>\"")
                End.NO_ANSWER -> PhoneReply.exit(NO_ANSWER, "no answer; the user sees a missed call from $from")
                End.DECLINED -> PhoneReply.exit(DECLINED, "the user declined the call")
                End.HUNG_UP -> PhoneReply.exit(HUNG_UP, "the user hung up")
                End.BY_AGENT -> PhoneReply.exit(HUNG_UP, "the call is over")
                End.FAILED -> PhoneReply.exit(HUNG_UP, "the call ended: $note")
            }
        }
    }

    companion object {
        /** Shorter than the script waits for one answer from the bridge. */
        const val MAX_LISTEN_MS = 12_000L
        const val NO_ANSWER = 3
        const val DECLINED = 4
        const val HUNG_UP = 5
    }
}

/**
 * `phone talk`: an agent calls the user. The script waits with `poll`, asking again and again.
 */
class PhoneTalkCommands(private val call: AgentCall) : PhoneCommandHandler {
    override val names = setOf("talk")

    override fun handle(args: List<String>): PhoneReply {
        val rest = args.drop(2)
        return when (args.getOrNull(1)) {
            "start" -> start(rest)
            "say" -> {
                val text = text(rest.singleOrNull())
                when (call.say(text)) {
                    AgentCall.Said.SAID -> PhoneReply.done("said")
                    AgentCall.Said.OVER -> call.poll(0)
                    AgentCall.Said.USER_FIRST -> userFirst()
                }
            }
            "poll" -> call.poll((rest.singleOrNull()?.toLongOrNull() ?: 0).coerceIn(0, MAX_POLL_S) * 1000)
            "end" -> {
                if (rest.size > 1) phoneFail(USAGE)
                if (call.endByAgent(rest.singleOrNull()?.let(InboxText::clean).orEmpty())) PhoneReply.done("the call is ending") else userFirst()
            }
            "status" -> {
                val s = when (call.state) {
                    AgentCall.State.NONE -> "no call"
                    AgentCall.State.RINGING -> "ringing: ${call.from}"
                    AgentCall.State.TALKING -> "in a call: ${call.from}"
                }
                PhoneReply(s, mapOf("state" to call.state.name.lowercase(), "from" to call.from))
            }
            else -> phoneFail(USAGE)
        }
    }

    private fun userFirst(): PhoneReply = call.takeHeard().let { PhoneReply("first\n$it", mapOf("heard" to it, "said" to false)) }

    private fun text(raw: String?): String {
        val t = raw?.let(InboxText::clean)?.takeIf { it.isNotEmpty() } ?: phoneFail(USAGE)
        if (t.length > MAX_TEXT) phoneFail("too long to say: $MAX_TEXT characters at most; say it in parts")
        return t
    }

    private fun start(args: List<String>): PhoneReply {
        var opening: String? = null
        var from = ""
        var ring = 40L
        var i = 0
        while (i < args.size) {
            when (val a = args[i]) {
                "--caller-id", "--from" -> from = args.getOrNull(++i) ?: phoneFail(USAGE)
                "--ring" -> ring = args.getOrNull(++i)?.toLongOrNull()?.takeIf { it in 5..120 } ?: phoneFail("--ring takes 5 to 120 seconds; $USAGE")
                else -> if (a.startsWith("--") || opening != null) phoneFail(USAGE) else opening = a
            }
            i++
        }
        val words = text(opening)
        call.start(callerId(from), words, ring * 1000)
        return PhoneReply.done("calling")
    }

    /** Who is calling, for the user to see before picking up: nothing rings without it. */
    private fun callerId(raw: String): String {
        val who = InboxText.clean(raw)
        if (who.isEmpty() || who.startsWith("--") || !who.any(Char::isLetter) || who.lowercase() in NOBODY) {
            phoneFail("say who is calling: add --caller-id \"<which agent you are, and for what>\", e.g. --caller-id \"Terminal Launcher worker\"; the user sees it before answering")
        }
        if (who.length > MAX_CALLER) phoneFail("--caller-id takes $MAX_CALLER characters at most: a short name")
        return who
    }

    companion object {
        const val MAX_CALLER = 40

        /** Names that don't tell the user's agents apart. */
        private val NOBODY = setOf(
            "agent", "an agent", "your agent", "another agent", "ai", "ai agent", "assistant", "unknown", "caller", "me", "phone", "localhost",
            "worker", "claude", "claude code", "codex", "gemini", "grok",
        )
        const val MAX_POLL_S = 15L
        const val MAX_TEXT = 1500
        const val USAGE = "usage: phone talk \"<what you say first>\" --caller-id \"<which agent you are>\" [--ring <seconds>] | " +
            "talk say \"<text>\" [--no-wait] | talk listen | talk end [\"<last words>\"] | talk status"
    }
}
