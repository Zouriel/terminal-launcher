package com.zouriel.terminal_launcher

import com.zouriel.asl.phone.*
import com.zouriel.asl.phone.handlers.*

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneId
import java.time.ZonedDateTime
import java.util.Date

/** The pure halves of the `phone` commands. */
class PhoneFeaturesTest {
    private fun refused(block: () -> Unit): String =
        assertThrows(PhoneError::class.java) { block() }.message.orEmpty()

    @Test fun lockWallpaperCropCentersToTheScreenAspectRatio() {
        assertEquals(WallpaperCrop(1550, 0, 2450, 2000), LockWallpaperCrop.center(4000, 2000, 1080, 2400))
        assertEquals(WallpaperCrop(0, 550, 2000, 1450), LockWallpaperCrop.center(2000, 2000, 2400, 1080))
        assertEquals(WallpaperCrop(0, 0, 1080, 2400), LockWallpaperCrop.center(1080, 2400, 1080, 2400))
    }

    @Test fun lockWallpaperSampleSizeKeepsTheCentreCropAtScreenSize() {
        assertEquals(1, LockScreenWallpaper.sampleSize(1080, 2400, 1080, 2400))
        assertEquals(1, LockScreenWallpaper.sampleSize(4000, 3000, 1080, 2340))
        assertEquals(2, LockScreenWallpaper.sampleSize(8000, 6000, 1080, 2340))
    }

    @Test fun lockScreenWallpaperCommandAcceptsOnePathOrContentUri() {
        assertEquals("/root/photo.jpg", PhoneLockScreenText.parse(listOf("lockscreen", "/root/photo.jpg")))
        assertEquals("content://media/image/7", PhoneLockScreenText.parse(listOf("lockscreen", "content://media/image/7")))
        assertTrue(refused { PhoneLockScreenText.parse(listOf("lockscreen")) }.contains("usage: phone lockscreen"))
    }

    @Test fun jsonHandlesNestingAndNumbersJsonCannotHold() {
        val text = PhoneJson.encode(listOf(mapOf("a" to Float.NaN, "b" to Double.POSITIVE_INFINITY, "c" to listOf(1.5f, null, "\u0001"))))
        val item = JSONArray(text).getJSONObject(0)
        assertTrue(item.isNull("a") && item.isNull("b"))
        assertEquals("\u0001", item.getJSONArray("c").getString(2))
    }

    @Test fun hubSendsOnlyTheKindsAskedForAndNoKindsMeansAll() {
        val hub = PhoneEventHub()
        val some = mutableListOf<String>()
        val all = mutableListOf<String>()
        val sub = hub.subscribe(listOf("sms", "media")) { some += JSONObject(it).getString("kind") }
        hub.subscribe(emptyList()) { all += JSONObject(it).getString("kind") }
        for (kind in listOf("notification", "sms", "screen", "media")) hub.emit(kind)
        sub.close()
        hub.emit("sms")
        assertEquals(listOf("sms", "media"), some)
        assertEquals(listOf("notification", "sms", "screen", "media", "sms"), all)
    }

    @Test fun eventKinds() {
        assertNull(PhoneEventKinds.problem(listOf("sms", "ble", "sensor:light")))
        assertTrue(PhoneEventKinds.problem(listOf("sensor:"))!!.contains("unknown event"))
    }

    @Test fun screenEventsOnlyWhenTheForegroundAppChanges() {
        val tracker = ForegroundTracker()
        val keyboard = { "com.keyboard" }
        val seen = listOf("a", "a", "com.keyboard", "a", "b", "a").map { tracker.changed(it, keyboard) }
        assertEquals(listOf(true, false, false, false, true, true), seen)
    }

    @Test fun mediaEventsOnlyForNewTracksAndPlayState() {
        val changes = MediaChanges()
        fun state(title: String, playing: Boolean, position: Long) =
            mapOf("package" to "p", "title" to title, "artist" to "x", "playing" to playing, "positionMs" to position, "durationMs" to 9L)
        assertNull(changes.next(null))
        assertEquals("One", changes.next(state("One", true, 0))!!["title"])
        assertNull(changes.next(state("One", true, 5000)))
        assertEquals(false, changes.next(state("One", false, 5000))!!["playing"])
        assertEquals("Two", changes.next(state("Two", false, 0))!!["title"])
        assertEquals(mapOf("active" to false), changes.next(null))
        assertNull(changes.next(null))
    }

