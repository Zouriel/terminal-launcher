---
name: phone
description: Use the Android phone this Linux runs on. This Arch Linux is inside the Terminal Launcher app on the user's phone, and the `phone` command reaches the phone itself - notifications (read, dismiss, reply), SMS, calls, contacts, call log, location, media playback, reading and tapping other apps' screens, Bluetooth (status, scan, BLE devices), wifi, sensors, speech (say/listen), camera photos, microphone recording, volume, do-not-disturb, brightness, alarms, timers, calendar, app usage, clipboard, sharing, opening links and files, vibration, torch, battery. Use it whenever a request involves the phone, its apps, messages, people, places, devices nearby, or doing something on the phone, instead of saying Linux can't.
---

# The phone, from inside Arch

This Linux is a sandbox inside the user's Android phone (Terminal Launcher). It has no direct hardware access: `bluetoothctl`, `nmcli`, `/dev/video*`, ALSA, `termux-*` and root-only kernel interfaces don't work here. Everything goes through the launcher with the `phone` command.

Web work runs headlessly in Linux by default with `web`, `curl`, or `yt-dlp`; never open the phone browser/apps for lookups. Open one only when the user says “open ...” or the task needs a logged-in app account (Snapchat, banking, etc.).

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
- Chain steps in one command (`a && b`): each separate command is a round trip.

## Permissions
If a command fails for a missing permission, run phone permission request <name> right away; it asks the user. Use phone permission status to check it. Don't retry in a loop.

