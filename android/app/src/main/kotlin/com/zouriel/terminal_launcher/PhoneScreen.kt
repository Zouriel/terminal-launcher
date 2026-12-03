package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.PhoneReply

/** `phone screen` text and matching: pure (no Android types), so it is unit-tested. */
object ScreenText {
    /** Nodes worth listing: on screen, and with words or something to press or type into. */
    fun useful(nodes: List<SnapNode>) = nodes.filter {
        it.visible && (!it.text.isNullOrBlank() || !it.desc.isNullOrBlank() || it.clickable || it.editable)
    }

    fun listing(pkg: String, nodes: List<SnapNode>): PhoneReply {
        val list = useful(nodes)
        val lines = list.map { n ->
            val flags = listOfNotNull("tap".takeIf { n.clickable }, "edit".takeIf { n.editable }).joinToString(",")
            val words = listOfNotNull(
                n.text?.takeIf { it.isNotBlank() }?.let { "\"${it.replace('\n', ' ')}\"" },
                n.desc?.takeIf { it.isNotBlank() }?.let { "(${it.replace('\n', ' ')})" },
                n.id?.let { "#$it" },
            ).joinToString(" ")
            "${"[$flags]".padEnd(10)} ${(n.left + n.right) / 2},${(n.top + n.bottom) / 2}  $words".trimEnd()
        }
        return PhoneReply(
            (listOf("app: $pkg") + lines).joinToString("\n"),
            mapOf(
                "package" to pkg,
                "nodes" to list.map {
                    mapOf(
                        "text" to it.text, "description" to it.desc, "id" to it.id,
                        "left" to it.left, "top" to it.top, "right" to it.right, "bottom" to it.bottom,
                        "clickable" to it.clickable, "editable" to it.editable,
                    )
                },
            ),
        )
    }

    /**
     * Which of [labels] (text, description) match [wanted], best first: exact,
     * then ignoring case, then containing it.
     */
    fun matches(wanted: String, labels: List<Pair<String?, String?>>): List<Int> {
        if (wanted.isEmpty()) return emptyList()
        fun tier(label: Pair<String?, String?>): Int {
            val words = listOfNotNull(label.first, label.second)
            return when {
                words.any { it == wanted } -> 0
                words.any { it.trim().equals(wanted.trim(), ignoreCase = true) } -> 1
                words.any { it.contains(wanted, ignoreCase = true) } -> 2
                else -> 3
            }
        }
        return labels.indices.map { it to tier(labels[it]) }.filter { it.second < 3 }
            .sortedBy { it.second }.map { it.first }
    }

    /** [start] if it can be pressed, else its nearest ancestor that can. */
    fun <T : Any> clickTarget(start: T, parent: (T) -> T?, clickable: (T) -> Boolean): T? {
        var current: T? = start
        var hops = 0
        while (current != null && hops < 12) {
            if (clickable(current)) return current
            current = parent(current)
            hops++
        }
        return null
    }
}