    @Test fun contactsCarryNumbersAndMatchNameOrNumber() {
        val names = listOf(1L to "Ann Lee", 2L to "Bob", 3L to "Cat 77")
        val numbers = listOf(1L to "+1 555-0100", 1L to "+15550100", 2L to "3001111")
        val all = CommsText.contacts(names, numbers, null)
        assertEquals(listOf("+1 555-0100"), all[0].numbers)
        assertEquals(emptyList<String>(), all[2].numbers)
        assertEquals(listOf("Ann Lee"), CommsText.contacts(names, numbers, "ann").map { it.name })
        assertEquals(listOf("Ann Lee"), CommsText.contacts(names, numbers, "555 01").map { it.name })
        assertEquals(listOf("Bob"), CommsText.contacts(names, numbers, "3001111").map { it.name })
        // Too short to be a number search: only names.
        assertEquals(listOf("Cat 77"), CommsText.contacts(names, numbers, "77").map { it.name })
    }

    @Test fun callLogShowsNameDirectionLengthAndTime() {
        assertEquals(listOf("in", "out", "missed", "rejected"), listOf(1, 2, 3, 5).map(CommsText::callType))
        assertEquals("45s", CommsText.duration(45))
        assertEquals("2m 05s", CommsText.duration(125))
        assertEquals("1h 01m", CommsText.duration(3660))
        val reply = CommsText.callsReply(listOf(CallEntry("777", "Ann", "missed", 0, 0)))
        assertTrue(reply.text, reply.text.contains("missed    Ann 777  0s"))
        val json = JSONArray(PhoneJson.encode(reply.data)).getJSONObject(0)
        assertEquals("Ann", json.getString("name"))
        assertTrue(json.getString("when").matches(Regex("\\d{4}-\\d\\d-\\d\\d \\d\\d:\\d\\d")))
    }

    @Test fun notifyArgumentsAndButtonCodes() {
        val n = NotificationText.parseNotify(listOf("Title", "two", "words", "--button", "Yes", "--id", "5", "--button", "No"))
        assertEquals(NotifyRequest("Title", "two words", 5, listOf("Yes", "No"), false), n)
        assertTrue(NotificationText.parseNotify(listOf("T", "--keep")).keep)
        assertTrue(refused { NotificationText.parseNotify(listOf("T", "--id", "x")) }.contains("--id needs a number"))
        assertTrue(refused { NotificationText.parseNotify(listOf("T", "--button")) }.contains("--button needs a label"))
        refused { NotificationText.parseNotify(listOf("T") + List(4) { listOf("--button", "b") }.flatten()) }
        val codes = listOf(1, 2, 3, 7001, 7002).flatMap { id -> (0..2).map { NotificationText.requestCode(id, it) } }
        assertEquals(codes.size, codes.toSet().size)
    }

    @Test fun askArgumentsAndTerminalResults() {
        assertEquals(
            AskRequest("Continue?", AskKind.OPTIONS, listOf("Yes", "No"), 12),
            PhoneAskText.parse(listOf("ask", "Continue?", "--options", " Yes, No ", "--timeout", "12")),
        )
        assertEquals(AskKind.TEXT, PhoneAskText.parse(listOf("ask", "Why?")).kind)
        assertEquals(AskKind.AUTH, PhoneAskText.parse(listOf("ask", "Unlock", "--auth")).kind)
        for (bad in listOf(
            listOf("ask"), listOf("ask", "Q", "--options", "one"),
            listOf("ask", "Q", "--text", "--auth"), listOf("ask", "Q", "--timeout", "0"),
        )) assertTrue(refused { PhoneAskText.parse(bad) }.contains("usage: phone ask"))
        assertEquals(AskTerminalResult("yes", 0, ""), PhoneAskText.result("yes"))
        assertEquals(2, PhoneAskText.timedOut().exitCode)
        assertEquals(3, PhoneAskText.dismissed().exitCode)
    }