## What there is (check `phone help` for exact syntax)
- Notifications: `phone notif` (list, with action buttons and which take a reply), `phone notif dismiss <key>`, `phone notif act <key> <index> [reply text]` (answer WhatsApp/Telegram etc. from their notification).
- Messages and people: `phone sms list [n]`, `phone sms send <number> <text>`, `phone call <number>`, `phone contacts [query]`, `phone calllog [n]`.
- Live events: `phone events [kind ...]` streams one JSON object per line until stopped (kinds include notification, sms, media, screen, notify-button, ble, sensor:<name>). Run it in the background or a loop for an assistant that reacts.
- Screen of other apps (accessibility): `phone screen` (foreground app and visible text with bounds), `phone screen tap <x> <y>`, `tap-text <text> [--force]`, `type <text>` (into the focused field), `swipe <x1> <y1> <x2> <y2> [ms]`, `pinch <cx> <cy> <startSpan> <endSpan> [ms]`, `gesture <json-file-or-inline>` (sampled multi-pointer paths), `scroll up|down` (where nothing says it scrolls: a swipe through the middle, and whether that moved anything), `key back|home|recents|notifications|quick|lock|enter`.
- Named task gesture files live at `~/tasks/<slug>/gestures/step-<n>.json`; prefer them over simple swipe/pinch fallbacks. The launcher runs a prior verified replay itself and hands it back to the agent on a failed screen expectation or password step.
- **Read and use a screen by labels** (the first choice, also for agents that can't see pictures): `phone screen labels` prints one line per tappable thing, e.g. `XD  button "Send"  px 980,2210  grid 907,921  id send_btn`, with its state (`[on]`, `[checked]`, `[disabled]`), and the text to read in reading order: `│ are you coming tonight?  2:14 PM`, indented under the label it is in. One call gives a whole chat or page; no screenshot needed. In a chat `(right)` marks what stands at the right edge, normally what the user sent. Act with the label or its name:
  - `phone screen tap XD` or `phone screen tap "Send"`, `phone screen long-press XD`, `phone screen type XD "text"` (replaces the field's text; `--enter` presses Go/Search/Send after; on something that only opens a text field, like a search bar, it taps it, types into the field that opens and says which), `phone screen scroll XD up|down` (a scroll area or anything in it).
  - A name may be part of it (any case: exact, then beginning, then containing, then all the words). It says what it acted on. If it fits several things nothing is done, they are listed with their labels, exit 2: use one of those.
  - A plain name means the row or button. A person's picture is a label of its own (`avatar (Nora)`, `avatar "Nora picture"`): tap it by code or as `"Nora avatar"` (their profile or story; in Gmail it selects the mail).
  - `item "..." (text)`: a row the app doesn't mark as tappable (Snapchat chats); it is tapped by touch, and so is any other text you name: `tapped text "Music" (not marked tappable) at x,y`. A Snapchat row that would open a received snap is refused, as that uses the snap up: `--force` only if the user wants it opened.
  - `(maybe behind)`: something seems to be drawn over it; check before relying on it.
  - Each one waits until the screen has settled and prints how that ended and the change: `+` new labels and text, `-` gone, `~` changed (`~ FK switch "Wi-Fi" [off] -> [on]`). **Never sleep after a tap, and don't read the labels again: the reply is the screen after it.** `--quiet` skips the wait and the change.
  - Something slow (a chat or page loading, a reply): add `--until-text "X"` or `--until-gone "X"` `[--timeout <sec, default 10, max 120>]` to the tap/type/scroll; it returns as soon as that holds, exit 3 if it didn't in time. `still loading`, `still moving after 1.5 s at x1,y1-x2,y2` or `a part of the screen is empty` say that it wasn't at rest: wait for a text you expect, not for seconds.
  - A label is the same at every visit of the screen, also after a restart: **reuse the codes** you know (and may note them in a lesson). `XD is no longer on screen`: the screen moved on. `XD is ... now (it was ...)`: nothing was done, it is something else than you were told.
  - Things that read the same are told apart by the words above them: `item "Make larger" (Font size)`; `tap "Make larger (Font size)"` takes that one.
  - Videos and the camera: `VD  video "Reel by ..." [playing] (tap middle pauses/plays)`, with the caption and counts under it. Tapping it reports `video paused` or `video playing`. A button over a playing video settles without waiting for the video: `settled (ignored moving video x1,y1-x2,y2)`. The same goes for a small spot that was already changing by itself: `ignored ticking spot`.
  - `popup open` in the first line: a menu, dialog or tip is in front. Its labels come first; what shows beside it is under `-- behind the popup --` (as last read), and acting on one of those closes the popup with Back first. If that page wasn't read before, only its words are given (`text beside the popup`); close the popup (`phone screen key back`) to get its labels.
  - `(screen still moving)`: read in the middle of an animation or a game; places may be off already. `(still loading: ...)`: a spinner or "Loading" is showing.
  - `│ (ocr) ...` is text read off a drawn part of the screen (a chat drawn as a picture, the subject of a mail under its row); `phone screen tap "some of its words"` taps it. `(ocr)` and `(shape)` labels, listed last under `-- read off the picture --`, are for screens that tell nothing themselves (games, drawings, some web pages): places and words are approximate, a shape is an icon without words, and they are tapped at their centre. If you can see images, `phone screen labels --image [path]` writes the screenshot with every label drawn on it; use it when words aren't enough to tell which is which.
  - `--all`: uncut texts, all text lines (else 60), all shapes (else the 15 most button-like), a menu's dividers, keyboard keys and system bars. `--no-text`: only the labels. `phone --json screen labels` for scripts. `px` is what `phone screen tap X Y` takes, `grid` what `tapn X Y` takes.
  - Follow a screen live as text: `phone screen watch --labels [--timeout 60] [--until-text X|--until-change|...]` prints label changes and new text as they happen.
- Tap something by name: `tapon "<what>"` (e.g. `tapon "Saved Messages"`) does it in one call: a screen element with those words, else a vision model on a screenshot; `--dry` only finds it. On a screen unchanged since your last action it answers from a snapshot in ~0.1 s. It waits for the screen to settle after the tap and prints the new screen; exit 3 with a warning means it probably opened the wrong thing: go back and retry. `phone screen size` is the screen in pixels; `tapn X Y` taps a 0-1000 grid point; `phone screen settle [max_ms]` waits until the screen stops changing; `phone screen gen` is a counter that moves when the screen changes.
- Screenshot: `phone screenshot [path]` writes a PNG (or JPEG/WebP for a .jpg/.webp path: smaller and faster), including the `phone ask` question bubble if it is visible. Screenshots are scaled (half size by default): positions read off one are not `phone screen tap` pixels.
- Watch the screen: `phone screen watch [--until-change] [--until-text "X"] [--until-gone "X"] [--until-still <sec>] [--timeout <sec, default 60, max 600>] [--fps 2] [--sheet N] [--out DIR] [--scale 0.5] [--labels]` blocks until it happens, then prints one line: reason (changed / text appeared / text gone / still / timeout), seconds, a frame (JPEG under /tmp/phone-watch/), the app and the screen's words. With no `--until-*` it returns on the first real change (the status bar clock and the launcher's own pill don't count). Exit 0 when it happened, 3 on timeout, 4 when stopped, 5 if the screen went off. Text conditions read the screen's text, no model, so they react fast; a shell loop can act on them: `phone screen watch --until-text "Skip" --timeout 120 && phone screen tap-text "Skip"`. When waiting for something (a page, a download, a reply, an ad), prefer this over repeated screenshots. For a video or game, add `--sheet 6`: it also writes a contact sheet of the last frames (labelled +seconds) so one image shows the motion. Start one yourself only when the task needs it (waiting for something to appear or finish, following a video or game), and stop it when done (`phone screen watch stop`); never leave one running or use it as a background watcher. One watch at a time (a new one stops the old); it only runs while the command runs, ends at its --timeout, and stops if the screen turns off.
- Show the user something: do the work in Linux, then use `phone show`. It is one scrolling Markdown canvas; every call appends, `--new` starts fresh, `--title` sets the title, and `--caption` labels the item before it. Consecutive images in one call form a swipe gallery. A `.md` file renders Markdown: `![caption](path-or-url)` embeds images, and a link alone on a line to a video file, stream (HLS `.m3u8`, DASH `.mpd`, `.mp4`, `.webm`) or video page (YouTube etc.) becomes a player. Use `https`; plain `http` plays only from private addresses (LAN 10/8, 172.16/12, 192.168/16, Tailscale 100.64/10, link-local, localhost), e.g. a LAN camera's HLS. RTSP isn't supported: serve HLS (MediaMTX does). Video links stream and are never downloaded; the reply says `video streaming` and the canvas shows an error in place of the player if the link is refused or doesn't load within 20 s (check with `phone show --snapshot`). PDFs show as pages. Limits: images 20 MB, local video 100 MB, PDF 50 MB/40 pages. For a rich answer, prefer writing one Markdown file with embedded images/videos and `phone show --new answer.md`; append more later with another `phone show` call. “Show me” means work in Linux, then show. Save files with the right extension.
- Media: `phone media [status|play|pause|toggle|next|prev|seek <ms>]`.
- Place and network: `phone location`, `phone wifi [status|scan]`, `phone signal`.
- Bluetooth: `phone bt [status|paired|scan]`; BLE devices: `phone ble scan|connect|services|read|write|notify|disconnect|list` (notify values arrive as `ble` events).
- Senses and voice: `phone sensors`, `phone sensor <name>`, `phone say <text>`, `phone listen`, `phone photo [back|front] <path>`, `phone record <secs> <path>`.
- Voice mode: `phone voice off` ends the launcher's voice mode (prints `voice is off` if it wasn't on), `phone voice status` prints on/off. When asked to make a call while voice is on (`phone call`, dialing, WhatsApp or other app calls), run `phone voice off` right before placing it so the call gets the mic and speaker (`phone call` also does this itself).
- Phone settings: `phone volume ...`, `phone dnd ...`, `phone brightness ...`, `phone alarm <HH:MM> [label]`, `phone timer <secs> [label]`, `phone calendar [days]`, `phone calendar add ...`, `phone usage [hours]`.
- Everyday: `phone notify <title> [text] [--button <label>]...` (button taps arrive as notify-button events), `phone open <url-or-path>`, `phone share <text>|--file <path>`, `phone clip [set <text>]`, `phone apps`, `phone launch <app>`, `phone uninstall <app>` (opens Android's uninstall confirmation for the user to confirm; it refuses the launcher itself), `phone battery`, `phone vibrate [ms]`, `phone torch on|off`, `phone info`.

## Showing the user an image or text
`phone show` puts the canvas in the launcher's agent bar when the launcher is open, otherwise in a card over the app they are using. It returns `shown` straight away; it doesn't wait for them. Do not screenshot the screen to verify a show; `shown` is the confirmation. In voice mode, say only that it is on the screen.
- `phone show shot.png` (PNG, JPEG, WebP or GIF, up to 20 MB; the kind is read from the file's contents, not its name)
- `phone show notes.txt` or `phone show --text "The build passed: 12 tests, 0 failures"` (text over 200 KB is cut, with a note)
- `ls -l /sdcard/Download | phone show --title "Downloads"`
Example: asked "show me what's on my computer", take a screenshot on that computer, copy the file here, then `phone show screen.png --title "Computer screen"`. Use it for anything easier to see than to hear or read in a short reply: a screenshot, a photo, a diagram, a table, a long answer.

phone ask is only for questions to the user, never for displaying results. On the launcher home screen, questions appear inline in the conversation, not in a bubble. In voice mode, ask briefly; after showing something, say only that it is on the screen.

## Inbox: messages between agents
Another agent (on one of the user's computers, reaching this Linux over ssh) can hand a message to the phone's home agent, which tells the user and, if needed, asks them and returns the answer:

`ssh phone 'phone inbox "Build done, 2 tests failing" --from workhost --need "Fix now or leave for tomorrow?" --options "Fix now,Tomorrow" --wait'`

- The text is the news in a sentence or two, readable without your context. Without `--need` it is only news; with it the user is asked (`--options "A,B"` for choices, else they type an answer). `--from` names you (default: the ssh client's address). `--urgent` notifies and vibrates at once; keep it for what can't wait.
- `--wait [seconds]` (default 1800) prints the answer. Exit 3: no answer in time (it can still come), 4: the user declined. The wait goes on through a launcher restart.
- Without `--wait` it prints the message id; later `phone inbox status <id>` prints `pending` or the answer (exit 4: declined; news: `delivered`).
- If the phone's agent can't take it, the launcher notifies and asks the user itself, so a message is never lost.
- On the phone's side (the home agent, in a turn that starts with `[Inbox message #N ...]`): only relay it. `phone notify`, then `phone ask ... --inbox N` if it needs something, then `phone inbox reply N "<answer>"`. `phone inbox list` shows the messages.

## Calling the user
Any agent, here or over ssh, can ring the phone and talk with the user. You write text; the phone speaks it, and prints what they say:

```
ssh phone 'phone talk "Hi, the build is done but two tests fail. Fix them now?" --caller-id "Shop API worker"'
yes, and tell me what broke
ssh phone 'phone talk say "A date format. I will fix it and call it done. Anything else?"'
no that is all
ssh phone 'phone talk end "Bye."'
```

- `--caller-id` is required: it is what the user sees while it rings. Name yourself by your job or project, so they know which agent it is ("Terminal Launcher worker", not "agent" or "claude"; 40 characters at most), the same way each time.
- Start with who you are and why, in a sentence. Then one or two short spoken sentences at a time, no markdown, paths or code, and be quick: do long work after the call.
- `phone talk "..."` rings for 40 s (`--ring <seconds>`), then waits for the first answer. `talk say` speaks and waits for the next one (`--no-wait`: only speaks), `talk listen` waits again, `talk status` tells whether a call is on.
- Exit codes: 3 no answer (they see a missed call), 4 declined, 5 hung up or over, 6 not said (below), 7 nothing said in 90 s and the call is still on, 1 busy or an error. After 3, 4 or 5 don't ring again unless asked; leave a `phone inbox` message.
- Over ssh, keep one connection open for the whole call, or every reply waits for a new login (often 1 to 3 seconds). Add these to each `ssh` above, also the first: `-o ControlMaster=auto -o ControlPersist=10m -o ControlPath=~/.ssh/cm-%C`. Reply at once, without other tool calls in between.
- Exit 6 from `talk say` or `talk end "..."`: your line was NOT spoken, because the user had said something more before it; that is printed. Answer it and what you wanted to say in one new line.
- The first thing you get may be only the "hello" they said while picking up: go on with your question. If their words don't answer your question, ask again instead of guessing, and don't end the call before your last question is answered.
- Always end the call. Without a word from you for 3 minutes after they spoke, the phone ends it.
- Call when the user asked for it or it is urgent; otherwise `phone inbox`. It rings and vibrates as the phone is set, silently in do not disturb.

## Images and feedback

For an image answer, fetch candidates, make and inspect a contact sheet (web images "query" --sheet or imgcheck), then remove off-topic files before showing them. Use web wiki-image for Wikipedia/Wikimedia pictures. web images already searches Wikimedia Commons (real photos first) and Bing together and prints each file's source; use --source commons|bing to pick one, and don't call the Commons API yourself. Safe search is WEB_SAFESEARCH=strict|moderate|off (env or ~/.config/terminal-launcher/web.conf, default moderate). Phone show prints ok or FAILED for each item: repair failed items instead of screenshotting; use phone show --snapshot out.png only for a necessary visual check.

Long earlier tool output may be a stub with a path under ~/.agent-history/; read that file instead of rerunning work. Report launcher/tool bugs or ideas with feedback "what happened, what you expected" --file <log-or-screenshot>.

## Files
The phone's storage is at `/sdcard` (also `/storage/emulated/0`). Paths given to `phone` (photo, record, open, share) can be any path in this Linux; the launcher maps them.

### Troubleshooting
Flutter build/layout errors are retained in `/root/.cache/launcher-errors.log`
(the newest roughly 200 KB). Read this file when the launcher shows an error
box or previously showed a blank grey screen.

## Limits Android sets for every app
It can't switch wifi on or off itself (`phone wifi on|off` opens the phone's switch), can't turn Bluetooth off itself, has no root, and can't read other apps' private data. Camera and microphone work while the launcher is on screen (it is, when this terminal is open).
