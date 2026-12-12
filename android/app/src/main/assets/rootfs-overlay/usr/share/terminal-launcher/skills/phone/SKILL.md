---
name: phone
description: Use the Android phone this Linux runs on. This Arch Linux is inside the Terminal Launcher app on the user's phone, and the `phone` command reaches the phone itself - notifications (read, dismiss, reply), SMS, calls, contacts, call log, location, media playback, reading and tapping other apps' screens, Bluetooth (status, scan, BLE devices), wifi, sensors, speech (say/listen), camera photos, microphone recording, volume, do-not-disturb, brightness, alarms, timers, calendar, app usage, clipboard, sharing, opening links and files, vibration, torch, battery. Use it whenever a request involves the phone, its apps, messages, people, places, devices nearby, or doing something on the phone, instead of saying Linux can't.
---

# The phone, from inside Arch

This Linux is a sandbox inside the user's Android phone (Terminal Launcher). It has no direct hardware access: `bluetoothctl`, `nmcli`, `/dev/video*`, ALSA, `termux-*` and root-only kernel interfaces don't work here. Everything goes through the launcher with the `phone` command.

## Start here
- `phone help`: the full, current list of commands (this file may be older than the launcher; trust `phone help`).
- `phone --json <command> ...`: the same command, answered as JSON for scripts. Prefer it whenever you parse output.
- Exit status 1 and a message on stderr means it failed. Errors say why and how to fix it.

## Lessons: read first, write after
Working out an app's screens by trial takes many slow round trips. What worked is kept in
`~/phone-lessons/`, one file per app (`snapchat.md`, `whatsapp.md`, ...; `phone.md` for the
phone itself). All the agents here share them.
- Before a phone task: `ls ~/phone-lessons` and read the app's file. If it has the task,
  follow its steps directly (no `phone help`, no exploring); look at the screen only where
  the lesson says to check.
- After finishing a task, if you had to explore or anything surprised you: write the lesson
  in that app's file. Short: a `## <task>` heading, the date, the exact commands that worked
  (tap-text names, ids, or coordinates for this phone), and the traps to avoid. Update the
  task's existing lesson instead of adding a second one.
- `phone` reminds you about pending lessons after Home or an app switch; writing the lesson is part of finishing the app task.
- A lesson that no longer works (the app changed): do the task, then replace the lesson with
  what works now.
- Lessons are how-tos: no message contents, codes or passwords. Names as an app shows them
  are fine (a contact the user calls "mum" may show as "Mom" in an app).
- Chain steps in one command (`a && sleep 1 && b`): each separate command is a round trip.

## Permissions
If a command fails with "run: permissions <name> in the ~ tab", Android hasn't granted that yet. Tell the user to open the launcher's ~ tab and run `permissions <name>` once (names: phone, contacts, call log, sms, location, wifi, bluetooth, mic, camera, music (notifications and media), accessibility (screen reading and control), dnd, settings, calendar, usage). Don't retry in a loop.

## What there is (check `phone help` for exact syntax)
- Notifications: `phone notif` (list, with action buttons and which take a reply), `phone notif dismiss <key>`, `phone notif act <key> <index> [reply text]` (answer WhatsApp/Telegram etc. from their notification).
- Messages and people: `phone sms list [n]`, `phone sms send <number> <text>`, `phone call <number>`, `phone contacts [query]`, `phone calllog [n]`.
- Live events: `phone events [kind ...]` streams one JSON object per line until stopped (kinds include notification, sms, media, screen, notify-button, ble, sensor:<name>). Run it in the background or a loop for an assistant that reacts.
- Screen of other apps (accessibility): `phone screen` (foreground app and visible text with bounds), `phone screen tap <x> <y>`, `tap-text <text>`, `type <text>`, `swipe <x1> <y1> <x2> <y2> [ms]`, `pinch <cx> <cy> <startSpan> <endSpan> [ms]`, `gesture <json-file-or-inline>` (sampled multi-pointer paths), `scroll up|down`, `key back|home|recents|notifications|quick|lock`.
- Named task gesture files live at `~/tasks/<slug>/gestures/step-<n>.json`; prefer them over simple swipe/pinch fallbacks. The launcher runs a prior verified replay itself and hands it back to the agent on a failed screen expectation or password step.
- Screenshot: `phone screenshot [path]` writes a PNG, including the `phone ask` question bubble if it is visible.
- Show the user something: `phone show <image-or-text-file>`, `phone show --text "..."`, or `cmd | phone show`, with optional `--title <title>` (see "Showing the user an image or text").
- Media: `phone media [status|play|pause|toggle|next|prev|seek <ms>]`.
- Place and network: `phone location`, `phone wifi [status|scan]`, `phone signal`.
- Bluetooth: `phone bt [status|paired|scan]`; BLE devices: `phone ble scan|connect|services|read|write|notify|disconnect|list` (notify values arrive as `ble` events).
- Senses and voice: `phone sensors`, `phone sensor <name>`, `phone say <text>`, `phone listen`, `phone photo [back|front] <path>`, `phone record <secs> <path>`.
- Phone settings: `phone volume ...`, `phone dnd ...`, `phone brightness ...`, `phone alarm <HH:MM> [label]`, `phone timer <secs> [label]`, `phone calendar [days]`, `phone calendar add ...`, `phone usage [hours]`.
- Everyday: `phone notify <title> [text] [--button <label>]...` (button taps arrive as notify-button events), `phone open <url-or-path>`, `phone share <text>|--file <path>`, `phone clip [set <text>]`, `phone apps`, `phone launch <app>`, `phone battery`, `phone vibrate [ms]`, `phone torch on|off`, `phone info`.

## Showing the user an image or text
`phone show` puts a picture or some text in front of the user: in the launcher's agent bar when the launcher is open, otherwise in a card over the app they are using. They can pinch to zoom a picture, scroll and copy text, and touch outside to close it. It returns `shown` straight away; it doesn't wait for them.
- `phone show shot.png` (PNG, JPEG, WebP or GIF, up to 20 MB; the kind is read from the file's contents, not its name)
- `phone show notes.txt` or `phone show --text "The build passed: 12 tests, 0 failures"` (text over 200 KB is cut, with a note)
- `ls -l /sdcard/Download | phone show --title "Downloads"`
Example: asked "show me what's on my computer", take a screenshot on that computer, copy the file here, then `phone show screen.png --title "Computer screen"`. Use it for anything easier to see than to hear or read in a short reply: a screenshot, a photo, a diagram, a table, a long answer.

## Files
The phone's storage is at `/sdcard` (also `/storage/emulated/0`). Paths given to `phone` (photo, record, open, share) can be any path in this Linux; the launcher maps them.

## Limits Android sets for every app
It can't switch wifi on or off itself (`phone wifi on|off` opens the phone's switch), can't turn Bluetooth off itself, has no root, and can't read other apps' private data. Camera and microphone work while the launcher is on screen (it is, when this terminal is open).