    @Test fun askOverlayRecoveryDetectsMissingAndCoveredBubbleAndHonorsLimit() {
        val bubble = AskWindowBounds(10, 10, 66, 66)
        val ours = listOf(
            AskWindowDescriptor(4, 10, "me", AskWindowBounds(6, 6, 70, 70), ours = true),
            AskWindowDescriptor(4, 11, "me", AskWindowBounds(-30, -30, 130, 130), ours = true),
        )
        assertTrue(PhoneAskOverlayRecovery.shouldReAdd(ours, bubble, viewShown = false, reAdds = 0))
        assertTrue(PhoneAskOverlayRecovery.shouldReAdd(emptyList(), bubble, viewShown = true, reAdds = 0))
        assertTrue(PhoneAskOverlayRecovery.shouldReAdd(
            ours + AskWindowDescriptor(1, 12, "com.browser", AskWindowBounds(0, 0, 100, 100)),
            bubble, viewShown = true, reAdds = 0,
        ))
        assertTrue(!PhoneAskOverlayRecovery.shouldReAdd(
            ours + AskWindowDescriptor(1, 12, "com.browser", AskWindowBounds(100, 100, 200, 200)),
            bubble, viewShown = true, reAdds = 0,
        ))
        assertTrue(!PhoneAskOverlayRecovery.shouldReAdd(
            ours + AskWindowDescriptor(1, 12, "com.browser", AskWindowBounds(0, 0, 100, 100)),
            bubble, viewShown = true, reAdds = PhoneAskOverlayRecovery.MAX_RE_ADDS,
        ))
    }

    @Test fun askOverlayRecoveryIgnoresUnattachedAndOwnAddGrace() {
        val bubble = AskWindowBounds(10, 10, 66, 66)
        val missing = emptyList<AskWindowDescriptor>()
        assertTrue(!PhoneAskOverlayRecovery.shouldReAdd(
            missing, bubble, viewAttached = false, viewShown = false, reAdds = 0,
        ))
        assertTrue(!PhoneAskOverlayRecovery.shouldReAdd(
            missing, bubble, viewAttached = true, viewShown = true, reAdds = 0,
            nowMs = 1_000, lastOverlayMutationMs = 500, isWindowsChangedEvent = true,
        ))
        assertTrue(PhoneAskOverlayRecovery.shouldReAdd(
            missing, bubble, viewAttached = true, viewShown = true, reAdds = 0,
            nowMs = 1_301, lastOverlayMutationMs = 500, isWindowsChangedEvent = true,
        ))
    }

    @Test fun askOverlayRecoveryGraceRunsFromTheWindowReallyUpNotAddView() {
        // The phone log: addView() at 0, the main thread held ~4 s by a busy app in
        // front, the view attaches and first draws at 4 000 and the very next event
        // (4 010) sees no window of ours listed yet. That is a late window, not a hidden one.
        val bubble = AskWindowBounds(382, 2197, 697, 2269)
        val notListedYet = listOf(AskWindowDescriptor(1, 0, null, AskWindowBounds(0, 0, 1080, 2340)))
        assertTrue(!PhoneAskOverlayRecovery.shouldReAdd(
            notListedYet, bubble, viewAttached = true, viewShown = true, reAdds = 0,
            nowMs = 4_010, lastOverlayMutationMs = 0, isWindowsChangedEvent = true, windowUpAtMs = 4_000,
        ))
        assertTrue(!PhoneAskOverlayRecovery.shouldReAdd(
            notListedYet, bubble, viewAttached = true, viewShown = true, reAdds = 0,
            nowMs = 4_700, lastOverlayMutationMs = 0, isWindowsChangedEvent = false, windowUpAtMs = 4_000,
        ))
        // Still missing well after it was up: the OEM recovery still re-adds.
        assertTrue(PhoneAskOverlayRecovery.shouldReAdd(
            notListedYet, bubble, viewAttached = true, viewShown = true, reAdds = 0,
            nowMs = 4_000 + PhoneAskOverlayRecovery.ADD_GRACE_MS, lastOverlayMutationMs = 0, windowUpAtMs = 4_000,
        ))
        // Listed over the app (an app window below it, systemui and the keyboard ignored): shown, left alone.
        val listed = notListedYet + listOf(
            AskWindowDescriptor(3, 7, "com.zouriel.terminal_launcher", bubble, ours = true),
            AskWindowDescriptor(3, 8, "com.android.systemui", AskWindowBounds(0, 2100, 1080, 2340)),
            AskWindowDescriptor(2, 9, null, AskWindowBounds(0, 1400, 1080, 2340)),
        )
        assertTrue(!PhoneAskOverlayRecovery.shouldReAdd(
            listed, bubble, viewAttached = true, viewShown = true, reAdds = 0,
            nowMs = 60_000, lastOverlayMutationMs = 0, windowUpAtMs = 4_000,
        ))
        // An app window really above it (no package needed for an app window): re-add.
        assertTrue(PhoneAskOverlayRecovery.shouldReAdd(
            listed + AskWindowDescriptor(1, 10, null, AskWindowBounds(0, 0, 1080, 2340)), bubble,
            viewAttached = true, viewShown = true, reAdds = 0, nowMs = 60_000, lastOverlayMutationMs = 0, windowUpAtMs = 4_000,
        ))
        // A re-add restarts the grace from the re-add itself, as before.
        assertTrue(!PhoneAskOverlayRecovery.shouldReAdd(
            notListedYet, bubble, viewAttached = true, viewShown = true, reAdds = 1,
            nowMs = 9_300, lastOverlayMutationMs = 9_000, windowUpAtMs = 4_000,
        ))
    }

