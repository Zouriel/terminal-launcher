# Terminal Launcher

**Terminal Launcher is an Android home screen that works like a terminal.** It has a real Arch Linux inside, and an AI agent that can use your phone for you.

You type on your home screen. A command runs, an app opens, or the agent takes your request in plain words and does it.

<p align="center">
  <img src="docs/media/hero.gif" width="300" alt="A request typed on the home screen. The agent answers with a page of northern lights photos that you swipe through.">
  <br>
  <sub><a href="docs/media/hero.mp4">▶ Watch as video</a></sub>
</p>

<table>
  <tr>
    <td align="center"><img src="docs/media/home.png" width="190" alt="Home screen with clock, calendar, notice strip and a short agent reply"><br><sub>Home screen</sub></td>
    <td align="center"><img src="docs/media/canvas.png" width="190" alt="The agent's answer as a page with text and a photo gallery"><br><sub>Agent answers</sub></td>
    <td align="center"><img src="docs/media/history.png" width="190" alt="The history list, each entry with its time"><br><sub>History</sub></td>
    <td align="center"><img src="docs/media/linux.png" width="190" alt="A Linux tab after installing and running fastfetch"><br><sub>Linux in a tab</sub></td>
  </tr>
</table>

<p align="center">
  <a href="https://github.com/Zouriel/terminal-launcher/releases/latest"><b>Download the latest version</b></a>
  ·
  <a href="#install">Install</a>
  ·
  <a href="#build-from-source">Build from source</a>
</p>

A few words used below:

- **Agent**: an AI assistant that can run commands and use apps for you. You pick which one (Claude, Codex, Gemini, Grok, an API key, or a model on your own computer).
- **Linux tab**: a terminal running Arch Linux, a full Linux system, inside the app. No root needed.
- **Canvas**: a page the agent shows you, with text, photos, videos or PDFs.

## What you can do

### Home screen

- **Clock and calendar** at the top, and how much RAM, CPU and storage your phone is using.
- **Notice strip.** New messages and finished scheduled tasks show in a small strip under the calendar. Tap one and it flies into the dot rail and opens. Swipe it sideways to mark it read.
- **Dot rail and history.** Each dot above the prompt is a page: home or a Linux tab. Long-press the rail to see the history. Every entry shows when it happened (`14:06` today, `17 Dec 14:06` earlier). Tap one to open it again, pictures included.
- **Find and open apps.** Type a few letters. Matching apps and commands appear as you type (spelling mistakes and Arabic names work too). `apps` lists them all, `home add <app>` pins one to the home screen, `hide <app>` hides one.
- **Make it yours.** Pick an accent colour, a theme (cocoa, midnight or graphite), a font, a wallpaper, a 12 or 24 hour clock, and your own banner text. Open the gear icon, or type `accent blue`, `theme midnight`, `bg image`, `banner HELLO`. You can also set the lock screen wallpaper.

<table>
  <tr>
    <td align="center"><img src="docs/media/notice.gif" width="190" alt="Tapping a notice in the strip: it flies into the dot rail and opens"><br><sub>Notice strip · <a href="docs/media/notice.mp4">▶ video</a></sub></td>
    <td align="center"><img src="docs/media/search.png" width="190" alt="Typing 'ca' shows the Calendar, Camera and Contacts apps and matching commands"><br><sub>App search</sub></td>
    <td align="center"><img src="docs/media/colours.png" width="190" alt="The colours panel: accent colour and theme"><br><sub>Colours</sub></td>
    <td align="center"><img src="docs/media/home-blue.png" width="190" alt="The home screen with a blue accent, the midnight theme and a blue wallpaper"><br><sub>Another look</sub></td>
  </tr>
</table>

### Linux in a tab

Tap the terminal icon at the top right to open a Linux tab. You get Arch Linux with the fish shell and `pacman`, Arch's package manager. Install programs with `pacman -S <name>`. Phones get Arch Linux ARM; emulators and x86 Chromebooks get Arch Linux.

From Linux, the `phone` command reaches the phone: notifications, texts, calls, the screen, the camera, files and more. Type `phone help` for the list. Your phone's shared storage is at `/sdcard`.

<p align="center">
  <img src="docs/media/linux.gif" width="300" alt="In a Linux tab: pacman -S fastfetch installs it, then fastfetch shows the Arch logo and system details">
  <br>
  <sub><a href="docs/media/linux.mp4">▶ Watch as video</a></sub>
