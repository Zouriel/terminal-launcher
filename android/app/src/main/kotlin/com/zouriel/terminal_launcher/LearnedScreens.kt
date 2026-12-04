package com.zouriel.terminal_launcher

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * What teach mode knows, per app, kept in one JSON file on the phone:
 *  - rules: groups of taught examples and the markers learned from them;
 *  - allowed: screens the user said must never be blocked;
 *  - samples: recent ordinary screens (what not to block).
 * Only feature names are stored (view ids, labels), never screenshots.
 */
class LearnedScreens(private val file: File, private val clock: () -> Long = System::currentTimeMillis) {
    class Rule(val examples: MutableList<Set<String>>, var markers: List<String>)
    private class Sample(val at: Long, val features: Set<String>)
    private class App(
        val rules: MutableList<Rule> = mutableListOf(),
        val allowed: MutableList<Set<String>> = mutableListOf(),
        val samples: ArrayDeque<Sample> = ArrayDeque(),
    )

    private val apps = LinkedHashMap<String, App>()

    init {
        load()
    }

    @Synchronized fun rules(pkg: String): List<List<String>> = apps[pkg]?.rules?.map { it.markers }.orEmpty()

    /** The markers of the first rule this screen matches, or null. */
    @Synchronized fun blocking(pkg: String, screen: Set<String>): List<String>? =
        apps[pkg]?.rules?.firstOrNull { ScreenLearner.matches(it.markers, screen) }?.markers

    /** An ordinary screen (one not blocked): remembered as something not to block. */
    @Synchronized fun sample(pkg: String, screen: Set<String>) {
        if (screen.isEmpty()) return
        val app = apps.getOrPut(pkg) { App() }
        if (app.samples.lastOrNull()?.features == screen) return
        app.samples.addLast(Sample(clock(), screen))
        while (app.samples.size > MAX_SAMPLES) app.samples.removeFirst()
        dirty = true
    }

    sealed class Result {
        data class Learned(val markers: List<String>, val newRule: Boolean) : Result()
        data object CannotTell : Result()
        /** Too few ordinary screens seen yet to know what not to block. */
        data class NeedMoreUse(val seen: Int) : Result()
        data class Allowed(val removedRules: Int) : Result()
    }

    /**
     * "Block this screen". Ordinary samples from the last [RECENT_MS] and
     * those very like this screen are left out: they are most likely the
     * same reels, watched before teaching.
     */
    @Synchronized fun teach(pkg: String, screen: Set<String>): Result {
        val app = apps.getOrPut(pkg) { App() }
        val normals = normalsFor(app, screen)
        // Without enough ordinary screens a rule can't know what not to
        // match, and may match the whole app: the app must have been used
        // (MIN_ORDINARY screens, not just now) and some of them must differ
        // from this one.
        val seen = normalsFor(app, null).size
        if (seen < MIN_ORDINARY || normals.size < MIN_DIFFERENT) return Result.NeedMoreUse(seen)
        // Join an existing rule if the examples still share markers.
        for (rule in app.rules) {
            val merged = ScreenLearner.learn(rule.examples + listOf(screen), normals, forbidden = app.allowed)
            if (merged != null) {
                rule.examples += screen
                while (rule.examples.size > MAX_EXAMPLES) rule.examples.removeAt(0)
                rule.markers = merged
                save()
                return Result.Learned(merged, newRule = false)
            }
        }
        val markers = ScreenLearner.learn(listOf(screen), normals, forbidden = app.allowed) ?: return Result.CannotTell
        app.rules += Rule(mutableListOf(screen), markers)
        while (app.rules.size > MAX_RULES) app.rules.removeAt(0)
        save()
        return Result.Learned(markers, newRule = true)
    }

    /** "Allow this screen": never block it; rules that matched it are relearned or dropped. */
    @Synchronized fun allow(pkg: String, screen: Set<String>): Result {
        val app = apps.getOrPut(pkg) { App() }
        app.allowed += screen
        while (app.allowed.size > MAX_ALLOWED) app.allowed.removeAt(0)
        var removed = 0
        val it = app.rules.iterator()
        while (it.hasNext()) {
            val rule = it.next()
            if (!ScreenLearner.matches(rule.markers, screen)) continue
            val relearned = ScreenLearner.learn(rule.examples, normalsFor(app, null), forbidden = app.allowed)
            if (relearned == null) {
                it.remove()
                removed++
            } else {
                rule.markers = relearned
            }
        }
        save()
        return Result.Allowed(removed)
    }