    @Test fun authAsksEscalateEarlierAndNotificationActionsMatchAnswers() {
        assertEquals(AskNotificationChannels.INLINE, AskNotificationChannels.forSurface(AskSurface.INLINE))
        assertEquals(AskNotificationChannels.ALERT, AskNotificationChannels.forSurface(AskSurface.PILL))
        assertEquals(60_000L, PhoneAskText.escalationDelayMs(AskKind.TEXT))
        assertEquals(60_000L, PhoneAskText.escalationDelayMs(AskKind.OPTIONS))
        assertEquals(30_000L, PhoneAskText.escalationDelayMs(AskKind.AUTH))
        val choices = AskRequest("Which?", AskKind.OPTIONS, listOf("One", "Two", "Three", "Four"), 10)
        assertEquals(
            listOf(AskNotificationAction("One", "One"), AskNotificationAction("Two", "Two"), AskNotificationAction("Three", "Three")),
            PhoneAskText.notificationActions(choices),
        )
        assertEquals(listOf(AskNotificationAction("Done", "done")), PhoneAskText.notificationActions(AskRequest("Authenticate", AskKind.AUTH, emptyList(), 10)))
        assertEquals(emptyList<AskNotificationAction>(), PhoneAskText.notificationActions(AskRequest("Explain", AskKind.TEXT, emptyList(), 10)))
    }

    @Test fun unlockArgumentsAndStateDecision() {
        assertEquals(300L, PhoneUnlockText.parse(listOf("unlock")))
        assertEquals(12L, PhoneUnlockText.parse(listOf("unlock", "--timeout", "12")))
        for (bad in listOf(listOf("unlock", "--timeout", "0"), listOf("unlock", "now"))) {
            assertTrue(refused { PhoneUnlockText.parse(bad) }.contains("usage: phone unlock"))
        }
        assertEquals(UnlockAction.WAKE_SCREEN, PhoneUnlockText.action(false, true, true))
        assertEquals(UnlockAction.UNLOCKED, PhoneUnlockText.action(true, false, false))
        assertEquals(UnlockAction.DISMISS_KEYGUARD, PhoneUnlockText.action(true, true, false))
        assertEquals(UnlockAction.ASK_FOR_AUTH, PhoneUnlockText.action(true, true, true))
    }

    @Test fun imageAskAndGalleryArgumentsAndLines() {
        val ask = PhoneAskText.parse(listOf("ask", "This one?", "--image", "/root/.cache/phone-gallery/image-4.jpg"))
        assertEquals("/root/.cache/phone-gallery/image-4.jpg", ask.image)
        assertEquals(AskKind.TEXT, ask.kind)
        assertTrue(refused { PhoneAskText.parse(listOf("ask", "Q", "--image")) }.contains("--image needs"))
        assertEquals(listOf("/a.jpg", "/b.jpg"), PhoneAskText.parse(listOf("ask", "Which?", "--images", "/a.jpg", "/b.jpg")).images)
        assertEquals(6, PhoneAskText.parse(listOf("ask", "Which?", "--images-from-gallery", "6")).imagesFromGallery)
        assertTrue(refused { PhoneAskText.parse(listOf("ask", "Q", "--images", "/a", "--image", "/b")) }.contains("choose only one image source"))
        PhonePhotoPickerText.parse(listOf("pick-photo"))
        assertTrue(refused { PhonePhotoPickerText.parse(listOf("pick-photo", "now")) }.contains("usage: phone pick-photo"))

        assertEquals(GalleryRequest(7, 3, GallerySource.SCREENSHOTS), PhoneGalleryText.parse(listOf("gallery", "7", "--since", "3", "--screenshots")))
        assertEquals(GalleryRequest(20, null, null), PhoneGalleryText.parse(listOf("gallery")))
        assertTrue(refused { PhoneGalleryText.parse(listOf("gallery", "0")) }.contains("n must be"))
        assertTrue(refused { PhoneGalleryText.parse(listOf("gallery", "--camera", "--screenshots")) }.contains("choose only one"))
        assertEquals(ScreenshotRequest(null, .5f), PhoneScreenshotText.parse(listOf("screenshot")))
        assertTrue(PhoneScreenshotText.defaultPath(Date(0)).matches(Regex("/root/screenshots/screen-\\d{8}-\\d{6}\\.png")))
        assertEquals(ScreenshotRequest("/root/capture.png", .75f), PhoneScreenshotText.parse(listOf("screenshot", "/root/capture.png", "--scale", ".75")))
        assertTrue(refused { PhoneScreenshotText.parse(listOf("screenshot", "--scale", "2")) }.contains("--scale"))
        assertTrue(refused { PhoneScreenshotText.parse(listOf("screenshot", "--hide-bubble")) }.contains("usage"))
        assertEquals(
            "/root/.cache/phone-gallery/image-4.jpg\t2024-01-02T03:04:05Z\tCamera\t4000x3000\tcontent://media/external/images/media/4",
            PhoneGalleryText.line("/root/.cache/phone-gallery/image-4.jpg", 1704164645000, "Camera", 4000, 3000, "content://media/external/images/media/4"),
        )
    }

