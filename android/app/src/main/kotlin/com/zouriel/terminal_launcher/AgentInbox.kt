package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneCommandHandler
import com.zouriel.asl.phone.PhoneError
import com.zouriel.asl.phone.PhoneReply
import com.zouriel.asl.phone.phoneFail
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** What `phone inbox "<summary>" ...` asked for. */
data class InboxRequest(val summary: String, val from: String, val need: String?, val options: List<String>, val urgent: Boolean)

/**
 * Where a message is. NEW: waits for the home agent. TURN: in the home agent's
 * turn. PLAIN: the launcher asks the owner itself (the question bubble). NOTE:
 * only its notification waits for the owner. DONE: settled ([InboxMessage.declined]
 * or [InboxMessage.answer]).
 */
enum class InboxState { NEW, TURN, PLAIN, NOTE, DONE }

/** One message another agent left for the home agent. Changed only under [AgentInbox]'s lock. */
class InboxMessage(
    val id: Int, val from: String, val summary: String, val need: String?, val options: List<String>,
    val urgent: Boolean, val at: Long,
) {
    var state = InboxState.NEW

    /** What the owner answered, before it is given back ([answer]). */
    var owner: String? = null
    var ownerAt = 0L
    var declined = false
    var answer: String? = null

    /** The owner was told: a notification or a question of it has shown. */
    var told = false

    /** A question bubble for it ran out of time: don't ring again, its notification waits. */
    var unanswered = false

    // Not saved: they belong to the run of the app.
    var claimed = false
    var queuedAt = at
    var turnAt = 0L
    var turnOver = false
    var asking = 0

    val done get() = state == InboxState.DONE

    /** The owner answered or declined. */
    val decided get() = owner != null || declined

    fun json(): JSONObject = JSONObject().put("id", id).put("from", from).put("summary", summary)
        .putOpt("need", need).put("options", JSONArray(options)).put("urgent", urgent).put("at", at)
        .put("state", state.name).putOpt("owner", owner).put("declined", declined).putOpt("answer", answer)
        .put("told", told).put("unanswered", unanswered)

    /** For `--json` and for Dart. */
    fun map(): Map<String, Any?> = linkedMapOf(
        "id" to id, "from" to from, "summary" to summary, "need" to need, "options" to options, "urgent" to urgent,
        "state" to InboxText.status(this), "answer" to answer, "at" to at,
    )

    companion object {
        fun from(j: JSONObject): InboxMessage {
            fun text(key: String) = if (j.isNull(key)) null else j.getString(key)
            val options = j.optJSONArray("options") ?: JSONArray()
            return InboxMessage(
                j.getInt("id"), j.getString("from"), j.getString("summary"), text("need"),
                List(options.length()) { options.getString(it) }, j.optBoolean("urgent"), j.optLong("at"),
            ).apply {
                state = InboxState.valueOf(j.getString("state"))
                owner = text("owner")
                declined = j.optBoolean("declined")
                answer = text("answer")
                told = j.optBoolean("told")
                unanswered = j.optBoolean("unanswered")
            }
        }
    }
}

/** Parsing and wording, Android-free. */
object InboxText {
    const val USAGE = "usage: phone inbox \"<summary>\" [--from <name>] [--need \"<question>\"] [--options \"A,B\" | --text] [--wait [seconds]] [--urgent]" +
        " | inbox list | inbox status <id> | inbox reply <id> \"<answer>\""
    const val MAX_SUMMARY = 4000
    const val MAX_NEED = 1000
    const val MAX_FROM = 40
    const val DELIVERED = "delivered"