    private data class BlockStreak(val count: Int)
    private val streaks = HashMap<String, BlockStreak>()

    /**
     * A learned rule just closed a screen. A block counts toward the runaway
     * streak only when it resembles an older ordinary sample.
     */
    @Synchronized fun noteBlocked(pkg: String, markers: List<String>, screen: Set<String>): Boolean {
        val looksOrdinary = apps[pkg]?.let { app ->
            normalsFor(app, null).any { ScreenLearner.similarity(it, screen) >= SAME_KIND }
        } == true
        val streak = (streaks[pkg]?.count ?: 0) + if (looksOrdinary) 1 else 0
        if (streak < RUNAWAY_BLOCKS) {
            streaks[pkg] = BlockStreak(streak)
            return false
        }
        streaks.remove(pkg)
        removeRule(pkg, markers)
        return true
    }

    /** An ordinary screen showed: the app is usable, the streak restarts. */
    @Synchronized fun noteOrdinary(pkg: String) {
        streaks.remove(pkg)
    }

    /** Drops the rule with these markers (it was blocking too much). */
    @Synchronized fun removeRule(pkg: String, markers: List<String>): Boolean {
        val removed = apps[pkg]?.rules?.removeAll { it.markers == markers } == true
        if (removed) save()
        return removed
    }

    @Synchronized fun forget(pkg: String) {
        apps.remove(pkg)
        save()
    }

    private fun normalsFor(app: App, screen: Set<String>?): List<Set<String>> {
        val now = clock()
        return app.samples
            .filter { now - it.at > RECENT_MS }
            .map { it.features }
            .filter { screen == null || ScreenLearner.similarity(it, screen) < SAME_KIND }
    }

    private var dirty = false

    /** Samples are saved now and then (not on every screen). */
    @Synchronized fun saveIfDirty() {
        if (dirty) save()
    }

    @Synchronized fun save() {
        dirty = false
        val root = JSONObject()
        for ((pkg, app) in apps) {
            root.put(
                pkg,
                JSONObject()
                    .put("rules", JSONArray(app.rules.map { r -> JSONObject().put("markers", JSONArray(r.markers)).put("examples", sets(r.examples)) }))
                    .put("allowed", sets(app.allowed))
                    .put("samples", JSONArray(app.samples.map { s -> JSONObject().put("at", s.at).put("f", JSONArray(s.features.toList())) })),
            )
        }
        try {
            file.parentFile?.mkdirs()
            val tmp = File(file.path + ".tmp")
            tmp.writeText(root.toString())
            tmp.renameTo(file)
        } catch (_: Throwable) {
        }
    }

    private fun load() {
        try {
            if (!file.isFile) return
            val root = JSONObject(file.readText())
            for (pkg in root.keys()) {
                val o = root.getJSONObject(pkg)
                val app = App()
                o.optJSONArray("rules")?.let { arr ->
                    for (i in 0 until arr.length()) {
                        val r = arr.getJSONObject(i)
                        app.rules += Rule(readSets(r.optJSONArray("examples")).toMutableList(), strings(r.optJSONArray("markers")))
                    }
                }
                app.allowed += readSets(o.optJSONArray("allowed"))
                o.optJSONArray("samples")?.let { arr ->
                    for (i in 0 until arr.length()) {
                        val s = arr.getJSONObject(i)
                        app.samples.addLast(Sample(s.optLong("at"), strings(s.optJSONArray("f")).toSet()))
                    }
                }
                apps[pkg] = app
            }
        } catch (_: Throwable) {
            apps.clear()
        }
    }

    private fun sets(list: List<Set<String>>) = JSONArray(list.map { JSONArray(it.toList()) })
    private fun readSets(arr: JSONArray?): List<Set<String>> =
        if (arr == null) emptyList() else (0 until arr.length()).map { strings(arr.getJSONArray(it)).toSet() }
    private fun strings(arr: JSONArray?): List<String> =
        if (arr == null) emptyList() else (0 until arr.length()).map { arr.getString(it) }

    companion object {
        const val MAX_SAMPLES = 60
        const val MIN_ORDINARY = 6
        const val MIN_DIFFERENT = 3
        const val RUNAWAY_BLOCKS = 4
        const val MAX_EXAMPLES = 6
        const val MAX_RULES = 8
        const val MAX_ALLOWED = 20
        const val RECENT_MS = 20_000L
        const val SAME_KIND = 0.8
    }
}
