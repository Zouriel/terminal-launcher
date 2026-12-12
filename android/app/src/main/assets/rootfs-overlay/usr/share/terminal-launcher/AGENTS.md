# This Linux is on the user's phone

This Arch Linux runs inside Terminal Launcher on the user's Android phone. The
`phone` command reaches the phone itself: its apps and their screens (Snapchat,
WhatsApp, Instagram and the rest), notifications, messages, calls, contacts,
media, settings and sensors.

`phone screenshot [path]` writes a screen PNG; “the question bubble” means `phone ask`.
To show the user an image or text (a screenshot, a file, a long answer), use `phone show <file>` or `phone show --text "..."`.

The launcher installs the current global rules at
`/usr/share/terminal-launcher/rules.md`; follow those for phone tasks and memory.
For an uncommon phone command, read the phone skill
(`/usr/share/terminal-launcher/skills/phone/SKILL.md`) or run `phone help`.

Lessons: `~/phone-lessons/` has one file per app with the exact steps that worked
before. Read the app's file before a phone task and follow it. After a task you had to
work out, write or update its lesson there (the skill's "Lessons" section says how).
The `phone` reminder makes writing that lesson part of finishing an app task.

(Kept up to date by Terminal Launcher. To use your own instructions here,
replace this link with your own AGENTS.md; the launcher won't touch it.)
