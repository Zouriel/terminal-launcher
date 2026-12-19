import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/widgets.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'core/update_check.dart';
import 'engine/file_store.dart';
import 'engine/shell.dart';
import 'services/android_platform.dart';
import 'ui/terminal_shell.dart';

/// Errors from a release build otherwise become an unhelpful grey ErrorWidget.
/// Keep a small, Linux-visible record too: it is useful when the screen is the
/// only thing a user can report.
final _errorLog = _LauncherErrorLog();

void main() {
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    _errorLog.append(details.exception, details.stack);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    _errorLog.append(error, stack);
    FlutterError.presentError(
      FlutterErrorDetails(exception: error, stack: stack),
    );
    return true;
  };
  ErrorWidget.builder = (details) => _LauncherErrorWidget(details: details);
  runApp(const TerminalApp());
}

class _LauncherErrorLog {
  static const _limit = 200 * 1024;
  Future<void> _pending = Future.value();

  void append(Object error, StackTrace? stack) {
    _pending = _pending
        .then((_) async {
          try {
            // ASL mounts its Linux root at <app files>/arch. This is /root inside
            // the guest, rather than Android's own /root.
            final privateDir = await AndroidPlatform().privateDir();
            final file = File(
              '$privateDir/arch/root/.cache/launcher-errors.log',
            );
            await file.parent.create(recursive: true);
            final entry =
                '[${DateTime.now().toIso8601String()}] $error\n'
                '${stack ?? StackTrace.current}\n\n';
            await file.writeAsString(entry, mode: FileMode.append, flush: true);
            final length = await file.length();
            if (length > _limit) {
              final bytes = await file.readAsBytes();
              final start = bytes.length - _limit;
              await file.writeAsBytes(bytes.sublist(start), flush: true);
            }
          } catch (_) {
            // Never let diagnostics cause another framework error.
          }
        })
        .catchError((_) {});
  }
}

class _LauncherErrorWidget extends StatelessWidget {
  const _LauncherErrorWidget({required this.details});
  final FlutterErrorDetails details;

  @override
  Widget build(BuildContext context) {
    final text = details.exceptionAsString().split('\n').first;
    final summary = text.length > 180 ? '${text.substring(0, 177)}...' : text;
    return Align(
      alignment: Alignment.topCenter,
      child: Container(
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: const Color(0xff2a2025),
          border: Border.all(color: const Color(0xffd7828d)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          'Something on this screen failed\n$summary',
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Color(0xffffd9de), fontSize: 12),
        ),
      ),
    );
  }
}

class TerminalApp extends StatefulWidget {
  const TerminalApp({super.key});

  @override
  State<TerminalApp> createState() => _TerminalAppState();
}

class _TerminalAppState extends State<TerminalApp> {
  final _platform = AndroidPlatform();
  late final Future<Shell> _shell = _createShell();
  UpdateChecker? _updates;

  Future<Shell> _createShell() async {
    final directory = await _platform.privateDir();
    _updates = UpdateChecker(
      platform: _platform,
      statePath: '$directory/update/state.json',
    );
    final shell = Shell(
      platform: _platform,
      store: DiskFileStore(directory),
      updates: _updates,
    );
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
          ? TerminalShell(
              shell: snapshot.data!,
              platform: _platform,
              updates: _updates,
            )
          : const SizedBox.expand(),
    ),
  );
}
