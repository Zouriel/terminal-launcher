import 'dart:async';

import 'package:terminal_launcher/agent/named_task.dart' show TaskMatcher;
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/home_notices.dart';

class FakeShell implements ShellApi {
  Settings _settings = const Settings();
  final controller = StreamController<void>.broadcast();
  final List<String> entered = [];
  @override
  Future<bool> Function(String what)? unblockGate;

  @override
  HomeNotices? notices;

  @override
  Future<void> init() async {}
  @override
  Settings get settings => _settings;
  @override
  Future<CommandResult> updateSettings(Settings settings) async {
    if (settings.banner.isEmpty ||
        settings.banner.length > 8 ||
        !RegExp(r'^[A-Za-z0-9]+$').hasMatch(settings.banner)) {
      return CommandResult.err('banner <text>');
    }
    _settings = settings;
    controller.add(null);
    return CommandResult.out('settings updated');
  }

  @override
  String get promptDir => '~';
  @override
  bool get awaitingAnswer => false;
  @override
  Future<CommandResult> run(String line) async {
    entered.add(line);
    if (line == 'bg black' || line == 'bg system') {
      _settings = _settings.copyWith(
        bgMode: line == 'bg black' ? BgMode.black : BgMode.system,
      );
      controller.add(null);
      return CommandResult.out('background updated');
    }
    if (line == 'bg pick') {
      _settings = _settings.copyWith(
        bgMode: BgMode.image,
        bgImagePath: '/wallpaper/picked.png',
        wallpapers: ['/wallpaper/picked.png'],
      );
      controller.add(null);
      return CommandResult.out('background updated');
    }
    if (line == 'bg next' || line == 'bg prev') {
      if (_settings.wallpapers.length > 1) {
        final delta = line == 'bg next' ? 1 : -1;
        final index = (_settings.wallpaperIndex + delta + _settings.wallpapers.length) %
            _settings.wallpapers.length;
        _settings = _settings.copyWith(
          bgMode: BgMode.image,
          wallpaperIndex: index,
          bgImagePath: _settings.wallpapers[index],
        );
        controller.add(null);
      }
      return CommandResult.out('background updated');
    }
    if (line.startsWith('bg remove ')) {
      final index = int.tryParse(line.substring(10)) ?? 0;
      if (index > 0 && index <= _settings.wallpapers.length) {
        final wallpapers = [..._settings.wallpapers]..removeAt(index - 1);
        _settings = _settings.copyWith(
          bgMode: wallpapers.isEmpty ? BgMode.black : BgMode.image,
          wallpapers: wallpapers,
          wallpaperIndex: 0,
          bgImagePath: wallpapers.isEmpty ? null : wallpapers.first,
        );
        controller.add(null);
      }
      return CommandResult.out('background updated');
    }
    if (line.startsWith('bg dim ')) {
      _settings = _settings.copyWith(
        dim: int.tryParse(line.substring(7)) ?? _settings.dim,
      );
      controller.add(null);
      return CommandResult.out('background updated');
    }
    if (line.startsWith('reels instagram ') ||
        line.startsWith('reels snapchat ')) {
      final blocked = line.endsWith('disable');
      _settings = line.startsWith('reels instagram ')
          ? _settings.copyWith(reelsInstagramBlocked: blocked)
          : _settings.copyWith(reelsSnapchatBlocked: blocked);
      controller.add(null);
      return CommandResult.out('reels updated');
    }
    if (line == 'apps') {
      return CommandResult(
        lines: const [LogLine('1 apps')],
        pane: const PaneSpec(
          kind: PaneKind.apps,
          title: 'apps',
          rows: [
            PaneRow(
              title: 'Example',
              leading: 'com.example.app',
              action: LaunchAppAction('com.example.app'),
            ),
          ],
        ),
      );
    }
    return CommandResult(lines: [LogLine('ok')]);
  }

  @override
  List<Suggestion> suggest(String line) {
    final taskHits = TaskMatcher.suggest(line, _settings.namedTasks);
    if (taskHits.isNotEmpty) return taskHits;
    return const [Suggestion('apps', 'apps ')];
  }
  @override
  List<String> get history => const ['apps'];
  @override
  Stream<void> get changes => controller.stream;
  List<int>? icon;
  @override
  Future<List<int>?> iconFor(String package) async => icon;

  final List<String> launched = [];
  @override
  Future<CommandResult> launchPackage(String package) async {
    launched.add(package);
    return CommandResult(lines: [LogLine('launching $package...')]);
  }

  @override
  List<AppInfo> searchApps(String line) => const [];

  final List<String> pinned = [];
  @override
  Future<CommandResult> pinApp(String package) async {
    pinned.add(package);
    return CommandResult.out('home: pinned $package');
  }

  @override
  Future<void> refreshApps({bool force = false}) async {}

  void dispose() => controller.close();
}
