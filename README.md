# Terminal Launcher

Terminal Launcher is an Android home-screen app with a terminal and an Arch Linux environment. It is for people who want a terminal-first launcher on an arm64 or x86_64 Android device.

## Features

- Start Android apps by typing their names with fuzzy search, including Arabic-aware matching.
- Use `apps` to browse installed apps, and configure two quick-launch buttons for apps, the camera, or the assistant.
- View calendar and clock widgets, with 12-hour or 24-hour clock display.
- Create aliases and customise accent colour, font, banner, glitch effect, and wallpapers.
- Set the lock-screen wallpaper from the selected launcher wallpaper or a photo, without changing the home wallpaper.
- Browse files with `ls`, `cd`, `cp`, `mv`, `rm`, and `find`, plus related file commands.
- Open Linux tabs with a full Arch Linux shell, including fish and the `pacman` package manager. Arm64 phones get Arch Linux ARM. x86_64 devices, such as the Android emulator and x86 Chromebooks, get Arch Linux.
- Use the `phone` command bridge from Linux to selected Android features.
- Optionally use coding and voice agents (`claude`, `codex`, or `agy`) through `agent`, `ask`, and `voice`.
- Agents that remember you and learn your phone as they work. See [Agents that learn your phone](#agents-that-learn-your-phone).
- Record reusable named phone tasks and schedule named tasks or prompts to run at an exact time, including while the phone is locked.
- Block reels in Snapchat and Instagram with `reels`, and teach it the reels screens of TikTok, YouTube and Facebook with the **Block this screen** quick-settings tile. This requires Android accessibility access.

## Agents that learn your phone

Log in to an agent (`claude`, `codex` or `agy`) once. After that, type a request on the home screen in plain words and the agent does it on your phone. For example: "text Sara I'm running late", "what did my last SMS say", or "turn on do not disturb". Anything that isn't a launcher command goes to the agent. `voice` lets you talk to it instead.

The agent uses the `phone` command to work your phone like you would. It reads the screen, taps, types, scrolls, opens apps, and reads notifications and texts.

It also gets better the more you use it:

- **It can learn and schedule routines.** In **Settings → Agent**, record a named task while you perform it once, then run it from the home bar (with variable values such as an amount). Schedule a named task or a free prompt for once, daily, weekdays, or selected weekly days. Scheduled work wakes the phone and asks you to unlock only when a screen step needs it.

- **It remembers you.** Say "remember that Sara is my sister" and it saves that to `~/memory/about-me.md`. Every agent reads this file on every turn, so it doesn't forget between conversations.
- **It learns your apps.** When it works out how to do something in an app, `phone` reminds it to write the steps to `~/phone-lessons/<app>.md`. Next time it reads that lesson first and goes straight there. Starter lessons for texts, notifications, links, web forms and settings are included.
- **It is careful.** If a form needs details, it asks for all of them in one question. It never sends, posts, pays or deletes without a clear yes.
- **It asks you on screen.** When it needs you mid-task, a glowing sparkle bubble pops up over whatever app is open. You can drag it anywhere. Tap it to pick an option, type an answer, or see "BML needs your fingerprint". If you don't answer within a minute, the phone rings until you touch it. In voice mode, the question is also spoken and you can answer out loud.
- **It finds photos with you.** It shows a strip of your recent photos in the bubble: scroll, tap one and press **Use this**, or **Browse all photos** to open your whole gallery. In voice mode it shows one guess at a time, and you say yes, or no plus a description ("the one with the blue car"), until it finds the right one.
- **It can wake and unlock the phone.** `phone unlock` turns the screen on and swipes the lock away when your phone trusts you, for example with Smart Lock and a connected watch. Otherwise it asks you to unlock through the bubble and continues the moment you do. It never stores or types your PIN.

Your memory and lessons are plain text files in Linux. You can read or edit them, and app updates never overwrite them.

## Install on your phone

1. **Download the APK** from the [latest release](https://github.com/Zouriel/terminal-launcher/releases/latest). Pick `arm64` for almost all phones, or `x86_64` for the emulator and x86 Chromebooks.
2. **Pause Google Play Protect.** Play Protect often blocks or removes apps that aren't from the Play Store. Open the **Play Store**, tap your profile picture, then **Play Protect**, the settings gear, and turn off **Scan apps with Play Protect**. You can turn it back on after installing.
3. **Install it.** Open the APK. If Android asks, allow your browser or file app to **install unknown apps**. Updates install over the old version and keep your data, so never uninstall to update.
4. **Make it your home screen.** Press the home button and choose **Terminal Launcher**, then **Always**.
5. **Allow restricted settings** (Android 13 and later). Android greys out accessibility for apps installed from an APK. Go to **Settings > Apps > Terminal Launcher**, tap the **⋮** menu, then **Allow restricted settings**.
6. **Give it every permission.** In the launcher, type `permissions` to see what is still missing. Then type `permissions <name>` to open each setting, for example `permissions accessibility`. Grant them all:
   - `accessibility`: lets agents read and tap the screen, and powers the reels blocker and the question bubble.
   - `battery`: no battery limits, so Linux and agents keep running with the screen off.
   - `files`: all files access, for the file commands and sharing files with Linux.
   - `music`: notification access, for reading and replying to notifications and media controls.
   - `phone`, `contacts`, `call log`, `sms`: calls and texts.
   - `location`, `mic`, `camera`, `gallery`, `calendar`, `wifi`, `bluetooth`: the matching `phone` commands and voice (`gallery` lets agents look at your photos).
   - `dnd`, `settings`, `usage`: do not disturb, brightness and screen settings, and app usage.
   - `home`: keeps Terminal Launcher as your home app.
7. **Set up Linux.** Open a Linux tab. The first start downloads Arch Linux once (about 150 MB), so use Wi-Fi.
8. **Hands-free unlock** (optional). For agents to unlock the phone on their own, add a trusted device such as your watch under **Settings > Lock screen > Smart Lock** (on Samsung: **Extend Unlock > Trusted devices**).
9. **Log in to an agent** (optional). In a Linux tab, run `claude`, `codex` or `agy` and sign in with your own account. Then type requests on the home screen.

Agents only work as well as the permissions they have. If one says it can't do something, run `permissions` and grant what is missing.

## Build from source

1. Install Flutter 3.47.x (with Dart 3.13.5 or later), JDK 21, and the Android SDK. The app has minSdk 26 and targetSdk 35; use an arm64 or x86_64 device (or emulator) running Android 8.0 (API 26) or later.
2. Clone the app and its SDK submodule.

   ```sh
   git clone --recurse-submodules https://github.com/Zouriel/terminal-launcher.git
   cd terminal-launcher
   flutter pub get
   flutter run
   ```

3. For an existing checkout, initialise the SDK first.

   ```sh
   git submodule update --init --recursive
   flutter pub get
   flutter run
   ```

## Screenshots

<p align="center"><img src="docs/media/tour.gif" width="300" alt="Terminal Launcher tour"></p>
Tour of Terminal Launcher on Android.

[Full video (MP4)](docs/media/tour.mp4)

<table>
<tr>
<td><img src="docs/media/home.png" width="180" alt="Home screen"><br>Home screen</td>
<td><img src="docs/media/help.png" width="180" alt="Built-in commands"><br>Built-in commands</td>
<td><img src="docs/media/apps.png" width="180" alt="App launcher"><br>App launcher</td>
<td><img src="docs/media/accent.png" width="180" alt="Accent colours"><br>Accent colours</td>
<td><img src="docs/media/files.png" width="180" alt="File browser"><br>File browser</td>
</tr>
</table>

### Linux in a tab

On first start the app downloads and sets up Arch Linux once. After that you get fish, `pacman` and the `phone` command.

<p align="center"><img src="docs/media/linux.gif" width="300" alt="Linux tab in Terminal Launcher"></p>

[Full video (MP4)](docs/media/linux.mp4)

<table>
<tr>
<td><img src="docs/media/linux-welcome.png" width="180" alt="Welcome screen"><br>Welcome screen</td>
<td><img src="docs/media/linux-pacman.png" width="180" alt="Installing a package with pacman"><br>Installing a package with pacman</td>
<td><img src="docs/media/linux-sl.png" width="180" alt="Running it"><br>Running it</td>
</tr>
</table>

Install software with `pacman -Syu <name>`. This refreshes the package lists and keeps the system up to date, which Arch needs before installing anything new.

The wallpaper in these screenshots is included at [docs/media/wallpaper.png](docs/media/wallpaper.png), with the SVG source alongside it, under the project licence.

## What it includes

The app downloads a verified Arch Linux root filesystem (rootfs) on first setup (Arch Linux ARM on arm64, Arch Linux on x86_64) and runs it with PRoot. PRoot lets a normal Android app start that Linux environment without rooting the phone.

The reusable runtime lives in [`packages/`](packages), the [`Zouriel/asl-sdk`](https://github.com/Zouriel/asl-sdk) submodule. It installs the rootfs, verifies its checksum, and prepares commands for the terminal. The optional `phone` command connects the Linux environment to selected Android features through a local, token-protected bridge.

The current rootfs release URLs and SHA-256 checksums for each architecture are defined in [`lib/core/bootstrap.dart`](lib/core/bootstrap.dart). See [Rootfs releases](docs/ROOTFS.md) if you build a new archive.

## Build and test

Build a debug APK:

```sh
flutter build apk --debug
```

For a forked rootfs release, provide both `--dart-define=TL_ROOTFS_URL=...` and `--dart-define=TL_ROOTFS_SHA256=...` to the Flutter build command.

Run the usual checks before contributing:

```sh
flutter analyze
flutter test
```

## Release signing

Debug builds do not need a signing key. A release build reads `~/.config/terminal-launcher/key.properties`, unless `TL_KEY_PROPERTIES` names another properties file. Copy [`key.properties.example`](key.properties.example) to a location outside this repository, fill in its four values, then build:

```sh
export TL_KEY_PROPERTIES=/absolute/path/to/key.properties
flutter build apk --release
```

Never commit a keystore or a completed properties file.

## Permissions and privacy

Terminal Launcher requests Android permissions only for features that use them, such as the optional phone bridge. The bridge accepts connections only from the device itself and uses a fresh runtime token for each session. Read [PRIVACY.md](PRIVACY.md) for the data and network details.

## Contributing and security

See [CONTRIBUTING.md](CONTRIBUTING.md) for contribution checks and [SECURITY.md](SECURITY.md) to report a vulnerability privately.

## License

Copyright 2026 Zouriel. Terminal Launcher is licensed under [Apache-2.0](LICENSE). Third-party material is listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md); the SDK’s native-library notice is in [`packages/NOTICE`](packages/NOTICE).