    /** [args] after "inbox" (`--wait` is the phone script's and never gets here). */
    fun parse(args: List<String>): InboxRequest {
        var summary: String? = null
        var from = ""
        var need: String? = null
        var options = emptyList<String>()
        var text = false
        var urgent = false
        var i = 0
        fun value(flag: String) = args.getOrNull(++i)?.takeIf { it.isNotBlank() } ?: phoneFail("$flag needs a value; $USAGE")
        while (i < args.size) {
            when (val a = args[i]) {
                "--from" -> from = value(a)
                "--need" -> need = clean(value(a))
                "--options" -> {
                    options = value(a).split(',').map(::clean).filter { it.isNotEmpty() }
                    if (options.size < 2) phoneFail("--options needs at least two comma-separated choices; $USAGE")
                }
                "--text" -> text = true
                "--urgent" -> urgent = true
                else -> {
                    if (a.startsWith("--") || summary != null) phoneFail(USAGE)
                    summary = clean(a)
                }
            }
            i++
        }
        val s = summary?.takeIf { it.isNotEmpty() } ?: phoneFail(USAGE)
        if (text && options.isNotEmpty()) phoneFail("choose --options or --text; $USAGE")
        if (need == null && (text || options.isNotEmpty())) phoneFail("--options and --text go with --need \"<question>\"; $USAGE")
        if (s.length > MAX_SUMMARY || (need?.length ?: 0) > MAX_NEED) {
            phoneFail("too long: the summary can be $MAX_SUMMARY characters and the question $MAX_NEED")
        }
        return InboxRequest(s, name(from), need, options, urgent)
    }

    /** One line: what another agent wrote can't start a line of its own in the home agent's turn. */
    fun clean(text: String) = text.replace(Regex("[\\p{Cntrl}\\u2028\\u2029\\s]+"), " ").trim()

    fun name(from: String) = clean(from).filter { it !in "[]\"`$\\" }.take(MAX_FROM).trim().ifEmpty { "another agent" }

    /** `phone inbox status`: pending, the answer, or declined. */
    fun status(m: InboxMessage): String = when {
        !m.done -> "pending"
        m.declined -> "declined"
        else -> m.answer ?: DELIVERED
    }

    fun line(m: InboxMessage) = "#${m.id} ${m.from}: ${m.summary}" +
        (m.need?.let { " | needs: $it" + if (m.options.isEmpty()) "" else " (${m.options.joinToString(", ")})" } ?: "") +
        " [${status(m)}]"

    /** The summary, ended so the question can follow it (in one line, or aloud). */
    fun sentence(m: InboxMessage) = if (m.summary.last().isLetterOrDigit() || m.summary.last() in ")\"'%") "${m.summary}." else m.summary

    /** The launcher's own question for it. */
    fun ask(m: InboxMessage) = AskRequest(
        "${m.from}: ${sentence(m)}\n${m.need}", if (m.options.isEmpty()) AskKind.TEXT else AskKind.OPTIONS,
        m.options, AgentInbox.ASK_SECONDS,
    )
}

/** What the inbox needs from the phone; a fake in tests. */
interface InboxHost {
    /** Tells Dart to come for new messages; it may not be there. */
    fun poke()

    /** Posts (or updates) [m]'s notification. [answerable]: with its answers as buttons or a reply field. */
    fun notify(m: InboxMessage, answerable: Boolean)
    fun cancel(m: InboxMessage)

    /** The question bubble, until it is answered. Null: another question is open. Throws [PhoneError] when it can't show. */
    fun ask(request: AskRequest): AskTerminalResult?

    /** Takes down the question [ask] shows, if it shows one. */
    fun closeAsk()

    /** Runs [block] on a thread of its own. */
    fun background(block: () -> Unit)

    /** Keeps the CPU on a little longer and calls [AgentInbox.tick] again in [AgentInbox.TICK_MS]. */
    fun tickSoon()
    fun log(text: String)
}

/**
 * The home agent's inbox: messages other agents left with `phone inbox`, kept in
 * [file]. Dart takes the new ones into a turn of the home agent ([pending],
 * [turnStarted], [turnEnded]); the owner's answer to a question of that turn is
 * recorded here ([askEnded]), so it gets back even if the agent forgets it. When
 * the agent can't (no turn, a silent one, no reply), the launcher tells and asks
 * the owner itself ([plain]), so nobody waits for nothing.
 */