    @Test fun screenshotFormatQualityAndThrottle() {
        fun format(vararg args: String) = PhoneScreenshotText.formatFor(PhoneScreenshotText.parse(listOf("screenshot", *args)))
        assertEquals(ScreenshotFormat.PNG, format())
        assertEquals(ScreenshotFormat.PNG, format("/root/a.png"))
        assertEquals(ScreenshotFormat.PNG, format("/root/a"))
        assertEquals(ScreenshotFormat.PNG, format("/root/dir.jpg/a"))
        assertEquals(ScreenshotFormat.PNG, format("/root/a.gif"))
        assertEquals(ScreenshotFormat.JPEG, format("/root/a.jpg"))
        assertEquals(ScreenshotFormat.JPEG, format("/root/a.JPEG"))
        assertEquals(ScreenshotFormat.WEBP, format("/root/a.webp"))
        assertEquals(ScreenshotFormat.PNG, format("/root/a.jpg", "--format", "png"))
        assertEquals(ScreenshotFormat.WEBP, format("--format", "WebP", "/root/a.png"))
        assertEquals(ScreenshotFormat.JPEG, format("--format", "jpeg"))
        assertTrue(refused { PhoneScreenshotText.parse(listOf("screenshot", "--format", "gif")) }.contains("--format"))
        assertTrue(refused { PhoneScreenshotText.parse(listOf("screenshot", "--format")) }.contains("--format"))

        assertEquals(ScreenshotRequest("/root/a.jpg", 1f, null, 55),
            PhoneScreenshotText.parse(listOf("screenshot", "--quality", "55", "/root/a.jpg", "--scale", "1")))
        assertTrue(refused { PhoneScreenshotText.parse(listOf("screenshot", "--quality", "0")) }.contains("--quality"))
        assertTrue(refused { PhoneScreenshotText.parse(listOf("screenshot", "--quality", "101")) }.contains("--quality"))
        val plain = ScreenshotRequest(null)
        assertEquals(80, PhoneScreenshotText.qualityFor(ScreenshotFormat.JPEG, plain))
        assertEquals(80, PhoneScreenshotText.qualityFor(ScreenshotFormat.WEBP, plain))
        assertEquals(100, PhoneScreenshotText.qualityFor(ScreenshotFormat.PNG, plain.copy(quality = 10)))
        assertEquals(10, PhoneScreenshotText.qualityFor(ScreenshotFormat.JPEG, plain.copy(quality = 10)))
        assertTrue(PhoneScreenshotText.defaultPath(Date(0), ScreenshotFormat.JPEG).endsWith(".jpg"))
        assertTrue(PhoneScreenshotText.defaultPath(Date(0), ScreenshotFormat.WEBP).endsWith(".webp"))
        assertEquals(540 to 1200, PhoneScreenshotText.scaledSize(1080, 2400, .5f))
        assertEquals(1 to 1, PhoneScreenshotText.scaledSize(3, 3, .1f))

        assertEquals(0L, PhoneScreenshotText.waitBeforeCaptureMs(null, 1_000))
        assertEquals(0L, PhoneScreenshotText.waitBeforeCaptureMs(1_000, 1_400))
        assertEquals(333L - 100 + 30, PhoneScreenshotText.waitBeforeCaptureMs(1_000, 1_100))
        assertEquals(333L + 30, PhoneScreenshotText.waitBeforeCaptureMs(1_000, 1_000))
        assertEquals(0L, PhoneScreenshotText.waitBeforeCaptureMs(2_000, 1_000))
        assertTrue(PhoneScreenshotText.RETRY_DELAY_MS in 334..999)
    }

