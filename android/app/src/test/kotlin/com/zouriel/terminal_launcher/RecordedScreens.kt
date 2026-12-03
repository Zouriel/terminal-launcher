package com.zouriel.terminal_launcher

/** Screens recorded with `reels <app> record` (test resources), as node lists by time. */
object RecordedScreens {
    fun load(resource: String): List<Pair<String, List<SnapNode>>> {
        val text = javaClass.classLoader!!.getResource(resource)!!.readText()
        val out = mutableListOf<Pair<String, MutableList<SnapNode>>>()
        val line = Regex("""^\s*\S+(?: id=(\S*))?(?: text="([^"]*)")?(?: desc="([^"]*)")?(?: \{([^}]*)\})? \[(-?\d+),(-?\d+) (-?\d+),(-?\d+)]$""")
        for (raw in text.lines()) {
            val header = Regex("""===== screen at (\S+)""").find(raw)
            if (header != null) {
                out += header.groupValues[1] to mutableListOf()
                continue
            }
            val m = line.find(raw) ?: continue
            val (id, t, d, flags, l, top, r, b) = m.destructured
            out.last().second += SnapNode(
                id.ifEmpty { null }, t.ifEmpty { null }, d.ifEmpty { null },
                !flags.split(',').contains("hidden"),
                l.toInt(), top.toInt(), r.toInt(), b.toInt(),
            )
        }
        return out
    }
}