class AgentInbox(private val file: File, private val host: InboxHost, private val now: () -> Long = System::currentTimeMillis) {
    private val messages = ArrayList<InboxMessage>()
    private var next = 1
    private var ticking = false

    init {
        try {
            val j = JSONObject(file.readText())
            next = j.getInt("next")
            val list = j.getJSONArray("messages")
            for (i in 0 until list.length()) messages += InboxMessage.from(list.getJSONObject(i))
        } catch (_: Exception) { /* none yet */ }
    }

    private fun save() {
        while (messages.size > MAX_KEPT) messages.remove(messages.firstOrNull { it.done } ?: messages.first())
        try {
            file.parentFile?.mkdirs()
            val tmp = File("${file.path}.tmp")
            tmp.writeText(JSONObject().put("next", next).put("messages", JSONArray(messages.map { it.json() })).toString())
            if (!tmp.renameTo(file)) throw java.io.IOException("rename failed")
        } catch (e: Exception) {
            host.log("not saved: ${e.javaClass.simpleName}")
        }
    }

    // ------------------------------------------------------------ the command

    @Synchronized fun add(r: InboxRequest): InboxMessage {
        if (messages.count { !it.done } >= MAX_OPEN) phoneFail("the inbox is full ($MAX_OPEN messages wait for the owner); try later")
        val m = InboxMessage(next++, r.from, r.summary, r.need, r.options, r.urgent, now())
        messages += m
        // Urgent: the owner hears of it now, whatever the home agent is doing.
        if (m.urgent) tell(m)
        save()
        host.poke()
        keepTicking()
        return m
    }

    @Synchronized fun all(): List<InboxMessage> = messages.toList()
    @Synchronized fun find(id: Int): InboxMessage? = messages.firstOrNull { it.id == id }

    /** `phone inbox reply`: the home agent's answer. What it prints. */
    @Synchronized fun reply(id: Int, text: String): String {
        val m = find(id) ?: phoneFail("no inbox message $id; see: phone inbox list")
        if (m.done) return "already settled: ${InboxText.status(m)}"
        m.declined = false
        finish(m, text.trim())
        return "replied to ${m.from}"
    }

    // ------------------------------------------------------------ the home agent's turn (Dart)

    /** The messages that wait for a turn. Asking means Dart is there and has them. */
    @Synchronized fun pending(): List<InboxMessage> =
        messages.filter { it.state == InboxState.NEW }.onEach { it.claimed = true }

    /** A turn with [ids] starts: those of them it should still carry. */
    @Synchronized fun turnStarted(ids: List<Int>): List<Int> {
        val taken = messages.filter { it.id in ids && it.state == InboxState.NEW }
        for (m in taken) { m.state = InboxState.TURN; m.turnAt = now(); m.turnOver = false }
        save()
        return taken.map { it.id }
    }

    /** That turn ended, well or not (or never could start): what it left open is the launcher's. */
    @Synchronized fun turnEnded(ids: List<Int>) {
        for (m in messages.filter { it.id in ids && (it.state == InboxState.TURN || it.state == InboxState.NEW) }) {
            m.turnOver = true
            if (m.asking == 0) conclude(m)
        }
        save()
    }

    /** `phone notify` was used: in a turn, that told the owner. */
    @Synchronized fun notified() {
        val open = messages.filter { it.state == InboxState.TURN && !it.told }
        if (open.isEmpty()) return
        open.forEach { it.told = true }
        save()
    }

    // ------------------------------------------------------------ questions

