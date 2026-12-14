package com.zouriel.terminal_launcher

import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.LauncherApps
import android.content.pm.PackageManager
import android.content.pm.ResolveInfo
import android.os.Build
import android.os.Process

/**
 * Builds the list of launchable apps shown in the home bar app search.
 *
 * Queries:
 * 1. Standard ACTION_MAIN + CATEGORY_LAUNCHER activities.
 * 2. LauncherApps.getActivityList for the current user (what the system launcher shows).
 * 3. ACTION_MAIN + CATEGORY_INFO activities.
 * 4. Any remaining installed packages for which PackageManager.getLaunchIntentForPackage(pkg)
 *    returns a launch intent (e.g. OEM apps like Samsung Secure Folder).
 */
internal object AppIndexer {

    internal data class RawAppEntry(
        val pkg: String?,
        val label: String?,
        val activity: String?,
    )

    /** Main categories a phone launcher opens besides LAUNCHER (what getLaunchIntentForPackage tries). */
    internal val EXTRA_LAUNCHER_CATEGORIES = listOf(Intent.CATEGORY_INFO)

    /** PackageManager.APP_DETAILS_ACTIVITY_CLASS_NAME (hidden API). */
    private const val APP_DETAILS_ACTIVITY = "android.app.AppDetailsActivity"

    fun queryLaunchableApps(context: Context): List<Map<String, String?>> {
        val pm = context.packageManager
        val selfPkg = context.packageName

        val launcherEntries = queryMainCategory(pm, Intent.CATEGORY_LAUNCHER).mapNotNull { ri ->
            val ai = ri.activityInfo ?: return@mapNotNull null
            RawAppEntry(ai.packageName, safeLoadLabel(ri, pm)?.toString(), ai.name)
        }

        // What the system launcher itself reads, for this user only: an app in
        // another profile (work, Secure Folder's container) can't be opened by
        // package from here. Skip the synthetic "App info" entries Android adds
        // for apps without any launcher activity: there is nothing to open.
        val launcherAppsEntries = ArrayList<RawAppEntry>()
        try {
            val launcherApps = context.getSystemService(Context.LAUNCHER_APPS_SERVICE) as? LauncherApps
            launcherApps?.getActivityList(null, Process.myUserHandle())?.forEach { info ->
                val cn = info.componentName
                if (cn.className == APP_DETAILS_ACTIVITY) return@forEach
                launcherAppsEntries.add(RawAppEntry(cn.packageName, info.label?.toString(), cn.className))
            }
        } catch (_: Throwable) {
            // Best effort: LauncherApps may be unavailable in restricted environments.
        }

        val extraCategoryEntries = EXTRA_LAUNCHER_CATEGORIES.flatMap { category ->
            queryMainCategory(pm, category).mapNotNull { ri ->
                val ai = ri.activityInfo ?: return@mapNotNull null
                RawAppEntry(ai.packageName, safeLoadLabel(ri, pm)?.toString(), ai.name)
            }
        }

        val installedPackages = getInstalledApplicationsCompat(pm).mapNotNull { appInfo ->
            val pkg = appInfo.packageName ?: return@mapNotNull null
            val label = try {
                pm.getApplicationLabel(appInfo)?.toString()
            } catch (_: Throwable) {
                null
            }
            pkg to label
        }

        return collectLaunchableApps(
            selfPkg = selfPkg,
            launcherEntries = launcherEntries,
            launcherAppsEntries = launcherAppsEntries,
            extraCategoryEntries = extraCategoryEntries,
            installedPackages = installedPackages,
            launchIntentForPackage = { pkg ->
                val intent = try {
                    pm.getLaunchIntentForPackage(pkg)
                } catch (_: Throwable) {
                    null
                }
                if (intent == null) null else (intent.component?.className ?: "")
            },
        )
    }

    /**
     * Pure merge/dedup/sort core, unit-testable without Android framework mocks.
     * [launchIntentForPackage] returns null if not launchable, or the activity name (empty string if unknown).
     */
    internal fun collectLaunchableApps(
        selfPkg: String,
        launcherEntries: List<RawAppEntry>,
        launcherAppsEntries: List<RawAppEntry>,
        extraCategoryEntries: List<RawAppEntry>,
        installedPackages: List<Pair<String, String?>>,
        launchIntentForPackage: (String) -> String?,
    ): List<Map<String, String?>> {
        val seenPackages = HashSet<String>()
        val items = ArrayList<Map<String, String?>>()

        fun addIfNew(pkg: String?, labelRaw: String?, activity: String?) {
            if (pkg.isNullOrBlank() || pkg == selfPkg) return
            if (!seenPackages.add(pkg)) return
            val label = labelRaw?.trim().takeUnless { it.isNullOrEmpty() } ?: pkg
            items.add(
                mapOf(
                    "label" to label,
                    "package" to pkg,
                    "activity" to activity?.takeIf { it.isNotEmpty() },
                ),
            )
        }

        for (e in launcherEntries) addIfNew(e.pkg, e.label, e.activity)
        for (e in launcherAppsEntries) addIfNew(e.pkg, e.label, e.activity)
        for (e in extraCategoryEntries) addIfNew(e.pkg, e.label, e.activity)

        for ((pkg, label) in installedPackages) {
            if (pkg == selfPkg || pkg in seenPackages) continue
            val activityName = launchIntentForPackage(pkg) ?: continue
            addIfNew(pkg, label, activityName)
        }

        items.sortBy { it["label"]?.lowercase().orEmpty() }
        return items
    }

    private fun queryMainCategory(pm: PackageManager, category: String): List<ResolveInfo> {
        val intent = Intent(Intent.ACTION_MAIN).addCategory(category)
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.queryIntentActivities(intent, PackageManager.ResolveInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                pm.queryIntentActivities(intent, 0)
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    private fun getInstalledApplicationsCompat(pm: PackageManager): List<ApplicationInfo> {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                pm.getInstalledApplications(PackageManager.ApplicationInfoFlags.of(0L))
            } else {
                @Suppress("DEPRECATION")
                pm.getInstalledApplications(0)
            }
        } catch (_: Throwable) {
            emptyList()
        }
    }

    private fun safeLoadLabel(ri: ResolveInfo, pm: PackageManager): CharSequence? {
        return try {
            ri.loadLabel(pm)
        } catch (_: Throwable) {
            null
        }
    }
}