    @Test fun spokenAskAnswersMatchChoicesOrdinalsAndImageDescriptions() {
        val options = AskRequest("Who?", AskKind.OPTIONS, listOf("Sara", "Sarah"), 10)
        assertEquals("Sara", PhoneAskText.spokenAnswer(options, "sara"))
        assertEquals("Sarah", PhoneAskText.spokenAnswer(options, "the second one"))
        assertEquals("Sara", PhoneAskText.spokenAnswer(options, "sra"))
        assertNull(PhoneAskText.spokenAnswer(options, "maybe"))
        val image = AskRequest("This one?", AskKind.TEXT, emptyList(), 10, "content://image")
        assertEquals("yes", PhoneAskText.spokenAnswer(image, "yes"))
        assertEquals("no: the blue one", PhoneAskText.spokenAnswer(image, "no, the blue one"))
        assertEquals("a full sentence", PhoneAskText.spokenAnswer(AskRequest("Why?", AskKind.TEXT, emptyList(), 10), "a full sentence"))
    }

    @Test fun tapTextPrefersExactThenCaseThenContains() {
        val labels = listOf("Send money" to null, null to "send", "Send" to null, "Cancel" to null)
        assertEquals(listOf(2, 1, 0), ScreenText.matches("Send", labels))
        assertEquals(emptyList<Int>(), ScreenText.matches("Delete", labels))
        assertEquals(emptyList<Int>(), ScreenText.matches("", labels))
    }

    @Test fun tapTextPressesTheNearestClickableAncestor() {
        class N(val clickable: Boolean, val parent: N?)
        val outer = N(true, null)
        val row = N(true, outer)
        val label = N(false, row)
        assertTrue(ScreenText.clickTarget(label, { it.parent }, { it.clickable }) === row)
        assertTrue(ScreenText.clickTarget(outer, { it.parent }, { it.clickable }) === outer)
        assertNull(ScreenText.clickTarget(N(false, N(false, null)), { it.parent }, { it.clickable }))
    }

    @Test fun screenListingKeepsWhatCanBeReadOrUsed() {
        val reply = ScreenText.listing(
            "pkg",
            listOf(
                SnapNode(null, null, null, true, 0, 0, 100, 100),
                SnapNode("box", null, null, true, 0, 0, 100, 40, editable = true, clickable = true),
                SnapNode(null, "Hidden", null, false, 0, 0, 1, 1),
                SnapNode(null, "Hello", null, true, 10, 50, 30, 70),
            ),
        )
        assertEquals(listOf("app: pkg", "[tap,edit] 50,20  #box", "[]         20,60  \"Hello\""), reply.text.lines())
        val nodes = JSONObject(PhoneJson.encode(reply.data)).getJSONArray("nodes")
        assertEquals(2, nodes.length())
        assertTrue(nodes.getJSONObject(0).getBoolean("editable"))
    }

    @Test fun screenJsonCarriesTheDisplaySizeForTapon() {
        val nodes = listOf(SnapNode(null, "Hello", null, true, 10, 50, 30, 70))
        val sized = JSONObject(PhoneJson.encode(ScreenText.listing("pkg", nodes, 1080, 2340).data))
        assertEquals(1080, sized.getInt("width"))
        assertEquals(2340, sized.getInt("height"))
        assertEquals("pkg", sized.getString("package"))
        // Unknown size: left out rather than reported as 0.
        val unsized = JSONObject(PhoneJson.encode(ScreenText.listing("pkg", nodes).data))
        assertTrue(!unsized.has("width") && !unsized.has("height"))
        val size = ScreenText.size(720, 1600)
        assertEquals("720x1600", size.text)
        assertEquals(720, JSONObject(PhoneJson.encode(size.data)).getInt("width"))
    }

    @Test fun launchPicksByPackageLabelOrOnlyPartialMatch() {
        val apps = listOf(LaunchableApp("Maps", "g.maps"), LaunchableApp("Mail", "g.mail"), LaunchableApp("Maps Go", "g.go"))
        assertEquals("g.mail", DeviceText.pickApp("g.mail", apps).pkg)
        assertEquals("g.maps", DeviceText.pickApp("maps", apps).pkg)
        assertEquals("g.go", DeviceText.pickApp("go", apps.filter { it.pkg != "g.maps" }).pkg)
        assertTrue(refused { DeviceText.pickApp("ma", apps) }.contains("several"))
        assertTrue(refused { DeviceText.pickApp("zzz", apps) }.contains("phone apps"))
    }