    /**
     * The message a `phone ask` is about: the one it names (`--inbox`), else the
     * only open one of the turn under way (the agent forgot to name it). One
     * run over ssh is another agent's own question.
     */
    @Synchronized fun askStarted(request: AskRequest): InboxMessage? {
        val m = if (request.inbox != null) find(request.inbox)
        else if (request.ssh) null
        else messages.filter { it.state == InboxState.TURN && it.need != null && !it.decided }.singleOrNull()
            ?.takeIf { request.kind != AskKind.AUTH && (it.options.isEmpty() || request.options.isEmpty() || request.options.any(it.options::contains)) }
        m?.let { it.asking++ }
        return m
    }

    /** [result] null: the question couldn't be shown. */
    @Synchronized fun askEnded(m: InboxMessage, result: AskTerminalResult?) {
        m.asking--
        if (m.done) return
        // Closed by the phone, not the owner: as if it never showed.
        when (result?.takeIf { it != PhoneAskText.closed() }?.exitCode) {
            0 -> { m.owner = result.answer; m.ownerAt = now(); m.declined = false; m.told = true }
            3 -> { m.declined = true; m.owner = null; m.ownerAt = now(); m.told = true }
            2 -> { m.unanswered = true; m.told = true }
        }
        // In a turn, the agent has a moment to pass the answer back itself (see [tick]).
        if (m.state != InboxState.TURN || m.turnOver) {
            if (m.decided || m.state == InboxState.TURN) conclude(m)
        }
        save()
    }

    /** The owner used the notification's button or reply field. */
    @Synchronized fun answered(id: Int, text: String) {
        val m = find(id) ?: return
        if (!m.done && text.isNotBlank()) finish(m, text.trim())
    }

    // ------------------------------------------------------------ settling

    /** The agent is through with [m], or took too long. */
    private fun conclude(m: InboxMessage) {
        when {
            m.declined -> finish(m, null)
            m.owner != null -> finish(m, m.owner)
            m.need != null -> plain(m)
            else -> { tell(m); finish(m, null) }
        }
    }

    private fun tell(m: InboxMessage) {
        if (m.told) return
        m.told = true
        host.notify(m, false)
    }

    private fun finish(m: InboxMessage, answer: String?) {
        val open = m.state == InboxState.PLAIN && m.asking > 0
        m.state = InboxState.DONE
        m.answer = answer
        save()
        if (m.need != null) host.cancel(m)
        if (open) host.closeAsk()
    }

    /** Without the agent: a notification with the summary and the question bubble. */
    private fun plain(m: InboxMessage) {
        tell(m)
        if (m.unanswered) { note(m); return }
        m.state = InboxState.PLAIN
        m.asking++
        save()
        host.background {
            val giveUp = now() + BUSY_ASK_MS
            var result: AskTerminalResult? = null
            try {
                // Another question is open: this one comes after it.
                while (result == null && !m.done && now() < giveUp) {
                    result = host.ask(InboxText.ask(m))
                    if (result == null) Thread.sleep(ASK_RETRY_MS)
                }
            } catch (e: Exception) {
                host.log("question not shown: ${e.message}")
            }
            askEnded(m, result)
            synchronized(this) { if (m.state == InboxState.PLAIN) note(m) }
        }
        keepTicking()
    }

    /** The bubble couldn't show or ran out of time: the notification takes the answer, whenever it comes. */
    private fun note(m: InboxMessage) {
        m.state = InboxState.NOTE
        m.told = true
        save()
        host.notify(m, true)
    }

    // ------------------------------------------------------------ time

    /** The app started: what a stopped one left open goes on. */
    @Synchronized fun resume() {
        for (m in messages.filter { !it.done }) {
            m.queuedAt = now()
            when {
                m.decided -> conclude(m)
                m.unanswered || m.state == InboxState.NOTE -> note(m)
                m.need == null && m.told && m.state == InboxState.TURN -> finish(m, null)
                else -> m.state = InboxState.NEW
            }
        }
        save()
        if (messages.any { it.state == InboxState.NEW }) host.poke()
        keepTicking()
    }

    private fun active(m: InboxMessage) = m.state == InboxState.NEW || m.state == InboxState.TURN || m.state == InboxState.PLAIN

