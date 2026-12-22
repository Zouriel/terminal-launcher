# Privacy

Terminal Launcher is a local Android launcher and terminal. This page explains what it stores and when it sends data outside the device.

## Quick start

1. Install and use the app normally; its settings, terminal state, and rootfs stay in the app’s private device storage.
2. Review any provider you configure for coding agents or voice features.
3. Grant Android permissions only for phone features you choose to use.

## Network use

On first setup, the app downloads the rootfs archive from the Terminal Launcher GitHub Releases URL recorded in the app. The archive is checked against its built-in SHA-256 before installation.

To offer updates, the app asks GitHub Releases for the latest Terminal Launcher version when it opens and about once a day. When you choose to install an update, it downloads the APK and the release's `SHA256SUMS` from GitHub and checks the APK against it.

If you configure an agent or voice backend, the prompts, model responses, and related context are sent to that provider under its terms. Voice API mode supports Google Gemini, OpenAI, and xAI Grok. Coding-agent mode uses the CLI or provider you choose. Android speech recognition and text-to-speech use the services selected on the device.

The agents' memory file `~/memory/about-me.md` stays on the phone, is plain text that you can read or delete, and is sent to the chosen agent's provider as part of its prompt.

## Optional phone bridge

The `phone` command uses Android permissions only for the action requested. Its bridge listens on loopback, which is reachable only from the device, and authenticates each session with a fresh runtime token. It is not an internet-facing service.

`phone screen labels` reads the screen only while an agent asks for it. Text recognition runs on the phone with a model inside the app; the picture it reads is not saved or sent anywhere, unless the agent asks for the labelled picture (`--image`).

## Your choices

You can avoid provider network traffic by not configuring those features. You can revoke Android permissions in Android Settings. Removing the app removes its app-private data under Android’s normal uninstall behaviour.
