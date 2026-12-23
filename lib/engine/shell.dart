// ignore_for_file: curly_braces_in_flow_control_structures, prefer_final_fields

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../agent/named_task.dart' show TaskMatcher;
import '../core/agent_platform.dart' show ApiKeyStore, TaskAutomationPlatform;
import '../core/contracts.dart';
import '../core/bootstrap.dart';
import '../core/home_history.dart' show historyTimeLabel;
import '../core/home_notices.dart';
import '../core/update_check.dart';
import 'file_store.dart';
import 'files/file_commands.dart';
import 'matcher.dart';

class Shell implements ShellApi {
  Shell({
    required this.platform,
    required this.store,
    this.bootstrapAsset = bootstrapAssetForAbi,
    this.updates,
  });
  final PlatformServices platform;
  final FileStore store;
  final BootstrapAsset Function() bootstrapAsset;

  /// Self-update (`update`); null where the platform can't update the app.
  final UpdateChecker? updates;

  Settings _settings = const Settings();
  final List<String> _history = [];
  final List<AppInfo> _apps = [];
  DateTime? _appsLoadedAt;
  Future<void>? _appsLoading;
  bool _appsReloadAgain = false;

  /// On resume the app index is read again when it is older than this. The
  /// package broadcasts keep it current while the launcher runs; this catches
  /// what they missed (a frozen or restarted process).
  static const Duration appsStaleAfter = Duration(minutes: 2);
  final List<Contact> _contacts = [];
  final _changes = StreamController<void>.broadcast();
  FileCommands? _files;
  PendingPrompt? _pending;
  final String _cwd = '~';
  bool _bootstrapSetupInProgress = false;
  String _line = '';

  /// A phone number typed on its own: digits, spaces, dashes, brackets, one
  /// leading +, and at least three digits.
  static final _phoneNumber = RegExp(r'^\+?[0-9][0-9 ()-]*$');
  static bool isPhoneNumber(String s) =>
      _phoneNumber.hasMatch(s.trim()) &&
      s.replaceAll(RegExp(r'[^0-9]'), '').length >= 3;

  @override
  Future<bool> Function(String what)? unblockGate;

  @override
  HomeNotices? notices;

  static const _gateRefused = 'reels stay blocked: the puzzle was not solved';

  /// Asks [unblockGate]; false when unset or it throws.
  Future<bool> _passGate(String what) async {
    final gate = unblockGate;
    if (gate == null) return false;
    try {
      return await gate(what);
    } catch (_) {
      return false;
    }
  }

  @override
  Settings get settings => _settings;

  @override
  Future<CommandResult> updateSettings(Settings settings) =>
      _applySettings(settings, 'settings updated');
  @override
  String get promptDir => _files?.promptDir ?? _cwd;
  @override
  bool get awaitingAnswer => _pending != null;
  @override
  List<String> get history => List.unmodifiable(_history);
  @override
  Stream<void> get changes => _changes.stream;

  @override
  Future<void> init() async {
    final rawSettings = await store.read('settings.json');
    if (rawSettings != null) {
      try {
        _settings = Settings.fromJson(
          (jsonDecode(rawSettings) as Map).cast<String, Object?>(),
        );
      } catch (_) {}
    }
    // After an upgrade from 1.10.51 or earlier: keys saved for providers
    // that weren't in use get a profile each (they stay where they are).
    if (_settings.apiKeysToAdopt && platform is ApiKeyStore) {
      final keys = platform as ApiKeyStore;
      final adopted = await _settings.adoptLegacyApiKeys(keys.hasApiKey);
      if (!identical(adopted, _settings)) {
        _settings = adopted;
        try {
          await _saveSettings();
        } catch (_) {}
      }
    }
    // The Android side keeps its own copy of the Snapchat setting (the
    // accessibility service reads it without the app running). It was only
    // sent on a change, so it could disagree with what the launcher showed:
    // send it at every start.
    try {
      await platform.setSnapchatBlocking(_settings.reelsSnapchatBlocked);
      await platform.setOverlayAccent(_settings.accent);
      await platform.setOverlayTheme(_settings.theme);
      if (platform case final OverlayFontPlatform fonts) {
        await fonts.setOverlayFont(_settings.font);
      }
      await platform.setInstagramReelsBlocking(_settings.reelsInstagramBlocked);
      for (final app in Settings.teachOnlyApps) {
        await platform.setAppReelsBlocking(app, _settings.reelsBlockedFor(app));
      }
      await _reconcileNativeSchedules();
    } catch (_) {}
    final rawHistory = await store.read('history.json');
    if (rawHistory != null) {
      try {
        _history.addAll(
          (jsonDecode(rawHistory) as List)
              .whereType<String>()
              .toList()
              .reversed
              .take(200)
              .toList()
              .reversed,
        );
      } catch (_) {}
    }
    // Independent lookups, and home waits for all of them: side by side.
    final (_, contacts, root, sdCard) = await (
      _reloadApps(),
      platform.listContacts(),
      platform.externalStorageRoot(),
      platform.sdCardRoot(),
    ).wait;
    _contacts
      ..clear()
      ..addAll(contacts);
    warmMatcher(_contacts.map((a) => a.name));
    _files = FileCommands(
      homeRoot: root,
      sdCardRoot: sdCard,
      platform: platform,
    );
    _files!.resetToHome();
    _platformEvents();
  }

  void _platformEvents() {
    platform.events.listen((event) async {
      if (event == 'packagesChanged') {
        await _reloadApps();
      }
      if (event == 'contactsChanged') {
        _contacts
          ..clear()
          ..addAll(await platform.listContacts());
        warmMatcher(_contacts.map((a) => a.name));
      }
      if (event == 'scheduledTasksChanged') {
        await _reconcileNativeSchedules(notify: false);
      }
      _changes.add(null);
    });
  }

  Future<void> _reconcileNativeSchedules({bool notify = true}) async {
    final tp = platform is TaskAutomationPlatform
        ? platform as TaskAutomationPlatform
        : null;
    if (tp == null) return;
    final raw = await tp.loadScheduledTasks();
    if (raw.isEmpty && _settings.scheduledTasks.isNotEmpty) {
      await tp.syncScheduledTasks([
        for (final s in _settings.scheduledTasks) s.toJson(),
      ]);
      return;
    }
    if (raw.isEmpty) return;
    final loaded = ScheduledTask.listFromJson(raw);
    if (_sameSchedules(loaded, _settings.scheduledTasks)) return;
    _settings = _settings.copyWith(scheduledTasks: loaded);
    await store.write('settings.json', jsonEncode(_settings.toJson()));
    if (notify) _changes.add(null);
  }