</p>

### The agent

Type anything that isn't a command, for example "show me pictures of the northern lights", and the agent takes it. (`ask <text>` always goes to the agent, even if it starts like a command.)

- **Pick your agent.** Log in to Claude Code, Codex, Antigravity (Gemini) or Grok Build with your own account. Or add an API profile: Anthropic, OpenAI, or any OpenAI-compatible service, such as OpenRouter, Groq, or Ollama and LM Studio running on your own computer. You can even add your own command as an agent. Switch with one tap, or `agent profile <name>`.
- **It uses your phone like you do.** It reads the screen, taps, types and scrolls, opens apps, and reads notifications and texts. It can watch the screen while it waits for something to load or finish.
- **It shows you things.** Answers that are easier to see appear as a canvas: text, swipeable photo galleries, videos (YouTube links too), and PDF pages. You can copy, save and share them, and they stay in the history.
- **It asks when it needs you.** On the home screen the question appears in the conversation. Over other apps it pops up as a small bubble. It asks before deleting, paying or messaging someone new, unless that is exactly what you asked for.
- **Show it a photo.** Tap the camera button: take a photo or choose one from your gallery, add a caption, and send.
- **Talk to it.** Tap the mic for voice. With the launcher set as your phone's assistant app (`voice trigger on` explains how), a long press on the side button opens the agent over any app. End a spoken request with "…, over" and voice turns off after the reply.
- **Schedule it.** In Settings → agent, schedule a task or a prompt for once, every day, weekdays, or chosen days. Or record a named task while you do it once, then run it again by name. Scheduled work runs even when the phone is locked.
- **It remembers.** Say "remember that I prefer metric units" and it writes that to `~/memory/about-me.md`. When it works out how to do something in an app, it writes the steps to `~/phone-lessons/<app>.md` and goes straight there next time. Both are plain text files you can read and edit.
- **Messages from your other agents.** An agent on your computer can reach you through the phone with `phone inbox` over ssh, for example `ssh my-phone 'phone inbox "Build done" --need "Deploy now?" --options "Yes,No" --wait'`. The message shows in the notice strip, and your answer goes back to that agent.
- **Your agents can call you.** `phone talk "The build is done. Ship it?" --caller-id "Shop API worker"` makes the phone ring and vibrate like a real call, over the lock screen too, and shows which agent it is. Answer, and you talk: what the agent writes is spoken with your voice server (or the phone's own voice), and what you say goes back to it as text. With the [Workbook](#add-on-workbook) add-on, calls come through that app instead.
- **Long jobs don't block it.** A request that takes more than a few seconds goes on with a background helper. You can ask for something else meanwhile, and the result comes when it is done.

<table>
  <tr>
    <td align="center"><img src="docs/media/ask.png" width="190" alt="The agent asks: delete the 14 files in Downloads older than 3 months? with Delete them and Keep them buttons"><br><sub>It asks first</sub></td>
    <td align="center"><img src="docs/media/pill.png" width="190" alt="The agent pill open over the Clock app: agent ready, ask the agent"><br><sub>Over any app</sub></td>
    <td align="center"><img src="docs/media/camera-menu.png" width="190" alt="The camera button menu: Take photo or Choose from gallery"><br><sub>Camera button</sub></td>
    <td align="center"><img src="docs/media/caption.png" width="190" alt="A gallery photo of sunflowers with the caption 'what flower is this?' ready to send"><br><sub>Photo with a caption</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/media/agent-settings.png" width="190" alt="Agent settings: API profiles and the Claude Code, Codex, Antigravity and Grok Build agents"><br><sub>Choose an agent</sub></td>
    <td align="center"><img src="docs/media/schedules.png" width="190" alt="Schedules: a daily 'battery check' task with its last result"><br><sub>Schedules</sub></td>
    <td align="center"><img src="docs/media/reels.png" width="190" alt="Reels blocking switches for Instagram, Snapchat, TikTok, YouTube and Facebook"><br><sub>Block reels</sub></td>
    <td align="center"><img src="docs/media/puzzle.png" width="190" alt="The unblock puzzle: solve 3 sums in a row to turn the block off"><br><sub>Unblock puzzle</sub></td>
  </tr>
</table>

### Add-on: Workbook

[**Workbook**](https://github.com/Zouriel/workbook) is a separate app that lists every agent session you run, on your phone and on your computers, and lets you text or call each one, also while it works. Install it from [its releases](https://github.com/Zouriel/workbook/releases/latest) and a notebook button appears at the top of the home screen. Tap it, then **Add**: the sessions on this phone are listed from then on. The launcher works the same without it.

### Focus: block reels

Turn on reels blocking for Instagram and Snapchat in Settings → reels, or with `reels instagram block`. For TikTok, YouTube and Facebook, open the reels screen, pull down Quick Settings and tap **Block this screen**. To turn a block off, you first solve three small puzzles in a row. One wrong answer starts the count again.

### Updates

The launcher checks GitHub for a new version when it opens and once a day. When there is one, **Update available** shows in the strip and as a notification. Tap it: the app downloads the update, checks it against the release's checksums, and opens Android's install screen. After the update, the release notes open as a **What's new** page. You can also type `update`, `update install` or `update notes`.

<table>
  <tr>
    <td align="center"><img src="docs/media/update-strip.png" width="190" alt="'Update available: 1.10.58' in the notice strip"><br><sub>Update available</sub></td>
    <td align="center"><img src="docs/media/whats-new.png" width="190" alt="The What's new page after updating"><br><sub>What's new</sub></td>
  </tr>
</table>

### Handy commands

| Type | What it does |
| --- | --- |
| `help` or `help <command>` | Lists the built-in commands |
| `start <app>` | Opens an app (typing part of its name and tapping it works too) |
| `uninstall <app>` | Opens Android's uninstall screen for that app. It never uninstalls the launcher itself |
| `call <name or number>`, `sms <name>` | Calls or texts someone |
| `music pause`, `music next` | Controls what's playing |
| `permissions` | Shows which permissions are missing |
| `notices`, `notices clear` | Lists new notices, or marks them all read |
| `agent` | Shows the agent in use. `agent login`, `agent use <name>`, `agent new` |
| `ls`, `cd`, `cp`, `mv`, `rm`, `find`, `open` | Work with your phone's files |
| `alias <name> = <command>` | Makes a shortcut |
| `/clear` | Starts a new conversation with the agent |

## Install

1. **Download** `terminal-launcher-<version>-arm64.apk` from the [latest release](https://github.com/Zouriel/terminal-launcher/releases/latest). An APK is an Android app file. Almost every phone needs `arm64`; the `x86_64` file is for emulators and x86 Chromebooks.
2. **Allow the install.** Open the file. If Android asks, let your browser or file app **install unknown apps**. If Google Play Protect blocks it, open the Play Store, tap your profile picture → **Play Protect** → the gear, turn off **Scan apps with Play Protect** for the install, then turn it back on.
3. **Open Terminal Launcher.**
4. **Set up Linux.** Tap the terminal icon at the top right to open a Linux tab (or type `setup`). The first time, it downloads Arch Linux once: about 156 MB on a phone (111 MB on x86_64). Use Wi‑Fi. The agent needs this too.
5. **Make it your home screen.** Press the home button and pick **Terminal Launcher**, then **Always**. If Android doesn't ask, go to Settings → Apps → Default apps → Home app.
6. **Log in to an agent.** Type `agent login` (or open the gear → agent) and sign in with your own account, or add an API profile with your key.
7. **Give it permissions when asked.** Type `permissions` to see what is missing, `permissions <name>` to open one, or `permissions all` to ask for them all. On Android 13 and later, first allow restricted settings: Settings → Apps → Terminal Launcher → ⋮ → **Allow restricted settings**. Otherwise Android greys out accessibility.

That's it. Type a request on the home screen.

**Updates:** the app tells you when a new version is out and updates itself (see [Updates](#updates)). **Never uninstall it to update:** uninstalling deletes its Linux and everything in it.

<details>
<summary><b>What each permission is for</b></summary>

| Permission | What it's for |
| --- | --- |
| `accessibility` | The agent reads and taps the screen. Also powers reels blocking and the question bubble |
| `overlay` | The agent pill and the question bubble over other apps |
| `battery` | No battery limits, so Linux and the agent keep running with the screen off |
| `files` | All files access, for the file commands and for sharing files with Linux |
| `music` | Notification access: read and answer notifications, media controls |
| `phone`, `contacts`, `call log`, `sms` | Calls and texts |
| `location`, `mic`, `camera`, `gallery`, `calendar`, `wifi`, `bluetooth` | The matching `phone` commands and voice |
| `dnd`, `settings`, `usage` | Do not disturb, brightness and screen settings, app usage |
| `home` | Keeps Terminal Launcher as your home app |

The agent can only do what these permissions allow. If it says it can't do something, run `permissions` and grant what is missing.

**Hands-free unlock (optional).** `phone unlock` turns the screen on and swipes the lock away when your phone trusts you, for example with Smart Lock and a connected watch (Settings → Lock screen → Smart Lock). Otherwise it asks you to unlock. It never stores or types your PIN.

</details>

## Build from source

You need Flutter 3.47.x (Dart 3.13.5 or later), JDK 21 and the Android SDK. The app supports Android 8.0 (API 26) and later on arm64 or x86_64 (minSdk 26, targetSdk 35).

```sh
git clone --recurse-submodules https://github.com/Zouriel/terminal-launcher.git
cd terminal-launcher
flutter pub get
flutter run
```

In an existing checkout, fetch the SDK submodule first: `git submodule update --init --recursive`.

## Build and test

Build a debug APK:

```sh
flutter build apk --debug
```

To use your own Linux image (rootfs) release, pass both `--dart-define=TL_ROOTFS_URL=...` and `--dart-define=TL_ROOTFS_SHA256=...` to the build. See [Rootfs releases](docs/ROOTFS.md).

Run the checks before contributing:

```sh
flutter analyze
flutter test
```

## Release signing

Debug builds don't need a signing key. A release build reads `~/.config/terminal-launcher/key.properties`, unless `TL_KEY_PROPERTIES` names another file. Copy [`key.properties.example`](key.properties.example) somewhere outside this repository, fill in its four values, then build:

```sh
export TL_KEY_PROPERTIES=/absolute/path/to/key.properties
flutter build apk --release --split-per-abi --target-platform android-arm64,android-x64
```

Never commit a keystore or a filled-in properties file.

## Permissions and privacy

Terminal Launcher asks for Android permissions only for the features that use them. The `phone` bridge between Linux and Android listens only on the device itself and uses a fresh token for each session.

The app connects to the internet to download the Linux image once (checked against its SHA-256), to check GitHub Releases for updates, and to reach the agent or voice provider you choose. What you send to an agent goes to that provider under its terms. Read [PRIVACY.md](PRIVACY.md) for the details.

## What it includes

The first time you open a Linux tab, the app downloads a verified Arch Linux root filesystem (the "rootfs", the files of a whole Linux system): Arch Linux ARM on arm64, Arch Linux on x86_64. It runs it with [PRoot](https://github.com/termux/proot), which lets a normal Android app start Linux without rooting the phone.

- The Linux runtime lives in [`packages/`](packages), the [`Zouriel/asl-sdk`](https://github.com/Zouriel/asl-sdk) submodule. It installs the rootfs, checks its checksum and starts the terminals.
- The rootfs download URLs and SHA-256 checksums are in [`lib/core/bootstrap.dart`](lib/core/bootstrap.dart). [docs/ROOTFS.md](docs/ROOTFS.md) explains how to build a new one.
- The APK ships the native libraries PRoot (GPL-2.0-only), talloc (LGPL-3.0-or-later) and libandroid-shmem (BSD-3-Clause), built by Termux. [`packages/NOTICE`](packages/NOTICE) lists the exact upstream source tags, archives and commits for each file (the corresponding source), and a script that reproduces them byte for byte.
- Other third-party parts (xterm.js, fonts, keyring data, the rootfs packages) are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

More docs: [voice server protocol](docs/voice-server-protocol.md), [SDK design](docs/asl-sdk-design.md), [UI spec](docs/figma-spec.md).

The wallpaper in these screenshots is [docs/media/wallpaper.png](docs/media/wallpaper.png), with its [SVG source](docs/media/wallpaper.svg) alongside, under the project licence. The photos shown inside the app are public-domain images from Wikimedia Commons (U.S. Air Force photos of the aurora over Alaska, and a sunflower field).

## Contributing and security

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to contribute and [SECURITY.md](SECURITY.md) to report a vulnerability privately.

## License

Copyright 2026 Zouriel. Terminal Launcher is licensed under [Apache-2.0](LICENSE). Third-party material is listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); the SDK's native-library notice is in [`packages/NOTICE`](packages/NOTICE).