    @Test fun uninstallPicksLikeLaunchButNeverTheLauncher() {
        val self = AppUninstall.SELF
        val apps = listOf(LaunchableApp("Maps", "g.maps"), LaunchableApp("Mail", "g.mail"), LaunchableApp("Terminal Launcher", self))
        assertEquals("g.maps", DeviceText.uninstallTarget("maps", apps).pkg)
        assertEquals("g.mail", DeviceText.uninstallTarget("g.mail", apps).pkg)
        assertTrue(refused { DeviceText.uninstallTarget("ma", apps) }.contains("several"))
        assertTrue(refused { DeviceText.uninstallTarget("terminal", apps) }.contains("refusing"))
        assertTrue(refused { DeviceText.uninstallTarget(self, apps) }.contains("refusing"))
        // Not in the list (the launcher may hide itself): still refused by name.
        val others = apps.filter { it.pkg != self }
        assertTrue(refused { DeviceText.uninstallTarget("terminal", others) }.contains("refusing"))
        assertTrue(refused { DeviceText.uninstallTarget("Terminal Launcher", others) }.contains("refusing"))
        // A debug build's own package id is refused too.
        assertTrue(refused { DeviceText.uninstallTarget("dbg", listOf(LaunchableApp("Dbg", "x.dbg")), "x.dbg") }.contains("refusing"))
    }

    @Test fun pickedPhotosGoToTheirFolderInsideTheRootfs() {
        assertEquals(PhonePhotoPickerText.DEFAULT_FOLDER, PhonePhotoPickerText.folder(null))
        assertEquals("root/images", PhonePhotoPickerText.folder(PhonePhotoPickerText.CHAT_FOLDER))
        assertEquals("root/images", PhonePhotoPickerText.folder("/root/images/"))
        assertEquals(PhonePhotoPickerText.DEFAULT_FOLDER, PhonePhotoPickerText.folder("root/../../etc"))
        assertEquals(PhonePhotoPickerText.DEFAULT_FOLDER, PhonePhotoPickerText.folder(" "))
    }

    @Test fun locationAndSignal() {
        assertEquals("fused", DeviceText.locationProvider(listOf("network", "gps", "fused"), 33, true))
        assertEquals("gps", DeviceText.locationProvider(listOf("network", "gps", "fused"), 30, true))
        assertEquals("network", DeviceText.locationProvider(listOf("network", "gps"), 30, false))
        assertNull(DeviceText.locationProvider(listOf("passive"), 33, true))
        val old = DeviceText.location(1.0, 2.0, 5.4f, 1000, "gps", "last-known", 121_000)
        assertTrue(old.text, old.text.contains("last known, 2m 00s old"))
        assertEquals("LTE", DeviceText.networkType(13))
        assertEquals("NR", DeviceText.networkType(20))
        assertEquals("Ooredoo  LTE  signal 3/4  -95 dBm", DeviceText.signal("Ooredoo", "LTE", 3, -95).text)
    }

    @Test fun volumeAndAlarmInput() {
        assertEquals(1, SystemText.volumeStep(0, 1, 7))
        assertEquals(7, SystemText.volumeStep(100, 1, 7))
        assertEquals(50, SystemText.volumePercent(4, 1, 7))
        assertEquals(40, SystemText.percent("40%"))
        refused { SystemText.percent("101") }
        assertEquals(7 to 5, SystemText.clock("7:05"))
        for (bad in listOf("24:00", "12:60", "noon", "12")) refused { SystemText.clock(bad) }
    }

    @Test fun calendarTimes() {
        val zone = ZoneId.of("Indian/Maldives")
        val expected = ZonedDateTime.of(2026, 11, 29, 15, 0, 0, 0, zone).toInstant().toEpochMilli()
        assertEquals(expected, SystemText.instant("2026-11-29T15:00", zone))
        assertEquals(expected, SystemText.instant("2026-11-29 15:00", ZoneId.of("Indian/Maldives")))
        assertEquals(expected, SystemText.instant("2026-11-29T10:00Z", zone))
        assertTrue(refused { SystemText.instant("tomorrow", zone) }.contains("2026-11-29T15:00"))
    }