    private fun keepTicking() {
        if (ticking || messages.none(::active)) return
        ticking = true
        host.tickSoon()
    }

    /** Every few seconds while something is under way: nothing waits on an agent that went quiet. */
    @Synchronized fun tick() {
        ticking = false
        val t = now()
        for (m in messages.filter { it.state == InboxState.NEW || it.state == InboxState.TURN }) {
            val late = when {
                m.state == InboxState.NEW -> t - m.queuedAt >= if (m.claimed) QUEUE_MS else UNCLAIMED_MS
                m.asking > 0 -> false
                m.decided -> t - m.ownerAt >= REPLY_MS
                m.unanswered -> t - m.turnAt >= SILENT_MS
                else -> t - m.turnAt >= if (m.need == null && m.told) TOLD_MS else SILENT_MS
            }
            if (late) conclude(m)
        }
        keepTicking()
    }

    companion object {
        const val TICK_MS = 5_000L
        /** Dart never came for it. */
        const val UNCLAIMED_MS = 60_000L
        /** The home agent stayed busy with something else. */
        const val QUEUE_MS = 10 * 60_000L
        /** In a turn without a question or a notification. */
        const val SILENT_MS = 3 * 60_000L
        /** A notified FYI whose turn doesn't end. */
        const val TOLD_MS = 10 * 60_000L
        /** The owner answered; the agent has this long to pass it back. */
        const val REPLY_MS = 2 * 60_000L
        /** How long the launcher's own question stays up. */
        const val ASK_SECONDS = 600L
        const val BUSY_ASK_MS = 10 * 60_000L
        const val ASK_RETRY_MS = 3_000L
        const val MAX_OPEN = 50
        const val MAX_KEPT = 100
    }
}

/** `phone inbox`: another agent leaves a message, asks how it went; the home agent lists and answers. */
class PhoneInboxCommands(private val inbox: AgentInbox) : PhoneCommandHandler {
    override val names = setOf("inbox")

    override fun handle(args: List<String>): PhoneReply {
        fun message(): InboxMessage {
            val id = args.getOrNull(2)?.removePrefix("#")?.toIntOrNull() ?: phoneFail(InboxText.USAGE)
            return inbox.find(id) ?: phoneFail("no inbox message $id; see: phone inbox list")
        }
        return when (args.getOrNull(1)) {
            "list" -> {
                if (args.size != 2) phoneFail(InboxText.USAGE)
                PhoneReply.list(inbox.all(), "the inbox is empty", { it.map() }, { InboxText.line(it) })
            }
            "status" -> {
                if (args.size != 3) phoneFail(InboxText.USAGE)
                val m = message()
                if (m.done && m.declined) PhoneReply.exit(DECLINED, "declined")
                else PhoneReply(InboxText.status(m), m.map())
            }
            // What the script's --wait asks: the state on a line of its own, then the answer.
            "poll" -> {
                val m = message()
                PhoneReply(if (!m.done) "pending" else if (m.declined) "declined" else "answered\n${InboxText.status(m)}", m.map())
            }
            "reply" -> {
                val text = args.getOrNull(3)?.takeIf { it.isNotBlank() && args.size == 4 } ?: phoneFail(InboxText.USAGE)
                PhoneReply.done(inbox.reply(message().id, text))
            }
            else -> {
                val m = inbox.add(InboxText.parse(args.drop(1)))
                PhoneReply(m.id.toString(), m.map())
            }
        }
    }

    companion object {
        const val DECLINED = 4
    }
}

/** Passes a command on and tells [used] when it worked. */
class ObservedCommands(private val inner: PhoneCommandHandler, private val used: (String) -> Unit) : PhoneCommandHandler {
    override val names get() = inner.names
    override fun handle(args: List<String>): PhoneReply = inner.handle(args).also { if (!it.failed) used(args[0]) }
}