  static bool _sameSchedules(List<ScheduledTask> a, List<ScheduledTask> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> _saveSettings() async {
    await store.write('settings.json', jsonEncode(_settings.toJson()));
    _changes.add(null);
  }

  Future<CommandResult> _applySettings(Settings next, String success) async {
    next = _normaliseWallpaperSettings(next);
    final error = _settingsError(next);
    if (error != null) return CommandResult.err(error);
    // Turning any block off needs the puzzle, whichever way it was asked for.
    final unblocking = [
      for (final app in ['instagram', 'snapchat', ...Settings.teachOnlyApps])
        if (_settings.reelsBlockedFor(app) && !next.reelsBlockedFor(app)) app,
    ];
    if (unblocking.isNotEmpty && !await _passGate(unblocking.join(', '))) {
      return CommandResult.err(_gateRefused);
    }
    if (next.reelsSnapchatBlocked != _settings.reelsSnapchatBlocked) {
      await platform.setSnapchatBlocking(next.reelsSnapchatBlocked);
    }
    if (next.accent != _settings.accent)
      await platform.setOverlayAccent(next.accent);
    if (next.theme != _settings.theme)
      await platform.setOverlayTheme(next.theme);
    if (next.font != _settings.font) {
      if (platform case final OverlayFontPlatform fonts) {
        await fonts.setOverlayFont(next.font);
      }
    }
    if (next.reelsInstagramBlocked != _settings.reelsInstagramBlocked) {
      await platform.setInstagramReelsBlocking(next.reelsInstagramBlocked);
    }
    for (final app in Settings.teachOnlyApps) {
      if (next.reelsBlockedFor(app) != _settings.reelsBlockedFor(app)) {
        await platform.setAppReelsBlocking(app, next.reelsBlockedFor(app));
      }
    }
    final schedulesChanged = !_sameSchedules(
      next.scheduledTasks,
      _settings.scheduledTasks,
    );
    _settings = next;
    await _saveSettings();
    if (schedulesChanged && platform is TaskAutomationPlatform) {
      final tp = platform as TaskAutomationPlatform;
      await tp.syncScheduledTasks([
        for (final s in next.scheduledTasks) s.toJson(),
      ]);
      await _reconcileNativeSchedules();
    }
    return CommandResult.out(success);
  }

  String? _settingsError(Settings s) {
    if (s.dim < 0 || s.dim > 90) return 'bg dim <0-90>';
    final names = <String>[];
    for (final c in s.customAgents) {
      final problem = CustomAgent.nameProblem(c.name, names);
      if (problem != null) return 'agent ${c.name}: $problem';
      if (c.command.trim().isEmpty) return 'agent ${c.name}: give it a command';
      names.add(c.name);
    }
    if (!s.agentChoices.contains(s.agentBackend))
      return 'agent use <${s.agentChoices.join('|')}>';
    if (s.speechServerTarget.isNotEmpty &&
        !RegExp(r'^[^\s\-]\S*$').hasMatch(s.speechServerTarget)) {
      return 'voice server <ssh alias, user@host or user@host:port> <command>';
    }
    if (!{'jetbrains', 'space', 'plex', 'fira', 'vt323'}.contains(s.font)) {
      return 'font <jetbrains|space|plex|fira|vt323>';
    }
    if (s.banner.isEmpty ||
        s.banner.length > 8 ||
        !RegExp(r'^[A-Za-z0-9]+$').hasMatch(s.banner)) {
      return 'banner <text>';
    }
    if (!{'()', '[]', '{}', '<>'}.contains(s.bracket)) {
      return 'bracket <()|[]|{}|<>>';
    }
    if (s.bgMode == BgMode.image && s.currentWallpaperPath == null) {
      return 'background: image needs a path';
    }
    final rgb = s.accent & 0xFFFFFF;
    double channel(int value) {
      final v = value / 255;
      return v <= 0.03928
          ? v / 12.92
          : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
    }

    final lum =
        0.2126 * channel(rgb >> 16 & 255) +
        0.7152 * channel(rgb >> 8 & 255) +
        0.0722 * channel(rgb & 255);
    if ((lum + 0.05) / 0.05 < 4.5) return 'accent: too dark to read';
    return null;
  }

  Settings _normaliseWallpaperSettings(Settings s) {
    if (s.wallpapers.isEmpty) {
      if (s.bgImagePath == null) return s.copyWith(wallpaperIndex: 0);
      return s.copyWith(wallpapers: [s.bgImagePath!], wallpaperIndex: 0);
    }
    final index = s.wallpaperIndex.clamp(0, s.wallpapers.length - 1);
    return s.copyWith(
      wallpapers: List.unmodifiable(s.wallpapers),
      wallpaperIndex: index,
      bgImagePath: s.wallpapers[index],
    );
  }

  Future<void> _saveHistory() =>
      store.write('history.json', jsonEncode(_history));

  @override
  Future<CommandResult> run(String raw) async {
    try {
      return await _run(raw);
    } catch (_) {
      return CommandResult.err('command failed');
    }
  }

  Future<CommandResult> _run(String raw) async {
    if (_pending != null) {
      final p = _pending!;
      _pending = null;
      try {
        return await p.answer(raw.trim());
      } catch (_) {
        return CommandResult.err('invalid choice');
      }
    }
    final line = raw.trim();
    if (line.isEmpty) return const CommandResult();
    _line = line;
    _history.add(line);
    if (_history.length > 200) _history.removeAt(0);
    await _saveHistory();
    final tokens = _tokenise(line);
    if (tokens.isEmpty) return const CommandResult();
    var name = tokens.first.toLowerCase();
    var args = tokens.sublist(1);
    final alias = _settings.aliases[name];
    if (alias != null) {
      final expanded = _tokenise('$alias ${args.join(' ')}');
      name = expanded.first;
      args = expanded.sublist(1);
    }
    if (name == 'sh')
      return CommandResult.err('command not found: sh. try help');
    try {
      final result = await _dispatch(name, args);
      if (result.pending != null) _pending = result.pending;
      // File commands own the files pane. Every other command either opens a
      // pane of its own or closes the currently open one.
      if (!_isFileCommand(name) && result.pane == null && !result.closePane) {
        return CommandResult(
          lines: result.lines,
          closePane: true,
          settings: result.settings,
          clearLog: result.clearLog,
          pending: result.pending,
          agent: result.agent,
        );
      }
      return result;
    } catch (_) {
      return CommandResult.err('command failed: $name');
    }
  }

  Future<CommandResult> _dispatch(String name, List<String> a) async {
    if (_isFileCommand(name)) {
      if (!await _ensurePermission(
        LauncherPermission.files,
        '$name: needs all files access permission. run: phone permission request files (or permissions files)',
      )) {
        return CommandResult.err(
          '$name: needs all files access permission. run: phone permission request files (or permissions files)',
        );
      }
      return _file(name, a);
    }
    switch (name) {
      case 'help':
        return _help(a);
      case 'setup':
        return _setup(a);
      case 'clear':
        return const CommandResult(clearLog: true, closePane: true);
      case '/clear':
        // The home chat starts a new conversation (and the log is cleared).
        return const CommandResult(
          clearLog: true,
          closePane: true,
          agent: AgentRequest(AgentRequestKind.reset),
        );
      case 'apps':
        return _appsPane();
      case 'start':
        return _start(a);
      case 'run':
        return _start(a);
      case 'uninstall':
        return _uninstall(a);
      case 'hide':
        return _hide(a, true);
      case 'unhide':
        return _hide(a, false);
      case 'call':
        return _call(a);
      case 'sms':
        return _sms(a);
      case 'callhistory':
      case 'calls':
        return _callHistory(a);
      case 'reels':
        return _reels(a);
      case 'music':
        return _music(a);
      case 'permissions':
        return _permissions(a);
      case 'accent':
        return _accent(a);
      case 'bg':
        return _bg(a);
      case 'font':
        return _font(a);
      case 'theme':
        return _theme(a);
      case 'home':
        return _home(a);
      case 'glitch':
        return _glitch(a);
      case 'banner':
        return _banner(a);
      case 'clock':
        return _clock(a);
      case 'quick':
        return _quick(a);
      case 'alias':
        return _alias(a);
      case 'unalias':
        return _unalias(a);
      case 'search':
        return _search(a);
      case 'settings':
        if (a.isNotEmpty) return _usage('settings');
        await platform.openSystemSettings();
        return CommandResult.out('opening settings...');
      case 'export':
        return _export(a);
      case 'import':
        return _import(a);
      case 'agent':
        return _agent(a);
      case 'ask':
        if (a.isEmpty) return _usage('ask <anything>');
        return CommandResult(
          agent: AgentRequest(
            AgentRequestKind.prompt,
            _line.substring(_line.indexOf(RegExp(r'\s')) + 1).trim(),
          ),
        );
      case 'voice':
        return _voice(a);
      case 'notices':
        return _notices(a);
      case 'update':
        return _update(a);
      default:
        // A number on its own is called, like `call <number>`.
        if (isPhoneNumber(_line)) return _call([_line]);
        // Anything else goes to the home bar's agent. The error lines are
        // what shows when no agent is logged in (known commands only).
        // Apps open only through `start` or `run` (owner's rule): a bare name never
        // launches anything, but says how to open it when it matches an app.
        final app = _bestApp(name);
        final request = AgentRequest(AgentRequestKind.prompt, _line);
        if (app != null && a.isEmpty) {
          return CommandResult(
            lines: [
              LogLine(
                'command not found: $name. try: start $name',
                LineKind.error,
              ),
            ],
            agent: request,
          );
        }
        return CommandResult(
          lines: [
            LogLine('command not found: $name. try help', LineKind.error),
          ],
          agent: request,
        );
    }
  }

  bool _isFileCommand(String name) =>
      _files != null && FileCommands.names.contains(name);

  Future<bool> _ensurePermission(
    LauncherPermission permission,
    String _,
  ) async {
    if (await platform.hasPermission(permission)) return true;
    return platform.requestPermission(permission);
  }

  Future<CommandResult> _file(String n, List<String> a) async {
    final r = await _files!.run(n, a);
    return CommandResult(
      lines: r.lines,
      pane: r.pane,
      keepPane: true,
      pending: r.pending,
    );
  }

  CommandResult _usage(String s) => CommandResult.err('usage: $s');
  List<String> _tokenise(String s) {
    final out = <String>[];
    final re = RegExp(r'''("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s]+)''');
    for (final m in re.allMatches(s)) {
      var x = m.group(0)!;
      if ((x.startsWith('"') && x.endsWith('"')) ||
          (x.startsWith("'") && x.endsWith("'")))
        x = x.substring(1, x.length - 1);
      out.add(x.replaceAll(r'\"', '"').replaceAll(r"\'", "'"));
    }
    return out;
  }

  Future<CommandResult> _start(List<String> a) async {
    // The rest of the line is the app name, so `start google authenticator`
    // works without quotes.
    if (a.isEmpty) return _usage('start <app>');
    final q = a.join(' ');
    final app = _bestApp(q);
    return app == null
        ? CommandResult.err('no app matches "$q"')
        : _launch(app);
  }

  /// Apps shown in `apps`, completion and `start`: the ones not hidden.
  Iterable<AppInfo> get _visibleApps =>
      _apps.where((x) => !_settings.hiddenApps.contains(x.package));

  AppInfo? _bestApp(String q) => _findApp(q, _visibleApps);

  /// The label match first (prefix, word start, then letters in order). If no
  /// label matches, every typed word must start a word of the label or of the
  /// package name: "google authenticator" finds Authenticator
  /// (com.google.android.apps.authenticator2).
  AppInfo? _findApp(String q, Iterable<AppInfo> apps) {
    final byLabel = ranked(q, apps, (a) => a.label);
    if (byLabel.isNotEmpty) return byLabel.first;
    final words = normalise(q)
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return null;
    for (final app in apps) {
      final parts = normalise('${app.label} ${app.package}')
          .split(RegExp(r'[\s._-]+'))
          .where((w) => w.isNotEmpty)
          .toList();
      if (words.every((w) => parts.any((p) => p.startsWith(w)))) return app;
    }
    return null;
  }

  @override
  Future<CommandResult> launchPackage(String package) async {
    try {
      final app = _apps.where((a) => a.package == package).firstOrNull;
      if (app == null) return CommandResult.err('app not installed: $package');
      return await _launch(app);
    } catch (e) {
      return CommandResult.err('could not launch $package');
    }
  }

  /// Apps that share a label (Google's and Microsoft's "Authenticator") get the
  /// vendor from their package added, so each can be told apart and started.
  static List<AppInfo> disambiguate(List<AppInfo> apps) {
    final counts = <String, int>{};
    for (final a in apps) {
      final k = a.label.toLowerCase();
      counts[k] = (counts[k] ?? 0) + 1;
    }
    String vendor(String pkg) {
      final parts = pkg.split('.');
      return parts.length > 1 ? parts[1] : pkg;
    }

    final labelled = [
      for (final a in apps)
        counts[a.label.toLowerCase()]! > 1
            ? AppInfo(
                label: '${a.label} (${vendor(a.package)})',
                package: a.package,
                activity: a.activity,
              )
            : a,
    ];
    // Same vendor too (two apps of one company with one label): use the package.
    final again = <String, int>{};
    for (final a in labelled) {
      again[a.label.toLowerCase()] = (again[a.label.toLowerCase()] ?? 0) + 1;
    }
    return [
      for (final a in labelled)
        again[a.label.toLowerCase()]! > 1
            ? AppInfo(
                label: '${a.label.split(' (').first} (${a.package})',
                package: a.package,
                activity: a.activity,
              )
            : a,
    ];
  }

  Future<CommandResult> _launch(AppInfo app) async {
    final ok = await platform.launchApp(app.package);
    return ok
        ? CommandResult.out('launching ${app.label}...')
        : CommandResult.err('could not launch ${app.label}');
  }

  CommandResult _appsPane() {
    final apps = _visibleApps.toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    return CommandResult(
      pane: PaneSpec(
        kind: PaneKind.apps,
        title: 'apps',
        rows: apps
            .map(
              (a) => PaneRow(
                title: a.label,
                leading: a.package,
                action: LaunchAppAction(a.package),
              ),
            )
            .toList(),
      ),
      lines: [LogLine('${apps.length} apps')],
    );
  }

  /// The launcher's own package: `uninstall` never offers it (removing it
  /// wipes its Linux).
  static const selfPackage = 'com.zouriel.terminal_launcher';
  static const _self = AppInfo(
    label: 'Terminal Launcher',
    package: selfPackage,
    activity: '',
  );
  static const _selfRefusal =
      'uninstall: refusing to uninstall Terminal Launcher itself (it would wipe its Linux)';

  /// Every app [q] names as well as the best one: a package id or the exact
  /// label is that app alone; otherwise the labels that match best (the same
  /// ranking `start` uses), or, when no label matches, the apps whose label or
  /// package has a word starting each typed word.
  List<AppInfo> _appMatches(String q, Iterable<AppInfo> apps) {
    final n = normalise(q);
    if (n.isEmpty) return const [];
    final byPackage = apps.where((a) => a.package.toLowerCase() == n);
    if (byPackage.isNotEmpty) return [byPackage.first];
    final exact = apps.where((a) => normalise(a.label) == n).toList();
    if (exact.isNotEmpty) return exact;
    final byLabel = ranked(q, apps, (a) => a.label);
    if (byLabel.isNotEmpty) {
      final best = matchRank(q, byLabel.first.label);
      return byLabel.where((a) => matchRank(q, a.label) == best).toList();
    }
    final words = n.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    return [
      for (final app in apps)
        if (words.every(
          (w) =>
              normalise('${app.label} ${app.package}')
                  .split(RegExp(r'[\s._-]+'))
                  .any((p) => p.startsWith(w)),
        ))
          app,
    ];
  }

  /// `uninstall <app>`: Android's own uninstall confirmation for the one app
  /// the name matches; several: a numbered choice. Never the launcher itself.
  Future<CommandResult> _uninstall(List<String> a) async {
    if (a.isEmpty) return _usage('uninstall <app>');
    final q = a.join(' ');
    if (normalise(q) == selfPackage) return CommandResult.err(_selfRefusal);
    // The launcher leaves itself out of its app list: put it back here, so
    // naming it gets the refusal rather than "no app matches".
    final matches = _appMatches(q, [
      ..._apps,
      if (!_apps.any((x) => x.package == selfPackage)) _self,
    ]);
    if (matches.isEmpty) return CommandResult.err('no app matches "$q"');
    final others = matches.where((x) => x.package != selfPackage).toList();
    if (others.isEmpty) return CommandResult.err(_selfRefusal);
    if (matches.length == 1) return _askUninstall(matches.single);
    return CommandResult(
      lines: [
        LogLine(
          '"$q" matches ${others.length == 1 ? 'one app' : '${others.length} apps'}. which one? type its number',
        ),
        for (var i = 0; i < others.length; i++)
          LogLine('${i + 1}. ${others[i].label}  (${others[i].package})'),
      ],
      pending: PendingPrompt((v) async {
        final i = int.tryParse(v);
        if (i == null || i < 1 || i > others.length)
          return CommandResult.err('invalid choice');
        return _askUninstall(others[i - 1]);
      }),
    );
  }

  Future<CommandResult> _askUninstall(AppInfo app) async {
    if (app.package == selfPackage) return CommandResult.err(_selfRefusal);
    final ok = await platform.uninstallApp(app.package);
    return ok
        ? CommandResult.out('asking Android to uninstall ${app.label}')
        : CommandResult.err('could not ask Android to uninstall ${app.label}');
  }

  Future<CommandResult> _hide(List<String> a, bool hide) async {
    if (a.isEmpty) return _usage('${hide ? 'hide' : 'unhide'} <app>');
    final q = a.join(' ');
    final app = _findApp(q, _apps);
    if (app == null) return CommandResult.err('no app matches "$q"');
    final h = {..._settings.hiddenApps};
    hide ? h.add(app.package) : h.remove(app.package);
    _settings = _settings.copyWith(hiddenApps: h);
    await _saveSettings();
    return CommandResult.out('${hide ? 'hidden' : 'unhidden'} ${app.label}');
  }

  Future<CommandResult> _call(List<String> a) async {
    if (a.isEmpty) return _usage('call <name or number>');
    if (!await _ensurePermission(LauncherPermission.phone, 'call')) {
      return CommandResult.err(
        'call: needs phone permission. run: phone permission request phone (or permissions phone)',
      );
    }
    final q = a.join(' ');
    if (RegExp(r'^\+?[0-9 ()-]+$').hasMatch(q))
      return (await platform.placeCall(q))
          ? CommandResult.out('calling $q...')
          : CommandResult.err('could not call $q');
    if (!await _ensurePermission(LauncherPermission.contacts, 'call')) {
      return CommandResult.err(
        'call: needs contacts permission. run: phone permission request contacts (or permissions contacts)',
      );
    }
    await _refreshContacts();
    final matches = rankContacts(q, _contacts);
    if (matches.isEmpty) return CommandResult.err('no contact matches "$q"');
    if (matches.length == 1) return _place(matches.first);
    final exact =
        matchRank(q, matches.first.name) <= 1 &&
        (matches.length == 1 || matchRank(q, matches[1].name) > 1);
    if (exact) return _place(matches.first);
    return _choice(matches, 'call', q);
  }

  Future<CommandResult> _place(Contact c) async {
    final n = c.numbers.where((x) => x.isDefault).firstOrNull;
    if (n != null)
      return (await platform.placeCall(n.number))
          ? CommandResult.out('calling ${c.name}...')
          : CommandResult.err('could not call ${c.name}');
    if (c.numbers.length == 1)
      return (await platform.placeCall(c.numbers.first.number))
          ? CommandResult.out('calling ${c.name}...')
          : CommandResult.err('could not call ${c.name}');
    return _numberChoice(c);
  }

  CommandResult _choice(List<Contact> cs, String kind, String q) {
    final lines = <LogLine>[
      for (var i = 0; i < cs.length; i++) LogLine('${i + 1}. ${cs[i].name}'),
    ];
    return CommandResult(
      lines: lines,
      pending: PendingPrompt((v) async {
        final i = int.tryParse(v);
        if (i == null || i < 1 || i > cs.length)
          return CommandResult.err('invalid choice');
        return kind == 'call' ? _place(cs[i - 1]) : _smsContact(cs[i - 1]);
      }),
    );
  }

  CommandResult _numberChoice(Contact c) => CommandResult(
    lines: [
      for (var i = 0; i < c.numbers.length; i++)
        LogLine(
          '${i + 1}. ${c.numbers[i].number}${c.numbers[i].label.isEmpty ? '' : ' (${c.numbers[i].label})'}',
        ),
    ],
    pending: PendingPrompt((v) async {
      final i = int.tryParse(v);
      if (i == null || i < 1 || i > c.numbers.length)
        return CommandResult.err('invalid choice');
      final ok = await platform.placeCall(c.numbers[i - 1].number);
      return ok
          ? CommandResult.out('calling ${c.name}...')
          : CommandResult.err('could not call ${c.name}');
    }),
  );
  Future<CommandResult> _sms(List<String> a) async {
    if (a.isEmpty) return _usage('sms <name>');
    if (!await _ensurePermission(LauncherPermission.contacts, 'sms')) {
      return CommandResult.err(
        'sms: needs contacts permission. run: phone permission request contacts (or permissions contacts)',
      );
    }
    await _refreshContacts();
    final cs = rankContacts(a.join(' '), _contacts);
    if (cs.isEmpty)
      return CommandResult.err('no contact matches "${a.join(' ')}"');
    if (cs.length > 1) return _choice(cs, 'sms', a.join(' '));
    return _smsContact(cs.first);
  }

  Future<CommandResult> _smsContact(Contact c) async {
    final n =
        c.numbers.where((x) => x.isDefault).firstOrNull ??
        (c.numbers.length == 1 ? c.numbers.first : null);
    if (n == null) return _usage('sms <name> (contact has multiple numbers)');
    return (await platform.openSms(n.number))
        ? CommandResult.out('new message to ${c.name}...')
        : CommandResult.err('could not message ${c.name}');
  }

  Future<void> _refreshContacts() async {
    _contacts
      ..clear()
      ..addAll(await platform.listContacts());
    warmMatcher(_contacts.map((a) => a.name));
  }

  Future<CommandResult> _callHistory(List<String> a) async {
    if (a.length > 1) return _usage('callhistory [missed|name]');
    if (!await _ensurePermission(LauncherPermission.callLog, 'callhistory'))
      return CommandResult.err(
        'callhistory: needs call log permission. run: permissions',
      );
    final entries = await platform.callLog();
    final filtered = a.isEmpty
        ? entries
        : entries
              .where(
                (e) => a.single == 'missed'
                    ? e.type == CallType.missed
                    : matchRank(a.single, e.name ?? e.number) < 999,
              )
              .toList();
    return CommandResult(
      lines: [LogLine('${filtered.length} recent calls')],
      pane: PaneSpec(
        kind: PaneKind.calls,
        title: 'call history',
        rows: filtered
            .map(
              (e) => PaneRow(
                title: e.name ?? e.number,
                leading: e.type.name,
                detail: e.time.toIso8601String(),
                trailing: e.duration == Duration.zero
                    ? '--'
                    : _formatDuration(e.duration),
                action: CallAction(e.number, e.name ?? e.number),
              ),
            )
            .toList(),
      ),
    );
  }

  String _formatDuration(Duration d) {
    final seconds = d.inSeconds;
    final s = (seconds % 60).toString().padLeft(2, '0');
    final minutes = seconds ~/ 60;
    if (minutes < 60) return '${minutes.toString().padLeft(2, '0')}:$s';
    return '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}:$s';
  }

  Future<CommandResult> _reels(List<String> a) async {
    // Phone keyboards capitalise ("reels Snapchat block"): words are matched
    // in any case.
    a = [for (final w in a) w.toLowerCase()];
    if (a.isEmpty || (a.length == 1 && a.first == 'status')) {
      final snap = await platform.snapchatServiceRunning();
      return CommandResult.out(
        snap
            ? 'reels  ${[
                for (final x in ['instagram', 'snapchat', ...Settings.teachOnlyApps]) '$x: ${_settings.reelsBlockedFor(x) ? 'blocked' : 'allowed'}',
              ].join('  ')}'
            : 'reels: not checked (accessibility service is off: permissions accessibility)',
      );
    }
    if (a.length == 1 && a.first == 'rules') {
      final summary = await platform.learnedScreensSummary();
      return CommandResult.out(
        '$summary\nteach: open the reels screen, pull down Quick Settings, tap "Block this screen"'
        ' (or "Allow this screen" if something was blocked by mistake).',
      );
    }
    if (a.length == 2 && a.first == 'forget') {
      final target = a[1] == 'ig'
          ? 'instagram'
          : a[1] == 'snap'
          ? 'snapchat'
          : a[1];
      const teachable = {
        'snapchat',
        'instagram',
        'tiktok',
        'youtube',
        'facebook',
      };
      if (!teachable.contains(target))
        return _usage(
          'reels forget <snapchat|instagram|tiktok|youtube|facebook>',
        );
      // Forgetting the taught screens unblocks them just as well.
      if (_settings.reelsBlockedFor(target) &&
          !await _passGate('$target (forget taught screens)')) {
        return CommandResult.err(_gateRefused);
      }
      await platform.forgetLearnedScreens(target);
      return CommandResult.out('$target: everything taught is forgotten');
    }
    if (a.length != 2)
      return _usage('reels <instagram|snapchat|all> <block|allow>');
    final app = a[0] == 'ig'
        ? 'instagram'
        : a[0] == 'snap'
        ? 'snapchat'
        : a[0];
    final action = a[1];
    if ((app == 'snapchat' || app == 'instagram') && action == 'record') {
      final rec = await platform.recordSnapchatScreens(30, app: app);
      if (rec == null) return CommandResult.err('could not start recording');
      final steps = app == 'snapchat'
          ? 'open Snapchat now, go to Spotlight and Stories, scroll a little.'
          : 'Instagram is opening: go to Reels, scroll 2-3, open a reel from the feed and from Explore, then come back.';
      return CommandResult.out(
        '${rec.serviceRunning ? '' : 'the accessibility service is off: turn it on first (permissions accessibility)\n'}'
        'recording ${app == 'snapchat' ? 'Snapchat' : 'Instagram'} for 30 s: $steps\n'
        'saved to ${rec.path}',
      );
    }
    if (app == 'snapchat' && action == 'reload-rules') {
      await platform.reloadSnapchatRules(null);
      return CommandResult.out('snapchat rules reloaded');
    }
    // block = reels hidden (same as disable); allow = reels shown (enable).
    const blocking = {'block', 'disable', 'off'};
    const allowing = {'allow', 'enable', 'on'};
    const apps = {'instagram', 'snapchat', ...Settings.teachOnlyApps};
    if (!(apps.contains(app) || app == 'all') ||
        !(blocking.contains(action) || allowing.contains(action)))
      return _usage(
        'reels <instagram|snapchat|tiktok|youtube|facebook|all> <block|allow>',
      );
    final blocked = blocking.contains(action);
    var s = _settings;
    if (app == 'instagram' || app == 'all')
      s = s.copyWith(reelsInstagramBlocked: blocked);
    if (app == 'snapchat' || app == 'all') {
      s = s.copyWith(reelsSnapchatBlocked: blocked);
    }
    for (final other in Settings.teachOnlyApps) {
      if (app != other && app != 'all') continue;
      final allowed = {...s.reelsAllowedApps};
      blocked ? allowed.remove(other) : allowed.add(other);
      s = s.copyWith(reelsAllowedApps: allowed);
    }
    // TikTok, YouTube, Facebook have no built-in blocker: only taught rules.
    final teachHint = Settings.teachOnlyApps.contains(app) && blocked
        ? ' (teach it: on a reels screen, Quick Settings, "Block this screen")'
        : '';
    return _applySettings(
      s,
      '${app == 'all' ? 'all apps\'' : app} reels ${blocked ? 'blocked' : 'allowed'}$teachHint',
    );
  }

  Future<CommandResult> _permissions(List<String> a) async {
    const rows = <({String name, LauncherPermission p})>[
      (name: 'home', p: LauncherPermission.home),
      (name: 'phone', p: LauncherPermission.phone),
      (name: 'contacts', p: LauncherPermission.contacts),
      (name: 'call log', p: LauncherPermission.callLog),
      (name: 'files', p: LauncherPermission.files),
      (name: 'accessibility', p: LauncherPermission.accessibility),
      (name: 'overlay', p: LauncherPermission.overlay),
      (name: 'battery', p: LauncherPermission.battery),
      (name: 'music', p: LauncherPermission.music),
      (name: 'wifi', p: LauncherPermission.wifi),
      (name: 'bluetooth', p: LauncherPermission.bluetooth),
      (name: 'sms', p: LauncherPermission.sms),
      (name: 'location', p: LauncherPermission.location),
      (name: 'mic', p: LauncherPermission.mic),
      (name: 'camera', p: LauncherPermission.camera),
      (name: 'gallery', p: LauncherPermission.gallery),
      (name: 'dnd', p: LauncherPermission.dnd),
      (name: 'settings', p: LauncherPermission.settings),
      (name: 'calendar', p: LauncherPermission.calendar),
      (name: 'usage', p: LauncherPermission.usage),
    ];
    if (a.isNotEmpty) {
      if (a.length == 1 && a.single == 'all') {
        var requested = 0;
        for (final row in rows) {
          if (!await platform.hasPermission(row.p)) {
            requested++;
            // Runtime permissions may be grouped by Android. Settings-page
            // permissions resume here when the launcher comes back.
            await platform.requestPermission(row.p);
          }
        }
        return CommandResult.out(
          'requested $requested missing permission${requested == 1 ? '' : 's'}',
        );
      }
      final hit = rows.where((x) => x.name == a.join(' ')).firstOrNull;
      if (hit == null)
        return CommandResult.err(
          'permissions: unknown permission: ${a.join(' ')}',
        );
      await platform.requestPermission(hit.p);
      return CommandResult.out('opening ${hit.name} settings...');
    }
    final out = <LogLine>[];
    for (final r in rows) {
      out.add(
        LogLine(
          '${r.name}: ${await platform.hasPermission(r.p) ? 'granted' : 'missing'}',
        ),
      );
    }
    return CommandResult(lines: out);
  }

  Future<CommandResult> _accent(List<String> a) async {
    if (a.length != 1) return _usage('accent <colour>');
    const p = {
      'rose': 0xFFFF7D93,
      'green': 0xFF7CE38B,
      'amber': 0xFFE8B04A,
      'blue': 0xFF7FB7FF,
      'pink': 0xFFFF8FC7,
      'red': 0xFFFF7A6B,
      'white': 0xFFF2F2F2,
    };
    final raw =
        p[a.single.toLowerCase()] ??
        (a.single.startsWith('#')
            ? int.tryParse(a.single.substring(1), radix: 16)
            : null);
    if (raw == null || a.single.startsWith('#') && a.single.length != 7)
      return _usage('accent <colour>');
    final rgb = raw > 0xFFFFFF ? raw & 0xFFFFFF : raw;
    double channel(int value) {
      final s = value / 255;
      return s <= 0.03928
          ? s / 12.92
          : math.pow((s + 0.055) / 1.055, 2.4).toDouble();
    }

    final lum =
        0.2126 * channel(rgb >> 16 & 255) +
        0.7152 * channel(rgb >> 8 & 255) +
        0.0722 * channel(rgb & 255);
    if ((lum + 0.05) / 0.05 < 4.5)
      return CommandResult.err('accent: too dark to read');
    return _applySettings(
      _settings.copyWith(accent: rgb | 0xFF000000),
      'accent set',
    );
  }

  Future<CommandResult> _bg(List<String> a) async {
    if (a.length == 2 && a.first == 'dim') {
      final dim = int.tryParse(a[1]);
      if (dim == null || dim < 0 || dim > 90) return _usage('bg dim <0-90>');
      return _applySettings(
        _settings.copyWith(dim: dim),
        'background dim: $dim%',
      );
    }
    if (a.length == 1 && (a.first == 'next' || a.first == 'prev')) {
      if (_settings.wallpapers.length < 2) {
        return CommandResult.err('bg: need at least 2 wallpapers');
      }
      final delta = a.first == 'next' ? 1 : -1;
      final index =
          (_settings.wallpaperIndex + delta) % _settings.wallpapers.length;
      return _applySettings(
        _settings.copyWith(
          bgMode: BgMode.image,
          wallpaperIndex: index,
          bgImagePath: _settings.wallpapers[index],
        ),
        'background: ${a.first}',
      );
    }
    if (a.length == 1 && a.first == 'list') {
      if (_settings.wallpapers.isEmpty)
        return CommandResult.out('no wallpapers');
      return CommandResult.out(
        [
          for (var i = 0; i < _settings.wallpapers.length; i++)
            '${i + 1}${i == _settings.wallpaperIndex ? '*' : ' '} ${_settings.wallpapers[i]}',
        ].join('\n'),
      );
    }
    if (a.length == 1 && (a.first == 'add' || a.first == 'pick')) {
      final path = await platform.pickWallpaper();
      if (path == null) return CommandResult.err('bg: cancelled');
      final wallpapers = [..._settings.wallpapers, path];
      return _applySettings(
        _settings.copyWith(
          bgMode: BgMode.image,
          wallpapers: wallpapers,
          wallpaperIndex: wallpapers.length - 1,
          bgImagePath: path,
        ),
        'background: added ${wallpapers.length}',
      );
    }
    if (a.length == 2 && a.first == 'remove') {
      final number = int.tryParse(a[1]);
      if (number == null ||
          number < 1 ||
          number > _settings.wallpapers.length) {
        return _usage('bg remove <n>');
      }
      final removedIndex = number - 1;
      final removed = _settings.wallpapers[removedIndex];
      final current = _settings.wallpaperIndex;
      final wallpapers = [..._settings.wallpapers]..removeAt(removedIndex);
      var index = current;
      if (removedIndex < current) index--;
      if (index >= wallpapers.length) index = 0;
      await _deleteWallpaper(removed);
      return _applySettings(
        _settings.copyWith(
          bgMode: wallpapers.isEmpty ? BgMode.black : BgMode.image,
          wallpapers: wallpapers,
          wallpaperIndex: index,
          bgImagePath: wallpapers.isEmpty ? null : wallpapers[index],
        ),
        'background: removed $number',
      );
    }
    if (a.length != 1 || !{'system', 'black', 'image'}.contains(a.first))
      return _usage('bg <system|black|image|add|next|prev|list|remove <n>>');
    final next = _settings.copyWith(
      bgMode: a.first == 'system'
          ? BgMode.system
          : a.first == 'black'
          ? BgMode.black
          : BgMode.image,
    );
    return _applySettings(next, 'background: ${a.first}');
  }

  Future<void> _deleteWallpaper(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  Future<CommandResult> _font(List<String> a) async {
    const f = {'jetbrains', 'space', 'plex', 'fira', 'vt323'};
    if (a.length != 1 || !f.contains(a.first))
      return _usage('font <jetbrains|space|plex|fira|vt323>');
    return _applySettings(
      _settings.copyWith(font: a.first),
      'font: ${a.first}',
    );
  }

  Future<CommandResult> _theme(List<String> a) async {
    if (a.length != 1 || !launcherThemes.contains(a.first.toLowerCase()))
      return _usage('theme <${launcherThemes.join('|')}>');
    final name = a.first.toLowerCase();
    return _applySettings(_settings.copyWith(theme: name), 'theme: $name');
  }

  /// `home add <app>`: pins it in the first free cell (row by row, 4 across);
  /// `home rm <app>`; `home list`.
  Future<CommandResult> _home(List<String> a) async {
    final pinned = [for (final e in _settings.homeApps) parseHomeApp(e)]
        .whereType<({int col, int row, String package, String label})>()
        .toList();
    if (a.length == 1 && a.first == 'list') {
      if (pinned.isEmpty)
        return CommandResult.out('home: nothing pinned. home add <app>');
      return CommandResult(
        lines: [
          for (final p in pinned)
            LogLine('${p.label}  (row ${p.row + 1}, column ${p.col + 1})'),
        ],
      );
    }
    if (a.length < 2 || !{'add', 'rm'}.contains(a.first))
      return _usage(_helpText['home']!);
    final q = a.skip(1).join(' ');
    if (a.first == 'rm') {
      final hit = pinned
          .where((p) => p.label.toLowerCase() == q.toLowerCase())
          .toList();
      final app = hit.isEmpty ? _findApp(q, _apps) : null;
      final drop = hit.isNotEmpty ? hit.first.package : app?.package;
      if (drop == null || !pinned.any((p) => p.package == drop))
        return CommandResult.err('home: "$q" is not pinned');
      final left = _settings.homeApps
          .where((e) => parseHomeApp(e)?.package != drop)
          .toList();
      return _applySettings(
        _settings.copyWith(homeApps: left),
        'home: removed ${pinned.firstWhere((p) => p.package == drop).label}',
      );
    }
    final app = _findApp(q, _visibleApps);
    if (app == null) return CommandResult.err('no app matches "$q"');
    return _pin(app);
  }

  @override
  Future<CommandResult> pinApp(String package) async {
    try {
      final app = _apps.where((a) => a.package == package).firstOrNull;
      if (app == null) return CommandResult.err('app not installed: $package');
      return await _pin(app);
    } catch (e) {
      return CommandResult.err('home: could not pin $package');
    }
  }

  /// Pins [app] in the first free cell (row by row, 4 across).
  Future<CommandResult> _pin(AppInfo app) async {
    final pinned = [for (final e in _settings.homeApps) parseHomeApp(e)]
        .whereType<({int col, int row, String package, String label})>()
        .toList();
    if (pinned.any((p) => p.package == app.package))
      return CommandResult.out('home: ${app.label} is already pinned');
    final taken = {for (final p in pinned) p.row * homeGridColumns + p.col};
    var cell = 0;
    while (taken.contains(cell)) {
      cell++;
    }
    if (cell > 40 * homeGridColumns)
      return CommandResult.err('home: no room left');
    final entry = homeAppEntry(
      cell % homeGridColumns,
      cell ~/ homeGridColumns,
      app.package,
      app.label.toLowerCase(),
    );
    return _applySettings(
      _settings.copyWith(homeApps: [..._settings.homeApps, entry]),
      'home: pinned ${app.label}',
    );
  }

  Future<CommandResult> _glitch(List<String> a) async {
    if (a.length != 1 || !{'on', 'off'}.contains(a.first))
      return _usage('glitch <on|off>');
    return _applySettings(
      _settings.copyWith(glitch: a.first == 'on'),
      'glitch: ${a.first}',
    );
  }

  Future<CommandResult> _banner(List<String> a) async {
    final s = a.join(' ');
    if (s.isEmpty || s.length > 8 || !RegExp(r'^[A-Za-z0-9]+$').hasMatch(s))
      return _usage('banner <text>');
    final banner = s.toUpperCase();
    return _applySettings(
      _settings.copyWith(banner: banner),
      'banner: $banner',
    );
  }

  Future<CommandResult> _clock(List<String> a) async {
    if (a.length != 1 || !{'12h', '24h'}.contains(a.first))
      return _usage('clock <12h|24h>');
    return _applySettings(
      _settings.copyWith(clock24: a.first == '24h'),
      'clock: ${a.first}',
    );
  }

  /// `quick` lists the two buttons left of the banner; `quick 1 <app>` sets
  /// one (`camera` and `assistant` are the phone's defaults); `quick reset`.
  Future<CommandResult> _quick(List<String> a) async {
    const usage = 'quick <1|2> <app|camera|assistant>  or  quick reset';
    if (a.isEmpty) {
      return CommandResult(
        lines: [
          for (var i = 0; i < 2; i++)
            LogLine('${i + 1}  ${quickAppLabel(_settings.quickApps[i])}'),
        ],
      );
    }
    if (a.length == 1 && a.first == 'reset') {
      return _applySettings(
        _settings.copyWith(quickApps: Settings.defaultQuickApps),
        'quick apps: camera, assistant',
      );
    }
    final slot = int.tryParse(a.first);
    if (a.length < 2 || slot == null || slot < 1 || slot > 2)
      return _usage(usage);
    final q = a.skip(1).join(' ');
    final String value;
    if (q.toLowerCase() == 'camera' || q.toLowerCase() == 'assistant') {
      value = '@${q.toLowerCase()}';
    } else {
      final app = _findApp(q, _apps);
      if (app == null) return CommandResult.err('no app matches "$q"');
      value = app.package;
    }
    final next = [..._settings.quickApps];
    next[slot - 1] = value;
    return _applySettings(
      _settings.copyWith(quickApps: next),
      'quick $slot: ${quickAppLabel(value)}',
    );
  }

  /// "camera", "assistant" or the app's label.
  String quickAppLabel(String value) => value.startsWith('@')
      ? value.substring(1)
      : _apps.where((x) => x.package == value).firstOrNull?.label ?? value;

  Future<CommandResult> _alias(List<String> a) async {
    final raw = a.join(' ');
    final eq = raw.indexOf('=');
    if (eq <= 0 || raw.substring(eq + 1).trim().isEmpty)
      return _usage('alias <name> = <command>');
    final n = raw.substring(0, eq).trim();
    if (!RegExp(r'^[a-z][a-z0-9_-]*$').hasMatch(n))
      return _usage('alias <name> = <command>');
    final m = {..._settings.aliases, n: raw.substring(eq + 1).trim()};
    _settings = _settings.copyWith(aliases: m);
    await _saveSettings();
    return CommandResult.out('alias $n defined');
  }

  Future<CommandResult> _unalias(List<String> a) async {
    if (a.length != 1 || !_settings.aliases.containsKey(a.first))
      return CommandResult.err('unalias: no such alias: ${a.join(' ')}');
    final m = {..._settings.aliases}..remove(a.first);
    _settings = _settings.copyWith(aliases: m);
    await _saveSettings();
    return CommandResult.out('alias ${a.first} removed');
  }

  Future<CommandResult> _search(List<String> a) async {
    if (a.isEmpty) return _usage('search <text>');
    await platform.searchWeb(a.join(' '));
    return CommandResult.out('searching the web...');
  }

  Future<CommandResult> _setup(List<String> a) async {
    if (a.isNotEmpty) return _usage('setup');
    if (_bootstrapSetupInProgress) {
      return CommandResult.err('setup already in progress');
    }
    BootstrapAsset bootstrap;
    try {
      bootstrap = bootstrapAsset();
    } on UnsupportedError catch (e) {
      return CommandResult.err('$e');
    }
    _bootstrapSetupInProgress = true;
    unawaited(
      platform
          .installBootstrap(bootstrap.url, bootstrap.sha256)
          .catchError((_) {})
          .whenComplete(() => _bootstrapSetupInProgress = false),
    );
    return CommandResult.out(kBootstrapSetupText(bootstrap));
  }

  Future<CommandResult> _music(List<String> a) async {
    if (!await platform.hasPermission(LauncherPermission.music)) {
      return CommandResult.err(
        'music: needs notification access. run: permissions music',
      );
    }
    if (a.length > 1 ||
        a.isNotEmpty &&
            !{'play', 'pause', 'toggle', 'next', 'prev'}.contains(a.single)) {
      return _usage('music [play|pause|toggle|next|prev]');
    }
    if (a.isEmpty) {
      final state = await platform.currentMusicState();
      if (state == null || state.title.trim().isEmpty) {
        return CommandResult.out('nothing playing');
      }
      final artist = state.artist.trim();
      final source = state.appLabel.trim().isEmpty
          ? state.package
          : state.appLabel;
      return CommandResult.out(
        '${state.title}${artist.isEmpty ? '' : ' — $artist'}  $source',
      );
    }
    final ok = await platform.controlMusic(a.single);
    return ok
        ? CommandResult.out('music: ${a.single}')
        : CommandResult.err('music: ${a.single} unavailable');
  }

  Future<CommandResult> _export(List<String> a) async {
    if (a.length != 1 || a.first != 'settings')
      return _usage('export settings');
    final root = await platform.externalStorageRoot();
    try {
      await File('$root/terminal-launcher-settings.json')
          .writeAsString(jsonEncode(_settings.toJson()));
    } on FileSystemException {
      return CommandResult.err('export settings: could not write file');
    }
    return CommandResult.out(
      'settings exported to $root/terminal-launcher-settings.json',
    );
  }

  Future<CommandResult> _import(List<String> a) async {
    if (a.length != 2 || a.first != 'settings')
      return _usage('import settings <file>');
    String? raw = await store.read(a[1]);
    if (raw == null) {
      try {
        raw = await File(a[1]).readAsString();
      } on FileSystemException {
        raw = null;
      }
    }
    if (raw == null) return CommandResult.err('import: no such file: ${a[1]}');
    try {
      _settings = Settings.fromJson(
        (jsonDecode(raw) as Map).cast<String, Object?>(),
      );
      await _saveSettings();
      return CommandResult.out('settings imported');
    } catch (_) {
      return CommandResult.err('import: invalid settings file');
    }
  }

  Future<CommandResult> _agent(List<String> a) async {
    final sub = a.isEmpty ? 'status' : a.first.toLowerCase();
    final rest = a.skip(1).toList();
    switch (sub) {
      case 'status':
        return const CommandResult(
          agent: AgentRequest(AgentRequestKind.status),
        );
      case 'profile':
      case 'profiles':
        final profiles = _settings.apiProfiles;
        final want = rest.join(' ').trim().toLowerCase();
        if (want.isEmpty) {
          if (profiles.isEmpty) {
            return CommandResult.out(
              'API profiles: none yet. add one: settings > agent > API profiles',
            );
          }
          return CommandResult(
            lines: [
              for (final p in profiles)
                LogLine(
                  '${p.id == _settings.apiActiveProfile ? '*' : ' '} ${p.name}  (${p.provider}${p.model.isEmpty ? '' : ', ${p.model}'})',
                ),
              const LogLine('use one: agent profile <name>'),
            ],
          );
        }
        final match = [
          for (final p in profiles)
            if (p.name.toLowerCase() == want) p,
        ];
        final pick = match.isNotEmpty
            ? match.first
            : profiles
                      .where((p) => p.name.toLowerCase().startsWith(want))
                      .length ==
                  1
            ? profiles.firstWhere((p) => p.name.toLowerCase().startsWith(want))
            : null;
        if (pick == null) {
          return CommandResult.err(
            'agent profile: no profile "$want" (${profiles.map((p) => p.name).join(', ')})',
          );
        }
        _settings = _settings.copyWith(
          apiActiveProfile: pick.id,
          agentBackend: 'api',
        );
        await _saveSettings();
        return CommandResult(
          lines: [LogLine('agent: api, profile ${pick.name}')],
          settings: _settings,
          agent: const AgentRequest(AgentRequestKind.status),
        );
      case 'use':
        final b = rest.isEmpty ? '' : rest.first.toLowerCase();
        if (!_settings.agentChoices.contains(b))
          return _usage('agent use <${_settings.agentChoices.join('|')}>');
        // Each agent has its own models: a new choice starts on its default.
        _settings = _settings.copyWith(
          agentBackend: b,
          agentModel: b == _settings.agentBackend ? null : '',
        );
        await _saveSettings();
        return CommandResult(
          lines: [
            LogLine(
              _settings.customAgent(b) == null
                  ? 'agent: $b'
                  : 'agent: $b (your command: ${_settings.customAgent(b)!.command})',
            ),
          ],
          settings: _settings,
          agent: const AgentRequest(AgentRequestKind.status),
        );
      case 'login':
        final b = rest.isEmpty
            ? _settings.agentBackend
            : rest.first.toLowerCase();
        if (b == 'api')
          return const CommandResult(
            lines: [LogLine('API agent: add its key in settings > agent')],
          );
        if (!Settings.agentBackends.contains(b))
          return _usage('agent login [claude|codex|agy|grok]');
        return CommandResult(agent: AgentRequest(AgentRequestKind.login, b));
      case 'new':
      case 'reset':
        return const CommandResult(agent: AgentRequest(AgentRequestKind.reset));
      case 'model':
        final m = rest.join(' ').trim();
        if (m.isEmpty) {
          return CommandResult.out(
            'agent model: ${_settings.agentModel.isEmpty ? 'default' : _settings.agentModel}   set: agent model <name|default>',
          );
        }
        _settings = _settings.copyWith(agentModel: m == 'default' ? '' : m);
        await _saveSettings();
        return CommandResult(
          lines: [
            LogLine(
              m == 'default' ? 'agent model: default' : 'agent model: $m',
            ),
          ],
          settings: _settings,
        );
      case 'open':
        return const CommandResult(agent: AgentRequest(AgentRequestKind.open));
      case 'install':
        return const CommandResult(
          agent: AgentRequest(AgentRequestKind.install),
        );
      case 'stop':
        return const CommandResult(agent: AgentRequest(AgentRequestKind.stop));
      default:
        return _usage(_helpText['agent']!);
    }
  }

  Future<CommandResult> _voice(List<String> a) async {
    if (a.isEmpty)
      return const CommandResult(agent: AgentRequest(AgentRequestKind.voice));
    switch (a.first.toLowerCase()) {
      case 'on':
      case 'off':
        return CommandResult(
          agent: AgentRequest(AgentRequestKind.voice, a.first.toLowerCase()),
        );
      case 'provider':
      case 'use':
        final v = a.length < 2 ? '' : a[1].toLowerCase();
        if (!Settings.voiceProviders.contains(v)) {
          return _usage(
            'voice provider <${Settings.voiceProviders.join('|')}>',
          );
        }
        _settings = _settings.copyWith(voiceProvider: v);
        await _saveSettings();
        return CommandResult(
          lines: [
            LogLine(
              v == 'agent'
                  ? 'voice: answered by the agent (${_settings.agentBackend})'
                  : v == 'server'
                  ? 'voice: your own voice server (SSH) hears and speaks, ${_settings.agentBackend} answers'
                        '${_settings.speechServerTarget.isEmpty ? '. set it up: voice server <ssh target> <command>' : ' (${_settings.speechServerTarget})'}'
                  : 'voice: answered by $v (needs its API key: long press the home screen, agent)',
            ),
          ],
          settings: _settings,
        );
      case 'trigger':
        // The headset's voice button or the side button's long press starts and stops voice.
        final v = a.length < 2 ? '' : a[1].toLowerCase();
        if (v != 'on' && v != 'off') {
          return CommandResult(
            lines: [
              LogLine(
                'voice trigger: ${_settings.voiceTrigger ? 'on' : 'off'}. voice trigger <on|off>',
              ),
            ],
          );
        }
        _settings = _settings.copyWith(voiceTrigger: v == 'on');
        await _saveSettings();
        return CommandResult(
          lines: [
            LogLine(
              v == 'on'
                  ? 'voice trigger: on. now $voiceTriggerSetup'
                  : 'voice trigger: off',
            ),
          ],
          settings: _settings,
        );
      case 'server':
        // Custom voice server (SSH): where the user's speech server is, and its command.
        if (a.length < 2) {
          return CommandResult(
            lines: [
              LogLine(
                _settings.speechServerTarget.isEmpty
                    ? 'voice server: not set. voice server <ssh alias, user@host or user@host:port> <command>'
                    : 'voice server: ${_settings.speechServerTarget}, runs '
                          '${_settings.speechServerCommand.isEmpty ? '(no command set)' : _settings.speechServerCommand}',
              ),
            ],
          );
        }
        if (a[1] == 'off' || a[1] == 'clear') {
          _settings = _settings.copyWith(
            speechServerTarget: '',
            speechServerCommand: '',
          );
          await _saveSettings();
          return CommandResult(
            lines: [const LogLine('voice server: cleared')],
            settings: _settings,
          );
        }
        final next = _settings.copyWith(
          speechServerTarget: a[1],
          speechServerCommand: a.length > 2 ? a.skip(2).join(' ') : null,
        );
        final problem = _settingsError(next);
        if (problem != null) return _usage(problem);
        _settings = next;
        await _saveSettings();
        return CommandResult(
          lines: [
            LogLine(
              'voice server: ${_settings.speechServerTarget}'
              '${_settings.speechServerCommand.isEmpty ? '. give its command too: voice server <target> <command>' : ', runs ${_settings.speechServerCommand}'}'
              '${_settings.voiceProvider == 'server' ? '' : '. use it: voice provider server'}',
            ),
          ],
          settings: _settings,
        );
      case 'speaker':
        // agy's live voice: the voice it speaks with (kept in agy's own settings).
        return CommandResult(
          agent: AgentRequest(
            AgentRequestKind.voice,
            'speaker ${a.skip(1).join(' ').trim()}'.trim(),
          ),
        );
      case 'model':
        final m = a.skip(1).join(' ').trim();
        _settings = _settings.copyWith(voiceModel: m == 'default' ? '' : m);
        await _saveSettings();
        return CommandResult(
          lines: [
            LogLine(
              m.isEmpty || m == 'default'
                  ? 'voice model: default'
                  : 'voice model: $m',
            ),
          ],
          settings: _settings,
        );
      default:
        return _usage(_helpText['voice']!);
    }
  }

  /// `update`: check now; `update install`: download and install;
  /// `update notes`: the latest release's notes.
  Future<CommandResult> _update(List<String> a) async {
    final updates = this.updates;
    if (updates == null) return CommandResult.err('update: not available here');
    final sub = a.isEmpty ? '' : a.first.toLowerCase();
    switch (sub) {
      case '':
      case 'check':
        if (a.length > 1) return _usage(_helpText['update']!);
        final r = await updates.check();
        if (r == null) {
          return CommandResult.err("update: couldn't reach GitHub");
        }
        return CommandResult(
          lines: [
            LogLine('current ${r.current}, latest ${r.latest}'),
            LogLine(
              r.update == null
                  ? 'up to date'
                  : r.update!.apkUrl == null
                  ? 'update available: ${r.latest} (no APK for this phone)'
                  : 'update available: ${r.latest}. run: update install',
            ),
          ],
        );
      case 'install':
        if (a.length > 1) return _usage(_helpText['update']!);
        return CommandResult.out('update: ${await updates.install()}');
      case 'notes':
        if (a.length > 1) return _usage(_helpText['update']!);
        final n = await updates.latestNotes();
        if (n == null)
          return CommandResult.err("update: couldn't reach GitHub");
        return CommandResult(
          lines: [
            LogLine("what's new in ${n.version}"),
            for (final line in n.notes.trim().split('\n')) LogLine(line),
          ],
        );
      default:
        return _usage(_helpText['update']!);
    }
  }

  CommandResult _help(List<String> a) {
    if (a.isNotEmpty && !_helpText.containsKey(a.first))
      return CommandResult.err('help: unknown command: ${a.first}');
    return CommandResult(
      lines: [
        LogLine(a.isEmpty ? _helpText.keys.join('  ') : _helpText[a.first]!),
      ],
      closePane: true,
    );
  }

  /// `notices`: the new ones in the home strip; `notices clear` reads them all.
  CommandResult _notices(List<String> a) {
    final all = notices;
    if (all == null) return CommandResult.err('notices: not available here');
    if (a.length == 1 && a.first == 'clear') {
      final n = all.markAllOpened();
      return CommandResult.out(
        n == 0 ? 'no new notices' : 'cleared $n notice${n == 1 ? '' : 's'}',
      );
    }
    if (a.isNotEmpty) return _usage('notices [clear]');
    final fresh = all.unopened;
    if (fresh.isEmpty) return CommandResult.out('no new notices');
    final now = DateTime.now();
    return CommandResult(
      lines: [
        for (final n in fresh)
          LogLine(
            '${n.kind.name.padRight(9)} ${historyTimeLabel(n.createdAt, now).padRight(12)} ${n.title}',
          ),
      ],
    );
  }

  static const _helpText = {
    'help': 'help [command]',
    'setup': 'setup  (install the fish/bash/git/ssh/apt userland)',
    'clear': 'clear',
    'start': 'start <app>',
    'run': 'run <app>',
    'apps': 'apps',
    'hide': 'hide <app>',
    'unhide': 'unhide <app>',
    'uninstall': 'uninstall <app>  (Android asks you to confirm; several matches: pick a number; never the launcher itself)',
    'call': 'call <name or number>  (a number on its own calls it too)',
    'agent': 'agent [status|use <claude|codex|agy|api>|profile [name]|model <name|default>|login [name]|new|open|install|stop]  (anything that is not a command goes to the agent; /clear starts a new conversation)',
    'ask':
        'ask <anything>  (to the agent, even if it starts with a command name)',
    'voice': 'voice [on|off]  or  voice provider <agent|google|openai|grok|server>  or  voice server <ssh target> <command>  or  voice trigger <on|off>  or  voice model <name|default>  or  voice speaker [name]  (agy)',
    'notices': 'notices [clear]  (the new ones under the calendar; clear marks them read)',
    'sms': 'sms <name>',
    'callhistory': 'callhistory [missed|name]',
    'reels': 'reels <app> <block|allow>',
    'music': 'music [play|pause|toggle|next|prev]',
    'permissions': 'permissions [name|all]',
    'accent': 'accent <colour>',
    'bg': 'bg <system|black|image|add|next|prev|list>  or  bg dim <0-90>  or  bg remove <n>',
    'font': 'font <name>',
    'theme': 'theme <cocoa|midnight|graphite>',
    'home':
        'home <add|rm> <app>  or  home list  (apps pinned on the home screen)',
    'glitch': 'glitch <on|off>',
    'banner': 'banner <text>',
    'clock': 'clock <12h|24h>',
    'quick': 'quick <1|2> <app|camera|assistant>',
    'alias': 'alias <name> = <command>',
    'unalias': 'unalias <name>',
    'search': 'search <text>',
    'settings': 'settings',
    'update': 'update [install|notes]  (check for a newer release; install it; its notes)',
    'export': 'export settings',
    'import': 'import settings <file>',
    'ls': 'ls [options] [dir]',
    'cd': 'cd [dir]',
    'pwd': 'pwd',
    'open': 'open <file>',
    'cat': 'cat <file>',
    'mkdir': 'mkdir <name>',
    'touch': 'touch <name>',
    'cp': 'cp [-r] [-f] <from> <to>',
    'mv': 'mv [-f] <from> <to>',
    'rm': 'rm [-r] <name>',
    'find': 'find <text>',
  };

  @override
  List<Suggestion> suggest(String line) {
    // A cleared prompt shows no suggestions; they come back as you type.
    if (line.trim().isEmpty) return const [];
    final taskHits = TaskMatcher.suggest(line, _settings.namedTasks);
    if (line.trimLeft().startsWith('/')) {
      final clearMatch = '/clear'.startsWith(line.trim().toLowerCase())
          ? const [Suggestion('/clear', '/clear ')]
          : const <Suggestion>[];
      return [...taskHits, ...clearMatch].take(4).toList();
    }
    final t = _tokenise(line);
    final trailing = line.isEmpty || RegExp(r'\s$').hasMatch(line);
    final partial = trailing ? '' : (t.isEmpty ? '' : t.last);
    final candidates = <String>[];
    // Candidates that name an app, by the text shown: tagged with its package.
    var appPackages = const <String, String>{};
    final first = t.isEmpty || (t.length == 1 && !trailing);
    if (isPhoneNumber(line)) {
      return [Suggestion('call ${line.trim()}', 'call ${line.trim()}')];
    }
    if (first) {
      final commandCandidates = ranked(partial, _helpText.keys, (x) => x);
      final aliasCandidates = ranked(partial, _settings.aliases.keys, (x) => x);
      final appCandidates = ranked(
        partial,
        _visibleApps.map((x) => 'start ${x.label}'),
        (x) => x,
      );
      appPackages = {
        for (final x in _visibleApps) 'start ${x.label}': x.package,
      };
      candidates
        ..addAll(commandCandidates)
        ..addAll(aliasCandidates)
        ..addAll(appCandidates);
    } else {
      final cmd = t.first;
      // Which argument the cursor is on (0 = the first after the command).
      final argIndex = trailing ? t.length - 1 : t.length - 2;
      if (cmd == 'start' || cmd == 'run') {
        candidates.addAll(_visibleApps.map((x) => x.label));
        if (argIndex == 0)
          appPackages = {for (final x in _visibleApps) x.label: x.package};
      } else if (cmd == 'hide')
        candidates.addAll(_visibleApps.map((x) => x.label));
      else if (cmd == 'uninstall')
        candidates.addAll(
          _apps.where((x) => x.package != selfPackage).map((x) => x.label),
        );
      else if (cmd == 'unhide')
        candidates.addAll(
          _apps
              .where((x) => _settings.hiddenApps.contains(x.package))
              .map((x) => x.label),
        );
      else if ((cmd == 'call' || cmd == 'sms') && isPhoneNumber(partial)) {
        // Digits: the contacts whose number has them, shown with the number.
        final digits = partial.replaceAll(RegExp(r'[^0-9]'), '');
        final hits = <Suggestion>[];
        for (final c in _contacts) {
          for (final n in c.numbers) {
            if (n.number.replaceAll(RegExp(r'[^0-9]'), '').contains(digits)) {
              hits.add(Suggestion('${c.name} ${n.number}', '$cmd ${n.number}'));
              break;
            }
          }
          if (hits.length == 4) break;
        }
        return hits;
      } else if (cmd == 'call' || cmd == 'sms')
        candidates.addAll(_contacts.map((x) => x.name));
      else if (cmd == 'agent' && argIndex == 0)
        candidates.addAll([
          'status',
          'use',
          'profile',
          'model',
          'login',
          'new',
          'open',
          'install',
          'stop',
        ]);
      else if (cmd == 'agent' && argIndex == 1 && t[1] == 'use')
        candidates.addAll(_settings.agentChoices);
      else if (cmd == 'agent' && argIndex == 1 && t[1] == 'profile')
        candidates.addAll(_settings.apiProfiles.map((p) => p.name));
      else if (cmd == 'agent' && argIndex == 1 && t[1] == 'login')
        candidates.addAll(Settings.agentBackends);
      else if (cmd == 'voice' && argIndex == 0)
        candidates.addAll([
          'on',
          'off',
          'provider',
          'server',
          'trigger',
          'model',
          'speaker',
        ]);
      else if (cmd == 'voice' &&
          argIndex == 1 &&
          (t[1] == 'provider' || t[1] == 'use'))
        candidates.addAll(Settings.voiceProviders);
      else if (cmd == 'accent')
        candidates.addAll([
          'rose',
          'green',
          'amber',
          'blue',
          'pink',
          'red',
          'white',
        ]);
      else if (cmd == 'font')
        candidates.addAll(['jetbrains', 'space', 'plex', 'fira', 'vt323']);
      else if (cmd == 'theme')
        candidates.addAll(launcherThemes);
      else if (cmd == 'home' && argIndex == 0)
        candidates.addAll(['add', 'rm', 'list']);
      else if (cmd == 'home' && argIndex >= 1 && t[1] == 'add')
        candidates.addAll(_visibleApps.map((x) => x.label));
      else if (cmd == 'home' && argIndex >= 1 && t[1] == 'rm')
        candidates.addAll(
          _settings.homeApps.map((e) => parseHomeApp(e)?.label ?? ''),
        );
      else if (cmd == 'glitch')
        candidates.addAll(['on', 'off']);
      else if (cmd == 'clock')
        candidates.addAll(['12h', '24h']);
      else if (cmd == 'quick' && t.length == 1)
        candidates.addAll(['1', '2', 'reset']);
      else if (cmd == 'quick' && t.length >= 2 && t[1] != 'reset')
        candidates.addAll([
          'camera',
          'assistant',
          ..._visibleApps.map((x) => x.label),
        ]);
      else if (cmd == 'bg')
        candidates.addAll([
          'system',
          'black',
          'image',
          'add',
          'next',
          'prev',
          'list',
          'remove',
        ]);
      else if (cmd == 'reels' && t.length == 1)
        candidates.addAll([
          'instagram',
          'ig',
          'snapchat',
          'snap',
          'youtube',
          'facebook',
          'tiktok',
          'all',
          'status',
        ]);
      else if (cmd == 'reels' && t.length == 2)
        candidates.addAll(['block', 'allow', 'record']);
      else if (cmd == 'music' && t.length == 1)
        candidates.addAll(['play', 'pause', 'toggle', 'next', 'prev']);
      else if (cmd == 'permissions' && t.length <= 2)
        candidates.addAll([
          'home',
          'phone',
          'contacts',
          'call log',
          'files',
          'accessibility',
          'overlay',
          'battery',
          'music',
          'wifi',
          'bluetooth',
          'sms',
          'location',
          'mic',
          'camera',
          'gallery',
          'dnd',
          'settings',
          'calendar',
          'usage',
        ]);
      else if (_files != null && FileCommands.names.contains(cmd)) {
        final wordStart = line.lastIndexOf(RegExp(r'\s')) + 1;
        final filePartial = line.substring(wordStart);
        candidates.addAll(_files!.complete(filePartial, dirsOnly: cmd == 'cd'));
      }
    }
    final rankedValues = first
        ? candidates
        : ranked(partial, candidates, (x) => x);
    final commandSuggestions = rankedValues
        .take(4)
        .map(
          (x) => Suggestion(
            x,
            first
                ? '$x '
                : '${line.substring(0, line.lastIndexOf(RegExp(r'\s')) + 1)}$x',
            package: appPackages[x],
          ),
        )
        .toList();
    if (taskHits.isEmpty) return commandSuggestions;
    final seen = <String>{};
    return [
      for (final s in [...taskHits, ...commandSuggestions])
        if (seen.add(s.display)) s,
    ].take(6).toList();
  }

  @override
  List<AppInfo> searchApps(String line) {
    if (line.trim().isEmpty || isPhoneNumber(line)) return const [];
    if (line.trimLeft().startsWith('/')) return const [];
    final t = _tokenise(line);
    if (t.isEmpty) return const [];
    final head = t.first.toLowerCase();
    final trailing = RegExp(r'\s$').hasMatch(line);
    final command =
        _helpText.containsKey(head) || _settings.aliases.containsKey(head);
    final String query;
    var loose = true;
    if ((head == 'start' || head == 'run') && (t.length > 1 || trailing)) {
      // `start ` alone lists the apps; `start chr` searches.
      query = t.skip(1).join(' ');
    } else if (t.length == 1 && !(trailing && command)) {
      // One word: an app name or the start of a command; the grid shows the apps.
      query = t.first;
    } else if (command) {
      // A command with arguments (`home add chrome`): not an app search.
      return const [];
    } else {
      // A few words: only names they start ("google ma" -> Google Maps), so
      // a sentence for the agent does not fill the grid.
      query = t.join(' ');
      loose = false;
    }
    final hits = loose
        ? ranked(query, _visibleApps, (a) => a.label)
        : _visibleApps.where((a) => matchRank(query, a.label) <= 2).toList();
    return hits.take(appSearchLimit).toList();
  }

  /// Reads the app list again. Calls that overlap (an install sends ADDED,
  /// CHANGED and REPLACED at once) share one read plus one more after it, and
  /// the list is swapped whole, so a search never sees it empty or doubled.
  /// A failed read keeps the old list.
  Future<void> _reloadApps() {
    if (_appsLoading case final loading?) {
      _appsReloadAgain = true;
      return loading;
    }
    return _appsLoading = () async {
      try {
        do {
          _appsReloadAgain = false;
          final fresh = disambiguate(await platform.listApps());
          _apps
            ..clear()
            ..addAll(fresh);
          warmMatcher(_apps.map((a) => a.label));
          _appsLoadedAt = DateTime.now();
        } while (_appsReloadAgain);
      } catch (_) {
      } finally {
        _appsLoading = null;
      }
    }();
  }

  @override
  Future<void> refreshApps({bool force = false}) async {
    final loadedAt = _appsLoadedAt;
    if (!force &&
        loadedAt != null &&
        DateTime.now().difference(loadedAt) < appsStaleAfter) {
      return;
    }
    await _reloadApps();
    _changes.add(null);
  }

  /// Icon size in real pixels: home draws icons 22 dp wide, 88 px on the
  /// densest phones (4x). At 28 px they were blown up and blurry.
  static const _iconPixels = 96;

  @override
  Future<List<int>?> iconFor(String package) async =>
      (await platform.appIcon(package, _iconPixels));
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