    @Test fun usageAddsTimeInFront() {
        val events = listOf(
            // Already open when the period began.
            UsageEvent("a", "A1", 2, 130), UsageEvent("a", "A1", 23, 135),
            // Two screens of one app overlap: counted once.
            UsageEvent("b", "B1", 1, 200), UsageEvent("b", "B2", 1, 250), UsageEvent("b", "B1", 2, 260),
            UsageEvent("b", "B2", 2, 300), UsageEvent("b", "B1", 23, 310),
            // The screen goes off with the app open.
            UsageEvent("c", "C", 1, 400), UsageEvent("", "", 16, 450),
            // Still open at the end.
            UsageEvent("d", "D", 1, 990),
        )
        assertEquals(listOf("b" to 100L, "c" to 50L, "a" to 30L, "d" to 10L), SystemText.foreground(events, 100, 1000))
    }

    @Test fun captureArgumentsAndPhotoRotation() {
        assertNull(CaptureArgs.problem(listOf("photo", "x.jpg")))
        assertNull(CaptureArgs.problem(listOf("photo", "front", "x.jpg")))
        assertNull(CaptureArgs.problem(listOf("record", "600", "x.m4a")))
        for (bad in listOf(listOf("photo"), listOf("photo", "side", "x"), listOf("record", "601", "x"), listOf("record", "x"))) {
            assertTrue(bad.toString(), CaptureArgs.problem(bad)!!.startsWith("usage: phone ${bad[0]}"))
        }
        assertEquals(90, CaptureArgs.jpegOrientation(90, 0, false))
        assertEquals(0, CaptureArgs.jpegOrientation(90, 90, false))
        assertEquals(270, CaptureArgs.jpegOrientation(270, 0, true))
        assertEquals(0, CaptureArgs.jpegOrientation(270, 90, true))
    }

    @Test fun bleAddressesUuidsHexAndProperties() {
        assertEquals("AA:BB:CC:00:11:22", BleText.address("aa:bb:cc:00:11:22"))
        refused { BleText.address("aa:bb") }
        assertEquals("0000180f-0000-1000-8000-00805f9b34fb", BleText.uuid("0x180F").toString())
        assertEquals("180f", BleText.short(BleText.uuid("180f")))
        val own = "6e400001-b5a3-f393-e0a9-e50e24dcca9e"
        assertEquals(own, BleText.short(BleText.uuid(own.uppercase())))
        refused { BleText.uuid("18f") }
        assertArrayEquals(byteArrayOf(10, -1), BleText.bytes("0x0A FF"))
        assertEquals("0aff", BleText.hex(byteArrayOf(10, -1)))
        for (bad in listOf("", "abc", "zz", "+1")) refused { BleText.bytes(bad) }
        assertEquals(listOf("read", "write-no-response", "notify"), BleText.properties(0x02 or 0x04 or 0x10))
    }

    @Test fun sensorsAreFoundByTypeThenNameThenPart() {
        val list = listOf(
            SensorInfo("LSM6 Gyroscope", "gyroscope", "st"),
            SensorInfo("LSM6 Linear", "linear_acceleration", "st"),
            SensorInfo("LSM6 Accel", "accelerometer", "st"),
        )
        assertEquals(2, SensorText.pick("accelerometer", list))
        assertEquals(1, SensorText.pick("lsm6 linear", list))
        assertEquals(0, SensorText.pick("gyro", list))
        assertTrue(refused { SensorText.pick("barometer", list) }.contains("phone sensors"))
    }

    @Test fun speechErrorsSayWhatToDo() {
        assertTrue(SpeechText.listenError(9).contains("permissions mic"))
        assertTrue(SpeechText.listenError(7).contains("try again"))
    }

    @Test fun theRegistryTurnsRefusalsIntoErrorsThatNameThePermission() {
        val registry = PhoneCommandRegistry(
            listOf(
                object : PhoneCommandHandler {
                    override val names = PhoneCommandRegistry.PERMISSION_FOR.keys + "boom"
                    override fun handle(args: List<String>): PhoneReply =
                        if (args[0] == "boom") error("kaput") else throw SecurityException("no")
                },
            ),
        )
        for ((command, permission) in PhoneCommandRegistry.PERMISSION_FOR) {
            val reply = registry.dispatch(listOf(command))!!
            assertTrue(reply.text, reply.failed && reply.text.startsWith("error: ") && reply.text.endsWith("run: permissions $permission"))
        }
        assertEquals("error: phone boom failed: kaput", registry.dispatch(listOf("boom"))!!.text)
        assertNull(registry.dispatch(listOf("nothing")))
    }
}
