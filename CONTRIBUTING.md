# Contributing to Terminal Launcher

Terminal Launcher is an Android terminal-style home screen. This guide is for contributors making changes to the app or its documentation.

## Quick start

1. Create a fork and clone it with the SDK submodule.

   ```sh
   git clone --recurse-submodules https://github.com/YOUR-ACCOUNT/terminal-launcher.git
   cd terminal-launcher
   flutter pub get
   ```

2. Make one focused change.
3. Run the checks before opening a pull request.

   ```sh
   flutter analyze
   flutter test
   ```

## Before you start

Open an issue before a substantial feature, API, or behaviour change. It helps us agree on the scope before implementation.

## Pull requests

Keep each pull request small and explain the user-visible change. Add or update tests when behaviour changes. Include the relevant Android unit tests when your change affects Android code or the SDK.

Do not commit credentials, signing keys, device data, or real provider or agent transcripts.

## SDK changes

The reusable SDK is the `packages/` submodule. Changes there belong in [`Zouriel/asl-sdk`](https://github.com/Zouriel/asl-sdk) and should follow its [contribution guide](packages/CONTRIBUTING.md).

## License

By contributing, you agree that your contribution is licensed under Apache-2.0.
