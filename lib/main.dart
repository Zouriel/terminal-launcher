import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'engine/file_store.dart';
import 'engine/shell.dart';
import 'services/android_platform.dart';
import 'ui/terminal_shell.dart';

void main() => runApp(const TerminalApp());

class TerminalApp extends StatefulWidget {
  const TerminalApp({super.key});

  @override
  State<TerminalApp> createState() => _TerminalAppState();
}

class _TerminalAppState extends State<TerminalApp> {
  final _platform = AndroidPlatform();
  late final Future<Shell> _shell = _createShell();

  Future<Shell> _createShell() async {
    final directory = await _platform.privateDir();
    final shell = Shell(platform: _platform, store: DiskFileStore(directory));
    // Ensure TerminalShell & HomeAgent mount even when the engine was started
    // headlessly by an exact alarm while the screen is off / locked (no VSYNC).
    Timer.run(() {
      try {
        WidgetsBinding.instance.scheduleWarmUpFrame();
      } catch (_) {}
    });
    return shell;
  }

  @override
  Widget build(BuildContext context) => UiApp(
    title: 'Terminal Launcher',
    background: const Color(0x00000000),
    theme: UiThemeName.dark,
    config: const UiConfig(
      radius: true,
      glass: true,
      density: UiDensity.compact,
    ),
    // The launcher's theme around the navigator, so sheets wear it too.
    builder: (context, child) => FutureBuilder<Shell>(
      future: _shell,
      builder: (_, snapshot) => snapshot.hasData
          ? LauncherTheme(shell: snapshot.data!, child: child!)
          : child!,
    ),
    home: FutureBuilder<Shell>(
      future: _shell,
      builder: (_, snapshot) => snapshot.hasData
          ? TerminalShell(shell: snapshot.data!, platform: _platform)
          : const SizedBox.expand(),
    ),
  );
}
