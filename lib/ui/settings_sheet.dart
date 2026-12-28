import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:hugeicons/hugeicons.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../agent/agent_cli.dart';
import '../agent/api/api_agent.dart';
import '../agent/api/api_thinking.dart';
import '../agent/named_task.dart';
import '../agent/scheduled_task.dart';
import '../agent/voice_api.dart';
import '../core/contracts.dart';
import '../core/agent_platform.dart';
import 'launcher_palette.dart';
import 'home_agent.dart';
import 'settings/settings_widgets.dart';

enum SettingsCategory {
  wallpaper,
  colours,
  text,
  clock,
  keys,
  reels,
  permissions,
  quick,
  agent,
}

/// The controls for one edit-mode category. Keeping each sheet small means the
/// route only builds the controls that are currently visible.
class SettingsSheet extends StatefulWidget {
  const SettingsSheet({
    super.key,
    required this.category,
    required this.shell,
    this.platform,
    this.controller,
    this.agent,
    this.apiKeyRead,
    this.apiKeyWrite,
    this.apiKeyDelete,
    this.apiConnectionTest,
    this.clock = DateTime.now,
    this.onExitToHome,
    this.tasksDir,
  });

  /// The home bar's agent (agent category: logins, voice keys, tasks).
  final HomeAgent? agent;
  final Future<String?> Function(String provider)? apiKeyRead;
  final Future<void> Function(String provider, String key)? apiKeyWrite;
  final Future<void> Function(String provider)? apiKeyDelete;
  final Future<String?> Function(ApiAgentConfig config)? apiConnectionTest;
  final DateTime Function() clock;
  final VoidCallback? onExitToHome;
  final String? tasksDir;
  final SettingsCategory category;
  final ShellApi shell;
  final PlatformServices? platform;
  final ScrollController? controller;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet>
    with WidgetsBindingObserver {
  // This is deliberately sheet-local: opening another settings category starts
  // there as usual, while switching between Agent tabs never loses its place.
  String _agentTab = 'agent';
  Future<void> _serial = Future<void>.value();
  late String _banner;
  String? _bannerError;
  String? _accentError;
  Uint8List? _lockWallpaperPreview;
  String? _lockWallpaperMessage;
  Map<LauncherPermission, bool> _permissions = {};
  List<AppInfo> _apps = const [];

  /// The user's agent being edited: null none, '' a new one, else its name.
  String? _agentEditing;
  String _draftName = '';
  String _draftCommand = '';
  String _draftWorkdir = '';
  String? _agentError;

  // --- API profiles UI state ---
  /// The profile being edited (a copy; saved on "save"), or null.
  ApiProfile? _profileDraft;
  bool _profileIsNew = false;

  /// A new profile's name follows its provider until the user types one.
  bool _profileNameAuto = false;

  /// A key typed in the editor (saved with the profile), never shown again.
  String _profileKeyDraft = '';

  /// "clear key" was pressed: the saved key goes on save.
  bool _profileKeyCleared = false;
  String? _profileError;
  String? _profileTest;
  bool _profileTestOk = false;
  bool _profileTesting = false;
  bool _profileConfirmDelete = false;

  /// The last characters of each saved key, by key name (for recognising it).
  Map<String, String> _keyTails = const {};

  // --- Named tasks UI state ---
  bool _addingNamedTask = false;
  String _newTaskName = '';
  String? _namedTaskError;
  String? _editingTaskSlug;
  String _editTaskName = '';
  String _editTaskSteps = '';

  // --- Scheduled tasks UI state ---
  static int _scheduleCounter = 0;
  String? _scheduleEditingId; // null: closed, '': new, else existing id
  String _schedKind = 'task'; // 'task' | 'prompt'
  String? _schedTaskSlug;
  String _schedPrompt = '';
  String _schedName = '';
  String _schedDate = '';
  String _schedTime = '09:00';
  ScheduleRepeat _schedRepeat = ScheduleRepeat.once;
  Set<int> _schedWeekdays = {1};
  int _schedDayOfMonth = 1;
  String? _scheduleError;
  bool _canExactAlarms = true;

  List<_FeedbackNote> _feedback = const [];
  Set<String> _openedFeedbackNames = {};
  _FeedbackNote? _openedFeedback;
  String _feedbackBody = '';
  bool _feedbackLoading = false;

  @override
  void initState() {
    super.initState();
    _banner = widget.shell.settings.banner;
    WidgetsBinding.instance.addObserver(this);
    if (widget.category == SettingsCategory.permissions) _refreshPermissions();
    if (widget.category == SettingsCategory.quick) _loadApps();
    if (widget.category == SettingsCategory.wallpaper) {
      _loadLockWallpaperPreview();
    }
    if (widget.category == SettingsCategory.agent) {
      _loadKeyTails();
      _refreshExactAlarms();
      _loadFeedback();
    }
  }

  static String _shellQuote(String value) =>
      "'${value.replaceAll("'", r"'\\''")}'";

  Future<void> _loadFeedback() async {
    final agent = widget.agent;
    if (agent == null) return;
    setState(() => _feedbackLoading = true);
    final prefs = widget.platform is AgentFeedbackPrefsPlatform
        ? widget.platform as AgentFeedbackPrefsPlatform
        : null;
    final opened = prefs == null
        ? <String>{}
        : await prefs.openedFeedbackNotes();
    final raw = await agent.userlandText(
      r'find "$HOME/feedback" -maxdepth 1 -type f -name "*.md" -printf "%f\t%T@\n" 2>/dev/null | sort -t $"\t" -k2,2nr',
    );
    final notes = <_FeedbackNote>[];
    for (final line in raw.split('\n')) {
      final p = line.split('\t');
      if (p.length < 2 || !RegExp(r'^\d{8}[-_]\d{6}.*\.md$').hasMatch(p.first))
        continue;
      notes.add(_FeedbackNote(p.first, double.tryParse(p[1]) ?? 0));
    }
    if (mounted)
      setState(() {
        _feedback = notes;
        _openedFeedbackNames = opened;
        _feedbackLoading = false;
      });
  }

  Future<void> _openFeedback(_FeedbackNote note) async {
    final agent = widget.agent;
    if (agent == null) return;
    final prefs = widget.platform is AgentFeedbackPrefsPlatform
        ? widget.platform as AgentFeedbackPrefsPlatform
        : null;
    final name = _shellQuote(note.name);
    final body = await agent.userlandText('cat -- "\$HOME/feedback/"$name');
    if (mounted)
      setState(() {
        _openedFeedback = note;
        _feedbackBody = body;
        _openedFeedbackNames = {..._openedFeedbackNames, note.name};
      });
    if (prefs != null) await prefs.setOpenedFeedbackNotes(_openedFeedbackNames);
  }

  Future<void> _deleteFeedback(_FeedbackNote note) async {
    final agent = widget.agent;
    if (agent == null) return;
    await agent.userlandText(
      'rm -f -- "\$HOME/feedback/"${_shellQuote(note.name)}',
    );
    if (mounted)
      setState(() {
        if (_openedFeedback == note) {
          _openedFeedback = null;
          _feedbackBody = '';
        }
      });
    await _loadFeedback();
  }

  Future<void> _shareFeedback(_FeedbackNote note) async {
    final root = widget.agent?.userlandRoot;
    final share = widget.platform is AgentFeedbackSharePlatform
        ? widget.platform as AgentFeedbackSharePlatform
        : null;
    if (root == null || share == null) return;
    await share.shareFeedbackFile('$root/root/feedback/${note.name}');
  }

  ApiKeyStore? get _keyStore =>
      widget.platform is ApiKeyStore ? widget.platform as ApiKeyStore : null;

  Future<String?> _apiRead(String provider) =>
      widget.apiKeyRead?.call(provider) ??
      _keyStore?.getApiKey(provider) ??
      Future.value(null);

  /// The last four characters of a saved key, for recognising it; nothing of
  /// a short key (it would give too much of it away).
  static String _keyTail(String? key) => key == null || key.isEmpty
      ? ''
      : (key.length > 12 ? key.substring(key.length - 4) : '…');

  Future<void> _loadKeyTails() async {
    final tails = <String, String>{};
    for (final p in widget.shell.settings.apiProfiles) {
      final key = await _apiRead(p.keyName).catchError((_) => null);
      tails[p.keyName] = _keyTail(key);
    }
    if (mounted) setState(() => _keyTails = tails);
  }

  Future<void> _apiWrite(String keyName, String key) async {
    final write = widget.apiKeyWrite;
    if (write != null) {
      await write(keyName, key);
    } else {
      await _keyStore?.setApiKey(keyName, key);
    }
  }

  Future<void> _apiDelete(String keyName) async {
    final delete = widget.apiKeyDelete;
    if (delete != null) {
      await delete(keyName);
    } else {
      await _keyStore?.deleteApiKey(keyName);
    }
  }

  Future<void> _loadLockWallpaperPreview() async {
    try {
      final preview = await widget.platform?.lockScreenWallpaper(180);
      if (mounted) setState(() => _lockWallpaperPreview = preview);
    } catch (_) {
      // Android may deliberately withhold lock-wallpaper pixels.
    }
  }

  Future<void> _setLockWallpaper(String? path) async {
    if (path == null || path.isEmpty) {
      setState(
        () => _lockWallpaperMessage = 'choose a launcher wallpaper first',
      );
      return;
    }
    final platform = widget.platform;
    if (platform == null) return;
    try {
      await platform.setLockWallpaper(path);
      debugPrint('lock screen updated');
      if (mounted) {
        setState(() => _lockWallpaperMessage = 'lock screen updated');
        await _loadLockWallpaperPreview();
      }
    } catch (error) {
      debugPrint('lock screen wallpaper error: $error');
      if (mounted) setState(() => _lockWallpaperMessage = error.toString());
    }
  }

  Future<void> _loadApps() async {
    try {
      final apps = await widget.platform?.listApps() ?? const <AppInfo>[];
      final sorted = [
        ...apps,
      ]..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
      if (mounted) setState(() => _apps = sorted);
    } catch (_) {
      // No list: camera and assistant can still be chosen.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        widget.category == SettingsCategory.permissions) {
      _refreshPermissions();
    }
    if (state == AppLifecycleState.resumed &&
        widget.category == SettingsCategory.agent) {
      _refreshExactAlarms();
    }
  }

  Future<void> _refreshPermissions() async {
    final platform = widget.platform;
    if (platform == null) return;
    final values = <LauncherPermission, bool>{};
    for (final permission in LauncherPermission.values) {
      try {
        values[permission] = await platform.hasPermission(permission);
      } catch (_) {
        values[permission] = false;
      }
    }
    if (mounted) setState(() => _permissions = values);
  }

  void _enqueue(Future<CommandResult> Function() action, {String? errorField}) {
    _serial = _serial.then((_) async {
      CommandResult result;
      try {
        result = await action();
      } catch (_) {
        result = CommandResult.err('settings update failed');
      }
      if (!mounted) return;
      final error = result.lines
          .where((line) => line.kind == LineKind.error)
          .map((line) => line.text)
          .firstOrNull;
      setState(() {
        if (errorField == 'banner') _bannerError = error;
        if (errorField == 'accent') _accentError = error;
      });
    });
  }

  void _changeSettings(
    Settings Function(Settings current) change, {
    String? errorField,
  }) {
    _enqueue(
      () => widget.shell.updateSettings(change(widget.shell.settings)),
      errorField: errorField,
    );
  }

  void _run(String command, {String? errorField}) =>
      _enqueue(() => widget.shell.run(command), errorField: errorField);

  void _bannerChanged(String value) {
    setState(() {
      _banner = value;
      _bannerError = null;
    });
    _changeSettings((s) => s.copyWith(banner: value), errorField: 'banner');
  }

  void _accentChanged(String value) {
    final color = uiHexToColor(value);
    if (color == null) return;
    setState(() => _accentError = null);
    _changeSettings(
      (s) => s.copyWith(accent: color.toARGB32()),
      errorField: 'accent',
    );
  }

  /// A setting whose control is wide: it sits under the text.
  Widget _settingRow(
    BuildContext context,
    String title,
    Widget child, {
    String? hint,
    String? error,
  }) => SettingsRow(title: title, hint: hint, error: error, child: child);

  /// The last row of an editor: what is wrong, then its buttons.
  Widget _actionsRow(
    BuildContext context,
    List<Widget> actions, {
    String? error,
  }) => SettingsRow(
    error: error,
    child: Wrap(
      spacing: context.ui.space2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: actions,
    ),
  );

  /// Icon buttons at a row's end; their touch area reaches past the row's text
  /// edge so the last icon sits on it.
  Widget _iconActions(List<Widget> actions) => Transform.translate(
    offset: Offset(uiTouchPlatform(context) ? 12 : 4, 0),
    child: Row(mainAxisSize: MainAxisSize.min, children: actions),
  );

  /// An action that stays quiet until it is wanted: an icon.
  Widget _iconAction(
    String key,
    UiIconData icon,
    String label,
    VoidCallback onPressed,
  ) => UiIconButton(
    key: ValueKey(key),
    icon: UiIcon(icon, size: 18),
    iconColor: context.ui.textMuted,
    label: label,
    size: UiSize.sm,
    onPressed: onPressed,
  );

  @override
  Widget build(BuildContext context) {
    final settings = widget.shell.settings;
    final agent = widget.category == SettingsCategory.agent;
    final list = ListView(
      // Each tab is its own list and comes back where it was left.
      key: PageStorageKey(
        'settings-${agent ? _agentTab : widget.category.name}',
      ),
      controller: widget.controller,
      padding: EdgeInsets.fromLTRB(
        context.ui.space4,
        context.ui.space3,
        context.ui.space4,
        context.ui.space4,
      ),
      // The title bar names the section; no second heading here.
      children: switch (widget.category) {
        SettingsCategory.wallpaper => _wallpaper(context, settings),
        SettingsCategory.colours => _colours(context, settings),
        SettingsCategory.text => _text(context, settings),
        SettingsCategory.clock => _clock(context, settings),
        SettingsCategory.keys => _keys(context, settings),
        SettingsCategory.reels => _reels(context, settings),
        SettingsCategory.permissions => _permissionsSection(context),
        SettingsCategory.quick => _quick(context, settings),
        SettingsCategory.agent => switch (_agentTab) {
          'voice' => _voiceSection(context, settings),
          'tasks' => _namedTasksSection(context, settings),
          'schedules' => _scheduledTasksSection(context, settings),
          'feedback' => _feedbackSection(context),
          _ => _agentSettingsSections(context, settings),
        },
      },
    );
    if (!agent) return list;
    return Column(
      children: [
        SettingsTabs(
          key: const ValueKey('agent-settings-tabs'),
          label: 'Agent settings',
          value: _agentTab,
          onChanged: (tab) {
            FocusManager.instance.primaryFocus?.unfocus();
            setState(() => _agentTab = tab);
          },
          tabs: [
            (
              id: 'agent',
              label: 'agent',
              icon: HugeIcons.strokeRoundedAiBrain01,
              badge: 0,
            ),
            (
              id: 'voice',
              label: 'voice',
              icon: HugeIcons.strokeRoundedMic01,
              badge: 0,
            ),
            (
              id: 'tasks',
              label: 'tasks',
              icon: HugeIcons.strokeRoundedCheckList,
              badge: 0,
            ),
            (
              id: 'schedules',
              label: 'schedules',
              icon: HugeIcons.strokeRoundedCalendar03,
              badge: 0,
            ),
            (
              id: 'feedback',
              label: 'feedback',
              icon: HugeIcons.strokeRoundedNote01,
              badge: _unreadFeedbackCount,
            ),
          ],
        ),
        Expanded(child: list),
      ],
    );
  }

  List<Widget> _wallpaper(BuildContext context, Settings settings) => [
    SettingsGroup(
      title: 'home screen',
      children: [
        _settingRow(
          context,
          'background',
          SettingsChoices<BgMode>(
            label: 'Wallpaper mode',
            value: settings.bgMode,
            options: const [
              UiSegmentedOption(value: BgMode.system, label: 'system'),
              UiSegmentedOption(value: BgMode.black, label: 'black'),
              UiSegmentedOption(value: BgMode.image, label: 'image'),
            ],
            onChanged: (mode) => _run(
              mode == BgMode.image && settings.wallpapers.isEmpty
                  ? 'bg add'
                  : 'bg ${mode.name}',
            ),
          ),
        ),
        if (settings.bgMode == BgMode.image)
          _settingRow(
            context,
            'images',
            Padding(
              padding: EdgeInsets.symmetric(vertical: context.ui.space2),
              child: _wallpaperGrid(context, settings),
            ),
            hint: 'tap to select · × to remove',
          ),
        _settingRow(
          context,
          'dim',
          UiSlider(
            value: settings.dim.toDouble(),
            min: 0,
            max: 90,
            step: 1,
            label: 'Wallpaper dim',
            format: (value) => '${value.round()}%',
            onChanged: (value) => _run('bg dim ${value.round()}'),
          ),
        ),
        SettingsRow(
          title: 'show app names',
          trailing: UiSwitch(
            key: const ValueKey('show-app-labels'),
            value: settings.showAppLabels,
            semanticLabel: 'show app names',
            size: UiSize.sm,
            onChanged: (value) =>
                _changeSettings((s) => s.copyWith(showAppLabels: value)),
          ),
        ),
      ],
    ),
    SettingsGroup(
      title: 'lock screen',
      children: [
        SettingsRow(
          key: const ValueKey('lock-screen-wallpaper'),
          title: 'picture',
          hint: _lockWallpaperMessage ?? 'changes the lock screen only',
          leading: _lockWallpaperPreview == null
              ? null
              : ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.memory(
                    _lockWallpaperPreview!,
                    key: const ValueKey('lock-screen-wallpaper-preview'),
                    width: 42,
                    height: 56,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
                ),
          child: Wrap(
            spacing: context.ui.space2,
            children: [
              UiButton(
                label: 'same as home',
                size: UiSize.sm,
                variant: UiButtonVariant.outline,
                onPressed: () =>
                    _setLockWallpaper(settings.currentWallpaperPath),
              ),
              UiButton(
                label: 'pick photo',
                size: UiSize.sm,
                variant: UiButtonVariant.outline,
                onPressed: () async {
                  final path = await widget.platform?.pickWallpaper();
                  await _setLockWallpaper(path);
                },
              ),
            ],
          ),
        ),
      ],
    ),
  ];

  Widget _wallpaperGrid(BuildContext context, Settings settings) {
    final tiles = <Widget>[
      for (var i = 0; i < settings.wallpapers.length; i++)
        _wallpaperTile(context, settings, i),
      _addWallpaperTile(context),
    ];
    return Wrap(
      key: const ValueKey('wallpaper-grid'),
      spacing: context.ui.space2,
      runSpacing: context.ui.space2,
      children: tiles,
    );
  }

  Widget _wallpaperTile(BuildContext context, Settings settings, int index) {
    final selected = index == settings.wallpaperIndex;
    return SizedBox(
      key: ValueKey('wallpaper-thumbnail-$index'),
      width: 76,
      height: 58,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: UiInteractive(
              onTap: () => _changeSettings(
                (s) => s.copyWith(
                  bgMode: BgMode.image,
                  wallpaperIndex: index,
                  bgImagePath: s.wallpapers[index],
                ),
              ),
              semanticLabel: 'select wallpaper ${index + 1}',
              builder: (_, state) => DecoratedBox(
                // In front of the picture, or the picture hides the outline.
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: Border.all(
                    color: selected ? context.ui.primary : context.ui.border,
                    width: selected ? 2 : 1,
                  ),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: Image(
                    image: ResizeImage(
                      FileImage(File(settings.wallpapers[index])),
                      width: 160,
                      height: 120,
                    ),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        Center(child: Text('?', style: context.uiText.code)),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: -7,
            right: -7,
            child: SizedBox(
              width: 22,
              height: 22,
              child: UiInteractive(
                key: ValueKey('wallpaper-remove-$index'),
                onTap: () => _run('bg remove ${index + 1}'),
                semanticLabel: 'remove wallpaper ${index + 1}',
                builder: (_, state) => DecoratedBox(
                  decoration: BoxDecoration(
                    color: state.pressed
                        ? context.ui.primary
                        : context.ui.surfaceRaised,
                    shape: BoxShape.circle,
                  ),
                  child: Center(
                    child: Text(
                      '×',
                      style: context.uiText.code.copyWith(
                        color: state.pressed
                            ? context.ui.primaryContrast
                            : context.ui.text,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _addWallpaperTile(BuildContext context) => SizedBox(
    key: const ValueKey('wallpaper-add'),
    width: 76,
    height: 58,
    child: UiInteractive(
      onTap: () => _run('bg add'),
      semanticLabel: 'add wallpaper',
      builder: (_, state) => DecoratedBox(
        decoration: BoxDecoration(
          color: state.pressed ? context.ui.primary : context.ui.surface,
          border: Border.all(color: context.ui.border),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Center(
          child: Text(
            '+',
            style: context.uiText.code.copyWith(
              fontSize: 22,
              color: state.pressed
                  ? context.ui.primaryContrast
                  : context.ui.primary,
            ),
          ),
        ),
      ),
    ),
  );

  List<Widget> _colours(BuildContext context, Settings settings) => [
    SettingsGroup(
      title: 'accent',
      children: [
        SettingsRow(
          error: _accentError,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: context.ui.space2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: context.ui.space1,
              children: [
                SettingsSwatches(
                  colors: [
                    for (final c in accentSwatches) uiColorToHex(Color(c)),
                  ],
                  value: uiColorToHex(Color(settings.accent)),
                  onChanged: _accentChanged,
                ),
                UiColorPicker(
                  value: uiColorToHex(Color(settings.accent)),
                  swatches: const [],
                  onChanged: _accentChanged,
                ),
              ],
            ),
          ),
        ),
      ],
    ),
    SettingsGroup(
      title: 'theme',
      children: [
        SettingsRow(
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: context.ui.space2),
            child: UiChoiceGrid<String>(
              key: const ValueKey('theme-picker'),
              label: 'Theme',
              value: settings.theme,
              minTile: 72,
              options: [
                for (final t in launcherThemes) UiChoice(value: t, label: t),
              ],
              tileBuilder: (context, item, selected) {
                final p = LauncherPalette.of(item.value);
                return UiThemeSwatch(
                  colors: UiThemeSwatchColors(
                    bg: p.bg,
                    surface: p.raised,
                    text: p.text,
                    muted: p.muted,
                    accent: Color(settings.accent),
                  ),
                );
              },
              onChanged: (theme) => _run('theme $theme'),
            ),
          ),
        ),
        SettingsRow(
          title: 'colour icons',
          hint: 'app icons in their own colours, not the accent',
          trailing: UiSwitch(
            value: settings.colourIcons,
            semanticLabel: 'colour icons',
            size: UiSize.sm,
            onChanged: (value) =>
                _changeSettings((s) => s.copyWith(colourIcons: value)),
          ),
        ),
      ],
    ),
  ];

  List<Widget> _text(BuildContext context, Settings settings) => [
    SettingsGroup(
      title: 'everywhere',
      children: [
        _settingRow(
          context,
          'font',
          UiSelect(
            label: 'Font',
            value: settings.font,
            fontPreview: true,
            options: const [
              UiSelectOption(
                value: 'jetbrains',
                label: 'jetbrains',
                fontFamily: 'JetBrains Mono',
              ),
              UiSelectOption(
                value: 'space',
                label: 'space',
                fontFamily: 'Space Mono',
              ),
              UiSelectOption(
                value: 'plex',
                label: 'plex',
                fontFamily: 'IBM Plex Mono',
              ),
              UiSelectOption(
                value: 'fira',
                label: 'fira',
                fontFamily: 'Fira Code',
              ),
              UiSelectOption(
                value: 'vt323',
                label: 'vt323',
                fontFamily: 'VT323',
              ),
            ],
            onChanged: (font) => _changeSettings((s) => s.copyWith(font: font)),
          ),
        ),
      ],
    ),
    SettingsGroup(
      title: 'banner',
      children: [
        _settingRow(
          context,
          'word',
          UiInput(
            value: _banner,
            semanticLabel: 'Banner text',
            invalid: _bannerError != null,
            onChanged: _bannerChanged,
          ),
          hint: 'letters and digits, up to 8',
          error: _bannerError,
        ),
        SettingsRow(
          title: 'glitch',
          hint: 'the banner flickers now and then',
          trailing: UiSwitch(
            value: settings.glitch,
            semanticLabel: 'glitch',
            size: UiSize.sm,
            onChanged: (value) =>
                _changeSettings((s) => s.copyWith(glitch: value)),
          ),
        ),
      ],
    ),
  ];

  List<Widget> _clock(BuildContext context, Settings settings) => [
    SettingsGroup(
      title: 'clock and calendar',
      children: [
        _settingRow(
          context,
          'time',
          SettingsChoices<bool>(
            label: 'Clock format',
            value: settings.clock24,
            options: const [
              UiSegmentedOption(value: true, label: '24h'),
              UiSegmentedOption(value: false, label: '12h'),
            ],
            onChanged: (value) =>
                _changeSettings((s) => s.copyWith(clock24: value)),
          ),
        ),
        _settingRow(
          context,
          'week starts on',
          SettingsChoices<WeekStart>(
            label: 'Week start',
            value: settings.weekStart,
            options: const [
              UiSegmentedOption(value: WeekStart.monday, label: 'monday'),
              UiSegmentedOption(value: WeekStart.sunday, label: 'sunday'),
              UiSegmentedOption(value: WeekStart.saturday, label: 'saturday'),
            ],
            onChanged: (value) =>
                _changeSettings((s) => s.copyWith(weekStart: value)),
          ),
        ),
      ],
    ),
  ];

  List<Widget> _keys(BuildContext context, Settings settings) => [
    SettingsGroup(
      title: 'extra keys',
      children: [
        _settingRow(
          context,
          'bracket pair',
          SettingsChoices<String>(
            label: 'Bracket pair',
            value: settings.bracket,
            options: const [
              UiSegmentedOption(value: '()', label: '()'),
              UiSegmentedOption(value: '[]', label: '[]'),
              UiSegmentedOption(value: '{}', label: '{}'),
              UiSegmentedOption(value: '<>', label: '<>'),
            ],
            onChanged: (value) =>
                _changeSettings((s) => s.copyWith(bracket: value)),
          ),
          hint: 'the two bracket keys above the keyboard',
        ),
      ],
    ),
  ];

  List<Widget> _reels(BuildContext context, Settings settings) => [
    SettingsGroup(
      title: 'block reels in',
      children: [
        for (final app in const [
          'instagram',
          'snapchat',
          ...Settings.teachOnlyApps,
        ])
          SettingsRow(
            key: ValueKey('reels-$app'),
            title: app,
            trailing: UiSwitch(
              value: settings.reelsBlockedFor(app),
              semanticLabel: '$app blocked',
              size: UiSize.sm,
              onChanged: (value) =>
                  _run('reels $app ${value ? 'block' : 'allow'}'),
            ),
          ),
      ],
    ),
    const SettingsGroup(
      title: 'one got through?',
      children: [
        SettingsRow(
          title: 'block that screen',
          hint:
              'open it, pull down Quick Settings, tap "Block this screen". '
              '"Allow this screen" undoes it.',
        ),
        SettingsRow(
          title: 'in the terminal',
          hint: 'reels rules · reels forget <app>',
        ),
      ],
    ),
  ];

  /// The two buttons left of the banner: the phone's camera or assistant, or
  /// any app (type to filter).
  List<Widget> _quick(BuildContext context, Settings settings) {
    final options = [
      const UiComboboxOption(value: '@camera', label: 'camera (default)'),
      const UiComboboxOption(value: '@assistant', label: 'assistant (default)'),
      for (final a in _apps) UiComboboxOption(value: a.package, label: a.label),
    ];
    return [
      SettingsGroup(
        title: 'quick buttons',
        action: SettingsAction(
          label: 'reset',
          semanticLabel: 'reset to camera and assistant',
          onPressed: () => _changeSettings(
            (s) => s.copyWith(quickApps: Settings.defaultQuickApps),
          ),
        ),
        children: [
          for (var i = 0; i < 2; i++)
            _settingRow(
              context,
              i == 0 ? 'top' : 'bottom',
              UiCombobox(
                key: ValueKey('quick-picker-${i + 1}'),
                label: 'Quick app ${i + 1}',
                value: settings.quickApps[i],
                clearable: false,
                options: options,
                onChanged: (value) {
                  if (value == null) return;
                  _changeSettings((s) {
                    final next = [...s.quickApps];
                    next[i] = value;
                    return s.copyWith(quickApps: next);
                  });
                },
              ),
            ),
        ],
      ),
    ];
  }

  /// What the home chat runs when its model is left empty.
  static String _chatModelDefault(String backend) => switch (backend) {
    'claude' => 'opus, low effort',
    'codex' => 'its newest model, low reasoning',
    'grok' => 'its newest model, low reasoning',
    _ => 'gemini-4-hydrogen-low',
  };

  /// The agents to choose from: built-in ones and the user's own.
  Widget _agentPicker(
    String key,
    String label,
    String value,
    List<String> choices,
    ValueChanged<String> onChanged,
  ) => choices.length <= 4
      ? SettingsChoices<String>(
          key: ValueKey(key),
          label: label,
          value: value,
          options: [
            for (final c in choices) UiSegmentedOption(value: c, label: c),
          ],
          onChanged: onChanged,
        )
      : UiCombobox(
          key: ValueKey(key),
          label: label,
          value: value,
          clearable: false,
          options: [
            for (final c in choices) UiComboboxOption(value: c, label: c),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        );

  void _editAgent(CustomAgent? a) => setState(() {
    _agentEditing = a?.name ?? '';
    _draftName = a?.name ?? '';
    _draftCommand = a?.command ?? '';
    _draftWorkdir = a?.workdir ?? '';
    _agentError = null;
  });

  void _saveAgent(Settings settings) {
    final old = _agentEditing;
    if (old == null) return;
    final name = _draftName.trim().toLowerCase();
    final others = [
      for (final c in settings.customAgents)
        if (c.name != old) c.name,
    ];
    final problem =
        CustomAgent.nameProblem(name, others) ??
        (_draftCommand.trim().isEmpty ? 'give it a command' : null);
    if (problem != null) {
      setState(() => _agentError = problem);
      return;
    }
    final agent = CustomAgent(
      name: name,
      command: _draftCommand.trim(),
      workdir: _draftWorkdir.trim(),
    );
    setState(() => _agentEditing = null);
    _changeSettings(
      (s) => s.copyWith(
        customAgents: old.isEmpty
            ? [...s.customAgents, agent]
            : [for (final c in s.customAgents) c.name == old ? agent : c],
        // A renamed agent stays chosen where it was.
        agentBackend: old.isNotEmpty && s.agentBackend == old ? name : null,
      ),
    );
  }

  void _deleteAgent(String name) {
    setState(() => _agentEditing = null);
    _changeSettings(
      (s) => s.copyWith(
        customAgents: [
          for (final c in s.customAgents)
            if (c.name != name) c,
        ],
        // Where it was chosen, Claude takes over.
        agentBackend: s.agentBackend == name ? 'claude' : null,
        agentModel: s.agentBackend == name ? '' : null,
      ),
    );
  }

  List<Widget> _agentEditor(BuildContext context) {
    final existing = _agentEditing?.isNotEmpty ?? false;
    return [
      _settingRow(
        context,
        existing ? 'edit $_agentEditing' : 'new agent',
        UiInput(
          key: const ValueKey('custom-agent-name'),
          value: _draftName,
          semanticLabel: 'Agent name',
          placeholder: 'name, e.g. ollama',
          onChanged: (v) => setState(() {
            _draftName = v;
            _agentError = null;
          }),
        ),
        hint: 'lowercase letters, digits, - and _',
      ),
      _settingRow(
        context,
        'command',
        UiInput(
          key: const ValueKey('custom-agent-command'),
          value: _draftCommand,
          semanticLabel: 'Agent command',
          placeholder: 'e.g. ollama run llama3 {prompt}',
          onChanged: (v) => setState(() {
            _draftCommand = v;
            _agentError = null;
          }),
        ),
        hint:
            'runs in Linux with bash, like the built-in agents (it can run anything). '
            '{prompt} is where the prompt goes, as one argument; without it the prompt comes on its input. '
            'what it prints is the reply',
      ),
      _settingRow(
        context,
        'folder',
        UiInput(
          key: const ValueKey('custom-agent-workdir'),
          value: _draftWorkdir,
          semanticLabel: 'Agent working folder',
          placeholder: '~ (home)',
          onChanged: (v) => setState(() => _draftWorkdir = v),
        ),
        hint: 'where it runs in Linux; empty: the home folder',
      ),
      _actionsRow(context, error: _agentError, [
        UiButton(
          key: const ValueKey('custom-agent-save'),
          label: 'save',
          size: UiSize.sm,
          onPressed: () => _saveAgent(widget.shell.settings),
        ),
        UiButton(
          key: const ValueKey('custom-agent-cancel'),
          label: 'cancel',
          size: UiSize.sm,
          variant: UiButtonVariant.ghost,
          onPressed: () => setState(() => _agentEditing = null),
        ),
        if (existing)
          UiButton(
            key: const ValueKey('custom-agent-delete'),
            label: 'delete',
            size: UiSize.sm,
            variant: UiButtonVariant.destructive,
            onPressed: () => _deleteAgent(_agentEditing!),
          ),
      ]),
    ];
  }

  List<Widget> _customAgents(BuildContext context, Settings settings) => [
    for (final a in settings.customAgents)
      if (_agentEditing == a.name)
        ..._agentEditor(context)
      else
        SettingsRow(
          key: ValueKey('custom-agent-${a.name}'),
          title: a.name,
          hint: '${a.command}${a.workdir.isEmpty ? '' : '  (in ${a.workdir})'}',
          onTap: () => _editAgent(a),
          trailing: const SettingsTag('edit', active: false),
        ),
    if (_agentEditing == '') ..._agentEditor(context),
    if (settings.customAgents.isEmpty && _agentEditing == null)
      const SettingsRow(
        title: 'none yet',
        hint: 'any command of your own can answer the home chat',
      ),
  ];

  /// Notes the agents left, newest first; a tapped one opens in its place.
  List<Widget> _feedbackSection(BuildContext context) => [
    SettingsGroup(
      title: 'agent feedback',
      note: 'notes your agents left, newest first',
      action: SettingsAction(
        key: const ValueKey('agent-feedback-refresh'),
        label: 'refresh',
        semanticLabel: 'refresh the notes',
        onPressed: _feedbackLoading ? null : _loadFeedback,
      ),
      children: [
        if (_feedbackLoading && _feedback.isEmpty)
          const SettingsRow(title: 'loading…'),
        if (!_feedbackLoading && _feedback.isEmpty)
          const SettingsRow(
            title: 'nothing yet',
            hint: 'a note shows up here when an agent leaves one',
          ),
        for (final note in _feedback) ...[
          SettingsRow(
            key: ValueKey('agent-feedback-${note.name}'),
            title: note.label,
            selected: _openedFeedback == note,
            onTap: () => _openedFeedback == note
                ? setState(() => _openedFeedback = null)
                : _openFeedback(note),
            trailing: _openedFeedback == note
                ? const SettingsTag('close', active: false)
                : _openedFeedbackNames.contains(note.name)
                ? const SettingsTag('read', active: false)
                : const SettingsTag('new'),
          ),
          if (_openedFeedback == note)
            SettingsRow(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: context.ui.space2),
                    child: Text(
                      _feedbackBody
                          .replaceAll(
                            RegExp(r'^#{1,6}\s*', multiLine: true),
                            '',
                          )
                          .replaceAll('**', '')
                          .replaceAll('`', ''),
                      style: context.uiText.body,
                    ),
                  ),
                  Wrap(
                    spacing: context.ui.space2,
                    children: [
                      UiButton(
                        key: const ValueKey('agent-feedback-share'),
                        label: 'share',
                        size: UiSize.sm,
                        variant: UiButtonVariant.outline,
                        onPressed: () => _shareFeedback(note),
                      ),
                      UiButton(
                        key: const ValueKey('agent-feedback-delete'),
                        label: 'delete',
                        size: UiSize.sm,
                        variant: UiButtonVariant.ghost,
                        onPressed: () => _deleteFeedback(note),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ],
    ),
  ];

  int get _unreadFeedbackCount => _feedback
      .where((note) => !_openedFeedbackNames.contains(note.name))
      .length;

  /// The agent tab: who answers the home chat, the API profiles, the CLI
  /// agents' sign-in and the user's own agents; each a group.
  List<Widget> _agentSettingsSections(BuildContext context, Settings settings) {
    final agent = widget.agent;
    final status = agent?.status;
    final custom = settings.customAgent(settings.agentBackend);
    final api = settings.agentBackend == 'api';
    final active = settings.activeApiProfile;
    return [
      SettingsGroup(
        title: 'home chat',
        children: [
          _settingRow(
            context,
            'agent',
            _agentPicker(
              'agent-picker',
              'Home chat agent',
              settings.agentBackend,
              settings.agentChoices,
              (b) => _run('agent use $b'),
            ),
            hint: custom != null
                ? 'your command runs afresh for each message'
                : api
                ? 'answered by the API profile in use'
                : settings.agentBackend == 'agy'
                ? 'stays on while the screen is on'
                : 'gets your messages; /clear starts over',
          ),
          if (api)
            SettingsRow(
              key: const ValueKey('api-active-summary'),
              title: active == null
                  ? 'API profile: none yet'
                  : 'API profile: ${active.name}',
              hint: active == null
                  ? 'add one under API profiles'
                  : 'change it under API profiles',
            )
          else if (custom == null)
            _settingRow(
              context,
              'model',
              UiInput(
                key: ValueKey('agent-model-${settings.agentBackend}'),
                value: settings.agentModel,
                semanticLabel: 'Home chat model',
                placeholder: _chatModelDefault(settings.agentBackend),
                onChanged: (m) =>
                    _changeSettings((s) => s.copyWith(agentModel: m.trim())),
              ),
              hint: 'empty: ${_chatModelDefault(settings.agentBackend)} (fast)',
            ),
          SettingsRow(
            key: const ValueKey('ask-before-acting'),
            title: 'ask before acting',
            hint: settings.askBeforeActing
                ? 'asks yes/no before risky steps'
                : 'off: acts on what you ask',
            trailing: UiSwitch(
              value: settings.askBeforeActing,
              semanticLabel: 'Ask before acting',
              size: UiSize.sm,
              onChanged: (v) =>
                  _changeSettings((s) => s.copyWith(askBeforeActing: v)),
            ),
          ),
        ],
      ),
      SettingsGroup(
        title: 'API profiles',
        note: settings.apiProfiles.length > 1 ? 'tap one to use it' : null,
        action: _profileDraft != null
            ? null
            : SettingsAction(
                key: const ValueKey('api-profile-add'),
                label: '+ add',
                semanticLabel: 'add an API profile',
                onPressed: () => _newProfile(settings),
              ),
        children: _profileRows(context, settings),
      ),
      SettingsGroup(
        title: 'CLI agents',
        note: status == null
            ? 'they run in Linux: open a terminal tab first'
            : null,
        children: [
          for (final cli in AgentCli.all)
            SettingsRow(
              key: ValueKey('agent-${cli.name}'),
              title: cli.title,
              hint: status == null
                  ? null
                  : !status.of(cli).installed
                  ? 'tap to install'
                  : status.of(cli).loggedIn
                  ? 'tap to log in again'
                  : 'tap to log in',
              onTap: status == null || agent == null
                  ? null
                  : () {
                      _closeSheetToHome();
                      agent.handle(
                        AgentRequest(AgentRequestKind.login, cli.name),
                      );
                    },
              trailing: status == null
                  ? const SettingsTag('--', active: false)
                  : !status.of(cli).installed
                  ? const SettingsTag('install', active: false)
                  : status.of(cli).loggedIn
                  ? const SettingsTag('ready')
                  : const SettingsTag('log in', active: false),
            ),
        ],
      ),
      SettingsGroup(
        title: 'your own agents',
        action: _agentEditing != null
            ? null
            : SettingsAction(
                key: const ValueKey('custom-agent-add'),
                label: '+ add',
                semanticLabel: 'add an agent of your own',
                onPressed: () => _editAgent(null),
              ),
        children: _customAgents(context, settings),
      ),
    ];
  }

  /// The voice tab: who answers when you talk, and how voice starts.
  List<Widget> _voiceSection(BuildContext context, Settings settings) {
    final agent = widget.agent;
    final provider = settings.voiceProvider;
    return [
      SettingsGroup(
        title: 'voice mode',
        children: [
          _settingRow(
            context,
            'answered by',
            SettingsChoices<String>(
              label: 'Voice mode answered by',
              value: provider,
              options: const [
                UiSegmentedOption(value: 'agent', label: 'agent'),
                UiSegmentedOption(value: 'google', label: 'google'),
                UiSegmentedOption(value: 'openai', label: 'openai'),
                UiSegmentedOption(value: 'grok', label: 'grok'),
                UiSegmentedOption(value: 'server', label: 'server'),
              ],
              onChanged: (v) => _run('voice provider $v'),
            ),
            hint: switch (provider) {
              'agent' =>
                'the home chat agent; the mic by the prompt starts voice',
              'server' => 'your own speech server over SSH; the home chat agent works the phone',
              _ =>
                'your own ${voiceProviderTitles[provider]} key; it can run phone commands',
            },
          ),
          SettingsRow(
            key: const ValueKey('voice-trigger'),
            title: 'voice button',
            hint: settings.voiceTrigger
                ? voiceTriggerSetup
                : 'long press the side button or earbuds for voice',
            trailing: UiSwitch(
              value: settings.voiceTrigger,
              semanticLabel: 'voice button',
              size: UiSize.sm,
              onChanged: (on) => _run('voice trigger ${on ? 'on' : 'off'}'),
            ),
          ),
          if (provider == 'server') ...[
            _settingRow(
              context,
              'ssh target',
              UiInput(
                key: const ValueKey('speech-server-target'),
                value: settings.speechServerTarget,
                semanticLabel: 'Voice server SSH target',
                placeholder: 'ssh alias or user@host[:port]',
                onChanged: (t) => _changeSettings(
                  (s) => s.copyWith(speechServerTarget: t.trim()),
                ),
              ),
              hint: 'reached from Linux with your own ssh config and keys',
            ),
            _settingRow(
              context,
              'command',
              UiInput(
                key: const ValueKey('speech-server-command'),
                value: settings.speechServerCommand,
                semanticLabel: 'Voice server command',
                placeholder: 'e.g. ~/bin/speech-server',
                onChanged: (c) => _changeSettings(
                  (s) => s.copyWith(speechServerCommand: c.trim()),
                ),
              ),
              hint: 'speaks docs/voice-server-protocol.md on its input/output',
            ),
          ],
          if (voiceDefaultModels.containsKey(provider) && agent != null) ...[
            _settingRow(
              context,
              'voice key',
              UiPasswordInput(
                key: ValueKey('voice-key-$provider'),
                value: agent.keyFor(provider),
                placeholder: '${voiceProviderTitles[provider]} key',
                onChanged: (k) => agent.saveKey(provider, k),
              ),
              hint: 'kept in the launcher\'s private storage, never exported',
            ),
            _settingRow(
              context,
              'voice model',
              UiInput(
                key: ValueKey('voice-model-$provider'),
                value: settings.voiceModel,
                semanticLabel: 'Voice model',
                placeholder: voiceDefaultModels[provider]!,
                onChanged: (m) =>
                    _changeSettings((s) => s.copyWith(voiceModel: m.trim())),
              ),
              hint: 'empty: ${voiceDefaultModels[provider]}',
            ),
          ],
        ],
      ),
    ];
  }

  // -------------------------------------------------------------- named tasks

  TaskAutomationPlatform? get _taskPlatform =>
      widget.platform is TaskAutomationPlatform
      ? widget.platform as TaskAutomationPlatform
      : null;

  Future<TaskStore> _fallbackTaskStore() async {
    if (widget.tasksDir != null && widget.tasksDir!.isNotEmpty) {
      return TaskStore(widget.tasksDir!);
    }
    if (widget.agent != null) return widget.agent!.ensureTaskStore();
    String base;
    try {
      base = await widget.platform?.privateDir() ?? Directory.systemTemp.path;
    } catch (_) {
      base = Directory.systemTemp.path;
    }
    return TaskStore('$base/tasks');
  }

  Future<void> _refreshExactAlarms() async {
    final tp = _taskPlatform;
    if (tp == null) return;
    final ok = await tp.canScheduleExactAlarms();
    if (mounted) setState(() => _canExactAlarms = ok);
  }

  void _closeSheetToHome() {
    if (widget.onExitToHome != null) {
      widget.onExitToHome!();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _startLearn({required String name, String? existingSlug}) async {
    final trimmed = name.trim();
    final taken = [
      for (final t in widget.shell.settings.namedTasks)
        if (t.slug != existingSlug) t.name,
    ];
    final problem = NamedTaskSummary.nameProblem(trimmed, taken);
    if (problem != null) {
      setState(() => _namedTaskError = problem);
      return;
    }
    // Show the launcher before Android begins the capture transition.
    _closeSheetToHome();
    String? err;
    if (widget.agent != null) {
      err = await widget.agent!.startLearningTask(
        name: trimmed,
        existingSlug: existingSlug,
      );
    } else if (_taskPlatform != null) {
      final slug =
          existingSlug ??
          NamedTaskSummary.slugFor(trimmed, [
            for (final t in widget.shell.settings.namedTasks) t.slug,
          ]);
      err = await _taskPlatform!.startTaskRecording(
        slug: slug,
        taskName: trimmed,
      );
    } else {
      err = 'task recording requires an Android device';
    }
    if (!mounted) return;
    if (err != null && err.isNotEmpty) {
      setState(() => _namedTaskError = err);
      return;
    }
    setState(() {
      _addingNamedTask = false;
      _newTaskName = '';
      _namedTaskError = null;
    });
  }

  Future<void> _openTaskEditor(NamedTaskSummary summary) async {
    NamedTaskFile loaded;
    if (widget.agent != null) {
      loaded = await widget.agent!.loadNamedTask(summary.slug);
    } else {
      final store = await _fallbackTaskStore();
      loaded =
          await store.load(summary.slug, summary: summary) ??
          NamedTaskFile(
            slug: summary.slug,
            name: summary.name,
            steps: summary.preview,
            rawLogPath: summary.rawLogPath,
          );
    }
    if (!mounted) return;
    setState(() {
      _editingTaskSlug = summary.slug;
      _editTaskName = loaded.name;
      _editTaskSteps = loaded.steps;
      _namedTaskError = null;
    });
  }

  Future<void> _saveTaskEditor() async {
    final slug = _editingTaskSlug;
    if (slug == null) return;
    final trimmedName = _editTaskName.trim();
    final taken = [
      for (final t in widget.shell.settings.namedTasks)
        if (t.slug != slug) t.name,
    ];
    final problem =
        NamedTaskSummary.nameProblem(trimmedName, taken) ??
        (_editTaskSteps.trim().isEmpty ? 'write at least one step' : null);
    if (problem != null) {
      setState(() => _namedTaskError = problem);
      return;
    }
    if (widget.agent != null) {
      await widget.agent!.saveEditedNamedTask(
        slug: slug,
        name: trimmedName,
        instructions: _editTaskSteps,
      );
    } else {
      final store = await _fallbackTaskStore();
      final prev = widget.shell.settings.namedTask(slug);
      final nowMs = widget.clock().millisecondsSinceEpoch;
      final parsed = NamedTaskFile.parseMarkdown(
        _editTaskSteps,
        slug: slug,
        fallbackName: trimmedName,
        fallbackRawLogPath: prev?.rawLogPath ?? '',
        updatedAtMs: nowMs,
      );
      final file = NamedTaskFile(
        slug: slug,
        name: trimmedName,
        steps: parsed.steps,
        rawLogPath: parsed.rawLogPath,
        updatedAtMs: nowMs,
      );
      await store.save(file);
      final summary = file.toSummary(updatedAtMs: nowMs);
      final next = [
        for (final t in widget.shell.settings.namedTasks)
          t.slug == slug ? summary : t,
      ];
      await widget.shell.updateSettings(
        widget.shell.settings.copyWith(namedTasks: next),
      );
    }
    if (!mounted) return;
    setState(() {
      _editingTaskSlug = null;
      _namedTaskError = null;
    });
  }

  Future<void> _confirmDeleteNamedTask(NamedTaskSummary task) async {
    final ok = await showUiConfirm(
      context: context,
      title: 'Delete "${task.name}"?',
      message: 'Removes ${task.linuxPath} and its recorded steps.',
      confirmLabel: 'delete',
      cancelLabel: 'cancel',
      destructive: true,
    );
    if (ok != true || !mounted) return;
    if (widget.agent != null) {
      await widget.agent!.deleteNamedTask(task.slug);
    } else {
      final store = await _fallbackTaskStore();
      await store.delete(task.slug);
      final next = [
        for (final t in widget.shell.settings.namedTasks)
          if (t.slug != task.slug) t,
      ];
      await widget.shell.updateSettings(
        widget.shell.settings.copyWith(namedTasks: next),
      );
    }
    if (mounted && _editingTaskSlug == task.slug) {
      setState(() => _editingTaskSlug = null);
    }
  }

  Future<void> _runNamedTask(NamedTaskSummary task) async {
    _closeSheetToHome();
    if (widget.agent != null) {
      await widget.agent!.runNamedTaskNow(task);
    } else {
      await widget.shell.run(task.name);
    }
  }

  List<Widget> _namedTasksSection(BuildContext context, Settings settings) {
    final formatting = widget.agent?.formattingTaskName;
    final recording = widget.agent?.recordingTaskName;
    return [
      if (_addingNamedTask)
        SettingsGroup(
          title: 'new task',
          children: [
            _settingRow(
              context,
              'name',
              UiInput(
                key: const ValueKey('named-task-name-input'),
                value: _newTaskName,
                semanticLabel: 'Task name',
                placeholder: 'e.g. pay bill',
                invalid: _namedTaskError != null,
                onChanged: (v) => setState(() {
                  _newTaskName = v;
                  _namedTaskError = null;
                }),
              ),
              hint: 'learn: do it once while the launcher watches; stop it on the floating pill',
              error: _namedTaskError,
            ),
            _actionsRow(context, [
              UiButton(
                key: const ValueKey('named-task-learn'),
                label: 'learn',
                size: UiSize.sm,
                onPressed: () => _startLearn(name: _newTaskName),
              ),
              UiButton(
                key: const ValueKey('named-task-add-cancel'),
                label: 'cancel',
                size: UiSize.sm,
                variant: UiButtonVariant.ghost,
                onPressed: () => setState(() {
                  _addingNamedTask = false;
                  _namedTaskError = null;
                }),
              ),
            ]),
          ],
        ),
      if (settings.namedTasks.isNotEmpty || !_addingNamedTask)
        SettingsGroup(
          key: const ValueKey('named-tasks-heading'),
          title: 'named tasks',
          note:
              'show the phone how to do something once, then run it by name from '
              'the chat bar',
          action: _addingNamedTask || _editingTaskSlug != null
              ? null
              : SettingsAction(
                  key: const ValueKey('named-task-add'),
                  label: '+ add',
                  semanticLabel: 'add a named task',
                  onPressed: () => setState(() {
                    _addingNamedTask = true;
                    _newTaskName = '';
                    _namedTaskError = null;
                  }),
                ),
          children: [
            if (recording != null)
              SettingsRow(
                key: const ValueKey('named-task-recording-banner'),
                title: 'Recording "$recording"',
                hint: 'use the floating pill over your apps to Stop or Cancel',
              ),
            if (formatting != null)
              SettingsRow(
                key: const ValueKey('named-task-formatting-banner'),
                title: 'Formatting "$formatting"…',
                hint: 'turning recorded events into step-by-step instructions',
                trailing: UiSpinner(
                  size: 16,
                  strokeWidth: 2,
                  color: context.ui.primary,
                  decorative: true,
                ),
              ),
            if (settings.namedTasks.isEmpty)
              const SettingsRow(
                title: 'none yet',
                hint: 'add one, then teach it by doing it',
              ),
            for (final t in settings.namedTasks)
              if (_editingTaskSlug == t.slug)
                ..._namedTaskEditorRows(context, t)
              else
                SettingsRow(
                  title: t.name,
                  hint: t.preview.isEmpty ? t.linuxPath : t.preview,
                  child: Row(
                    children: [
                      UiButton(
                        key: ValueKey('named-task-run-${t.slug}'),
                        label: 'run',
                        size: UiSize.sm,
                        variant: UiButtonVariant.outline,
                        onPressed: () => _runNamedTask(t),
                      ),
                      const Spacer(),
                      _iconActions([
                        _iconAction(
                          'named-task-relearn-${t.slug}',
                          HugeIcons.strokeRoundedRefresh,
                          'teach ${t.name} again',
                          () => _startLearn(name: t.name, existingSlug: t.slug),
                        ),
                        _iconAction(
                          'named-task-edit-${t.slug}',
                          HugeIcons.strokeRoundedEdit02,
                          'edit ${t.name}',
                          () => _openTaskEditor(t),
                        ),
                        _iconAction(
                          'named-task-delete-${t.slug}',
                          HugeIcons.strokeRoundedDelete02,
                          'delete ${t.name}',
                          () => _confirmDeleteNamedTask(t),
                        ),
                      ]),
                    ],
                  ),
                ),
          ],
        ),
    ];
  }

  List<Widget> _namedTaskEditorRows(
    BuildContext context,
    NamedTaskSummary summary,
  ) => [
    _settingRow(
      context,
      'edit ${summary.name}',
      UiInput(
        key: const ValueKey('named-task-edit-name'),
        value: _editTaskName,
        semanticLabel: 'Edit task name',
        onChanged: (v) => setState(() {
          _editTaskName = v;
          _namedTaskError = null;
        }),
      ),
      hint: summary.linuxPath,
    ),
    _settingRow(
      context,
      'instructions',
      UiTextarea(
        key: const ValueKey('named-task-edit-steps'),
        value: _editTaskSteps,
        semanticLabel: 'Task instructions',
        rows: 6,
        autosize: true,
        maxRows: 14,
        size: UiSize.sm,
        onChanged: (v) => setState(() {
          _editTaskSteps = v;
          _namedTaskError = null;
        }),
      ),
      hint: 'keep each recorded value literal in the steps',
      error: _namedTaskError,
    ),
    _actionsRow(context, [
      UiButton(
        key: const ValueKey('named-task-edit-save'),
        label: 'save',
        size: UiSize.sm,
        onPressed: _saveTaskEditor,
      ),
      UiButton(
        key: const ValueKey('named-task-edit-cancel'),
        label: 'cancel',
        size: UiSize.sm,
        variant: UiButtonVariant.ghost,
        onPressed: () => setState(() {
          _editingTaskSlug = null;
          _namedTaskError = null;
        }),
      ),
    ]),
  ];

  // ----------------------------------------------------------- scheduled tasks

  void _openScheduleEditor(ScheduledTask? existing, Settings settings) {
    final now = widget.clock().add(const Duration(minutes: 10));
    final defaultDate = ScheduleCalculator.formatIsoDate(
      now.year,
      now.month,
      now.day,
    );
    final defaultTime =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    setState(() {
      _scheduleError = null;
      if (existing == null) {
        _scheduleEditingId = '';
        final hasNamed = settings.namedTasks.isNotEmpty;
        _schedKind = hasNamed ? 'task' : 'prompt';
        _schedTaskSlug = hasNamed ? settings.namedTasks.first.slug : null;
        _schedPrompt = '';
        _schedName = '';
        _schedDate = defaultDate;
        _schedTime = defaultTime;
        _schedRepeat = ScheduleRepeat.once;
        _schedWeekdays = {now.weekday};
        _schedDayOfMonth = now.day;
      } else {
        _scheduleEditingId = existing.id;
        _schedKind = existing.isNamedTask ? 'task' : 'prompt';
        _schedTaskSlug =
            existing.taskSlug ??
            (settings.namedTasks.isNotEmpty
                ? settings.namedTasks.first.slug
                : null);
        _schedPrompt = existing.prompt;
        _schedName = existing.name;
        _schedDate = existing.date;
        _schedTime = existing.timeString;
        _schedRepeat = existing.repeat;
        _schedDayOfMonth = existing.normalizedDayOfMonth;
        _schedWeekdays = existing.normalizedWeekdays.isEmpty
            ? {
                ScheduleCalculator.parseIsoDate(existing.date)?.weekday ??
                    now.weekday,
              }
            : existing.normalizedWeekdays.toSet();
      }
    });
  }

  void _onDateTimePicked(String? iso) {
    if (iso == null) return;
    final m = RegExp(r'^(\d{4}-\d{2}-\d{2})T(\d{1,2}):(\d{2})').firstMatch(iso);
    if (m == null) return;
    setState(() {
      _schedDate = m.group(1)!;
      _schedTime =
          '${m.group(2)!.padLeft(2, '0')}:${m.group(3)!.padLeft(2, '0')}';
      _scheduleError = null;
    });
  }

  void _saveSchedule(Settings settings) {
    final editingId = _scheduleEditingId;
    if (editingId == null) return;

    // A date only has meaning for a one-time schedule. Repeating schedules
    // use today's hidden anchor so the calculator finds the next matching
    // wall-clock time from now.
    final parsedDate = _schedRepeat == ScheduleRepeat.once
        ? ScheduleCalculator.parseIsoDate(_schedDate)
        : ScheduleCalculator.parseIsoDate(
            ScheduleCalculator.formatIsoDate(
              widget.clock().year,
              widget.clock().month,
              widget.clock().day,
            ),
          );
    final timeMatch = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(_schedTime);
    if (parsedDate == null || timeMatch == null) {
      setState(
        () => _scheduleError = _schedRepeat == ScheduleRepeat.once
            ? 'pick a valid date and time'
            : 'pick a valid time',
      );
      return;
    }
    final hour = int.parse(timeMatch.group(1)!);
    final minute = int.parse(timeMatch.group(2)!);
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) {
      setState(() => _scheduleError = 'pick a valid time (00:00–23:59)');
      return;
    }

    String? chosenSlug;
    var chosenName = _schedName.trim();
    var chosenPrompt = '';
    if (_schedKind == 'task') {
      final task = _schedTaskSlug == null
          ? null
          : settings.namedTask(_schedTaskSlug!);
      if (task == null) {
        setState(
          () => _scheduleError = 'choose a named task (or switch to prompt)',
        );
        return;
      }
      chosenSlug = task.slug;
      if (chosenName.isEmpty) chosenName = task.name;
    } else {
      chosenPrompt = _schedPrompt.trim();
      if (chosenPrompt.isEmpty) {
        setState(() => _scheduleError = 'enter a prompt to run');
        return;
      }
    }

    if (_schedRepeat == ScheduleRepeat.customDays && _schedWeekdays.isEmpty) {
      setState(() => _scheduleError = 'pick at least one day of the week');
      return;
    }

    final existing = editingId.isEmpty
        ? null
        : settings.scheduledTasks.where((s) => s.id == editingId).firstOrNull;
    final id =
        existing?.id ??
        'sched-${widget.clock().millisecondsSinceEpoch}-${++_scheduleCounter}';
    final nowMs = widget.clock().millisecondsSinceEpoch;

    var draft = ScheduledTask(
      id: id,
      name: chosenName,
      taskSlug: chosenSlug,
      prompt: chosenPrompt,
      date: ScheduleCalculator.formatIsoDate(
        parsedDate.year,
        parsedDate.month,
        parsedDate.day,
      ),
      hour: hour,
      minute: minute,
      repeat: _schedRepeat,
      weekdays: (_schedWeekdays.toList()..sort()),
      dayOfMonth: _schedDayOfMonth,
      enabled: existing?.enabled ?? true,
      lastRunAtMs: existing?.lastRunAtMs,
      lastStatus: existing?.lastStatus ?? '',
      lastResult: existing?.lastResult ?? '',
    );

    final nextRun = ScheduleCalculator.nextRunAtMs(draft, nowMs: nowMs);
    if (draft.enabled &&
        draft.repeat == ScheduleRepeat.once &&
        nextRun == null) {
      setState(() => _scheduleError = 'pick a future time for a one-time run');
      return;
    }
    draft = draft.copyWith(nextRunAtMs: nextRun);

    setState(() {
      _scheduleEditingId = null;
      _scheduleError = null;
    });
    _changeSettings(
      (s) => s.copyWith(
        scheduledTasks: editingId.isEmpty
            ? [...s.scheduledTasks, draft]
            : [
                for (final item in s.scheduledTasks)
                  item.id == editingId ? draft : item,
              ],
      ),
    );
  }

  void _toggleSchedule(ScheduledTask item, bool enabled) {
    final nowMs = widget.clock().millisecondsSinceEpoch;
    var updated = item.copyWith(enabled: enabled);
    // If re-enabling a past `once` schedule, advance its anchor date to today/tomorrow.
    if (enabled && updated.repeat == ScheduleRepeat.once) {
      var next = ScheduleCalculator.nextRunAtMs(updated, nowMs: nowMs);
      if (next == null) {
        final now = widget.clock();
        final todayIso = ScheduleCalculator.formatIsoDate(
          now.year,
          now.month,
          now.day,
        );
        updated = updated.copyWith(date: todayIso);
        next = ScheduleCalculator.nextRunAtMs(updated, nowMs: nowMs);
        if (next == null) {
          final tmr = ScheduleCalculator.addCalendarDays(
            now.year,
            now.month,
            now.day,
            1,
          );
          updated = updated.copyWith(
            date: ScheduleCalculator.formatIsoDate(
              tmr.year,
              tmr.month,
              tmr.day,
            ),
          );
          next = ScheduleCalculator.nextRunAtMs(updated, nowMs: nowMs);
        }
      }
      updated = updated.copyWith(nextRunAtMs: next);
    } else {
      updated = updated.copyWith(
        nextRunAtMs: enabled
            ? ScheduleCalculator.nextRunAtMs(updated, nowMs: nowMs)
            : null,
      );
    }
    _changeSettings(
      (s) => s.copyWith(
        scheduledTasks: [
          for (final x in s.scheduledTasks) x.id == item.id ? updated : x,
        ],
      ),
    );
  }

  /// Asks first, as for a named task: Delete sits next to Run now.
  Future<void> _confirmDeleteSchedule(ScheduledTask item) async {
    final ok = await showUiConfirm(
      context: context,
      title: 'Delete "${item.displayTitle}"?',
      message: 'It will not run again.',
      confirmLabel: 'delete',
      cancelLabel: 'cancel',
      destructive: true,
    );
    if (ok == true && mounted) _deleteSchedule(item.id);
  }

  void _deleteSchedule(String id) {
    if (_scheduleEditingId == id) {
      setState(() => _scheduleEditingId = null);
    }
    _changeSettings(
      (s) => s.copyWith(
        scheduledTasks: [
          for (final x in s.scheduledTasks)
            if (x.id != id) x,
        ],
      ),
    );
  }

  Future<void> _runScheduleNow(ScheduledTask item) async {
    final tp = _taskPlatform;
    if (tp != null) {
      await tp.runScheduledTaskNow(item.id);
      return;
    }
    if (widget.agent != null) {
      await widget.agent!.executeScheduledTask(item.toJson());
    }
  }

  List<Widget> _scheduledTasksSection(BuildContext context, Settings settings) {
    return [
      if (_scheduleEditingId != null)
        SettingsGroup(
          title: _scheduleEditingId == '' ? 'new schedule' : 'edit schedule',
          children: _scheduleEditorRows(context, settings),
        ),
      if (settings.scheduledTasks.any((t) => t.id != _scheduleEditingId) ||
          _scheduleEditingId == null)
        SettingsGroup(
          key: const ValueKey('scheduled-tasks-heading'),
          title: 'schedules',
          note: 'run on time, even while the phone is locked',
          action: _scheduleEditingId != null
              ? null
              : SettingsAction(
                  key: const ValueKey('scheduled-task-add'),
                  label: '+ add',
                  semanticLabel: 'add a schedule',
                  onPressed: () => _openScheduleEditor(null, settings),
                ),
          children: [
            if (!_canExactAlarms && _taskPlatform != null)
              SettingsRow(
                key: const ValueKey('exact-alarm-permission-row'),
                title: 'exact alarms permission',
                hint:
                    'needed so scheduled tasks fire on time in Doze / standby',
                onTap: () async {
                  await _taskPlatform!.requestExactAlarmPermission();
                  await _refreshExactAlarms();
                },
                trailing: const SettingsTag('allow'),
              ),
            if (settings.scheduledTasks.isEmpty && _scheduleEditingId == null)
              const SettingsRow(
                title: 'none yet',
                hint: 'run a named task, or ask the agent something, at a set time',
              ),
            for (final item in settings.scheduledTasks)
              if (_scheduleEditingId != item.id)
                _scheduledTaskRow(context, settings, item),
          ],
        ),
    ];
  }

  Widget _scheduledTaskRow(
    BuildContext context,
    Settings settings,
    ScheduledTask item,
  ) {
    final cadence = item.scheduleSummary(clock24: settings.clock24);
    final last = item.lastRunSummary(clock24: settings.clock24);
    final targetKind = item.isNamedTask
        ? 'task: ${settings.namedTask(item.taskSlug!)?.name ?? item.taskSlug}'
        : 'prompt';
    final hintLines = [
      '$cadence · $targetKind',
      'last run: ${last ?? 'never'}',
    ].join('\n');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsRow(
          title: item.displayTitle,
          hint: hintLines,
          trailing: UiSwitch(
            key: ValueKey('scheduled-task-toggle-${item.id}'),
            value: item.enabled,
            semanticLabel: 'Enable ${item.displayTitle}',
            size: UiSize.sm,
            onChanged: (on) => _toggleSchedule(item, on),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: context.ui.space3),
          child: Row(
            children: [
              UiButton(
                key: ValueKey('scheduled-task-run-${item.id}'),
                label: 'run now',
                size: UiSize.sm,
                variant: UiButtonVariant.outline,
                onPressed: () => _runScheduleNow(item),
              ),
              const Spacer(),
              _iconActions([
                _iconAction(
                  'scheduled-task-edit-${item.id}',
                  HugeIcons.strokeRoundedEdit02,
                  'edit ${item.displayTitle}',
                  () => _openScheduleEditor(item, settings),
                ),
                _iconAction(
                  'scheduled-task-delete-${item.id}',
                  HugeIcons.strokeRoundedDelete02,
                  'delete ${item.displayTitle}',
                  () => _confirmDeleteSchedule(item),
                ),
              ]),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _scheduleEditorRows(BuildContext context, Settings settings) {
    return [
      _settingRow(
        context,
        'runs',
        SettingsChoices<String>(
          key: const ValueKey('schedule-kind-picker'),
          label: 'Scheduled target kind',
          value: _schedKind,
          options: const [
            UiSegmentedOption(value: 'task', label: 'named task'),
            UiSegmentedOption(value: 'prompt', label: 'free prompt'),
          ],
          onChanged: (k) => setState(() {
            _schedKind = k;
            if (k == 'task' &&
                _schedTaskSlug == null &&
                settings.namedTasks.isNotEmpty) {
              _schedTaskSlug = settings.namedTasks.first.slug;
            }
            _scheduleError = null;
          }),
        ),
      ),
      if (_schedKind == 'task') ...[
        if (settings.namedTasks.isEmpty)
          SettingsRow(
            title: 'no named tasks yet',
            hint: 'add one under tasks first, or switch to free prompt',
          )
        else ...[
          _settingRow(
            context,
            'task',
            UiSelect(
              key: const ValueKey('schedule-task-picker'),
              label: 'Named task to run',
              value: _schedTaskSlug ?? settings.namedTasks.first.slug,
              options: [
                for (final t in settings.namedTasks)
                  UiSelectOption(value: t.slug, label: t.name),
              ],
              onChanged: (slug) => setState(() {
                _schedTaskSlug = slug;
                _scheduleError = null;
              }),
            ),
          ),
        ],
      ] else ...[
        _settingRow(
          context,
          'title',
          UiInput(
            key: const ValueKey('schedule-name-input'),
            value: _schedName,
            semanticLabel: 'Schedule title',
            placeholder: 'optional short label',
            onChanged: (v) => setState(() => _schedName = v),
          ),
        ),
        _settingRow(
          context,
          'prompt',
          UiTextarea(
            key: const ValueKey('schedule-prompt-input'),
            value: _schedPrompt,
            semanticLabel: 'Scheduled prompt',
            placeholder: 'what the agent should do…',
            rows: 3,
            autosize: true,
            maxRows: 8,
            size: UiSize.sm,
            onChanged: (v) => setState(() {
              _schedPrompt = v;
              _scheduleError = null;
            }),
          ),
        ),
      ],
      _settingRow(
        context,
        'repeat',
        SettingsChoices<ScheduleRepeat>(
          key: const ValueKey('schedule-repeat-picker'),
          label: 'Schedule repeat',
          value: _schedRepeat,
          options: const [
            UiSegmentedOption(value: ScheduleRepeat.once, label: 'once'),
            UiSegmentedOption(value: ScheduleRepeat.daily, label: 'daily'),
            UiSegmentedOption(
              value: ScheduleRepeat.weekdays,
              label: 'weekdays',
            ),
            UiSegmentedOption(value: ScheduleRepeat.weekly, label: 'weekly'),
            UiSegmentedOption(value: ScheduleRepeat.monthly, label: 'monthly'),
            UiSegmentedOption(
              value: ScheduleRepeat.customDays,
              label: 'custom days',
            ),
          ],
          onChanged: (r) => setState(() {
            _schedRepeat = r;
            if (r == ScheduleRepeat.weekly) {
              _schedWeekdays = {
                _schedWeekdays.isEmpty
                    ? widget.clock().weekday
                    : _schedWeekdays.first,
              };
            }
            _scheduleError = null;
          }),
        ),
      ),
      if (_schedRepeat == ScheduleRepeat.once)
        _settingRow(
          context,
          'when',
          UiDateTimePicker(
            key: const ValueKey('schedule-datetime-picker'),
            value: '${_schedDate}T$_schedTime',
            defaultTime: _schedTime,
            size: UiSize.sm,
            onChanged: _onDateTimePicked,
          ),
        )
      else
        _settingRow(
          context,
          'time',
          UiTextarea(
            key: const ValueKey('schedule-time-input'),
            value: _schedTime,
            semanticLabel: 'Schedule time',
            placeholder: '09:00',
            rows: 1,
            autosize: true,
            maxRows: 1,
            size: UiSize.sm,
            onChanged: (value) => setState(() {
              _schedTime = value.trim();
              _scheduleError = null;
            }),
          ),
          hint: 'first run is the next matching time from now',
        ),
      if (_schedRepeat == ScheduleRepeat.monthly)
        _settingRow(
          context,
          'day of month',
          UiSelect(
            key: const ValueKey('schedule-day-of-month-picker'),
            label: 'Day of month',
            value: _schedDayOfMonth.toString(),
            options: [
              for (var day = 1; day <= 31; day++)
                UiSelectOption(value: '$day', label: '$day'),
            ],
            onChanged: (day) => setState(() {
              _schedDayOfMonth = int.parse(day);
              _scheduleError = null;
            }),
          ),
          hint: 'shorter months run on their last day',
        ),
      if (_schedRepeat == ScheduleRepeat.weekly ||
          _schedRepeat == ScheduleRepeat.customDays)
        _settingRow(
          context,
          _schedRepeat == ScheduleRepeat.weekly ? 'day' : 'days',
          Wrap(
            spacing: context.ui.space1,
            runSpacing: context.ui.space1,
            children: [
              for (var day = 1; day <= 7; day++)
                UiButton(
                  key: ValueKey('schedule-weekday-$day'),
                  label: ScheduledTask.weekdayShortNames[day - 1],
                  size: UiSize.sm,
                  variant: _schedWeekdays.contains(day)
                      ? UiButtonVariant.primary
                      : UiButtonVariant.outline,
                  onPressed: () => setState(() {
                    final next = {..._schedWeekdays};
                    if (_schedRepeat == ScheduleRepeat.weekly) {
                      next
                        ..clear()
                        ..add(day);
                    } else if (!next.remove(day)) {
                      next.add(day);
                    }
                    _schedWeekdays = next;
                    _scheduleError = null;
                  }),
                ),
            ],
          ),
        ),
      _actionsRow(context, error: _scheduleError, [
        UiButton(
          key: const ValueKey('schedule-save'),
          label: 'save',
          size: UiSize.sm,
          onPressed: () => _saveSchedule(settings),
        ),
        UiButton(
          key: const ValueKey('schedule-cancel'),
          label: 'cancel',
          size: UiSize.sm,
          variant: UiButtonVariant.ghost,
          onPressed: () => setState(() {
            _scheduleEditingId = null;
            _scheduleError = null;
          }),
        ),
      ]),
    ];
  }

  // ------------------------------------------------------------ API profiles

  /// A new profile's name for [provider].
  static String _profileDefaultName(String provider) => switch (provider) {
    'anthropic' => 'Claude',
    _ => apiProviderTitles[provider] ?? provider,
  };

  /// [base], or "[base] 2", "[base] 3", ... when another profile has it.
  static String _uniqueProfileName(
    Settings settings,
    String base, {
    String exceptId = '',
  }) {
    bool taken(String n) => settings.apiProfiles.any(
      (p) => p.id != exceptId && p.name.toLowerCase() == n.toLowerCase(),
    );
    if (!taken(base)) return base;
    for (var i = 2; ; i++) {
      if (!taken('$base $i')) return '$base $i';
    }
  }

  static String _hostOf(String url) {
    final uri = Uri.tryParse(url);
    return uri == null || uri.authority.isEmpty ? url : uri.authority;
  }

  /// Two lines about [p]: provider and model; then whether a key is saved
  /// (its last characters only) and where it sends (its own address, or the
  /// provider's).
  String _profileSummary(ApiProfile p) {
    final model = p.model.isNotEmpty
        ? p.model
        : (apiDefaultModels[p.provider] ?? '');
    final tail = _keyTails[p.keyName] ?? '';
    final compatible = p.provider == 'compatible';
    // The host keeps its port: two servers on one PC differ only there.
    final where = p.baseUrl.isNotEmpty
        ? _hostOf(p.baseUrl)
        : (compatible ? 'no address' : 'default address');
    return '${compatible ? 'compatible' : apiProviderTitles[p.provider] ?? p.provider}'
        ' · ${model.isEmpty ? 'no model' : _modelLabel(model)}\n'
        '${tail.isEmpty ? (compatible ? 'no token' : 'no key') : '····$tail'}'
        ' · $where';
  }

  void _resetProfileEditor() {
    _profileKeyDraft = '';
    _profileKeyCleared = false;
    _profileError = null;
    _profileTest = null;
    _profileTestOk = false;
    _profileTesting = false;
    _profileConfirmDelete = false;
  }

  /// One tap: this profile answers the home chat.
  void _useProfile(ApiProfile p) {
    _changeSettings(
      (s) => s.copyWith(
        apiActiveProfile: p.id,
        agentBackend: 'api',
        agentModel: s.agentBackend == 'api' ? null : '',
      ),
    );
  }

  void _editProfile(ApiProfile p) => setState(() {
    _profileDraft = p;
    _profileIsNew = false;
    _profileNameAuto = false;
    _resetProfileEditor();
  });

  void _newProfile(Settings settings) => setState(() {
    final id = ApiProfile.newId([for (final p in settings.apiProfiles) p.id]);
    _profileDraft = ApiProfile(
      id: id,
      name: _uniqueProfileName(settings, _profileDefaultName('anthropic')),
      keyName: ApiProfile.keyNameFor(id),
    );
    _profileIsNew = true;
    _profileNameAuto = true;
    _resetProfileEditor();
  });

  void _closeProfileEditor() => setState(() {
    _profileDraft = null;
    _resetProfileEditor();
  });

  /// Changes the draft; a test result no longer applies.
  void _changeDraft(ApiProfile Function(ApiProfile d) change) => setState(() {
    final d = _profileDraft;
    if (d == null) return;
    _profileDraft = change(d);
    _profileError = null;
    _profileTest = null;
    _profileConfirmDelete = false;
  });

  /// A new provider starts from its own defaults: nothing (address, model,
  /// fast mode, thinking) carries over from the other one.
  void _changeDraftProvider(String provider) {
    final settings = widget.shell.settings;
    _changeDraft(
      (d) => d.copyWith(
        provider: provider,
        baseUrl: '',
        model: '',
        fast: false,
        thinking: 'default',
        name: _profileNameAuto
            ? _uniqueProfileName(
                settings,
                _profileDefaultName(provider),
                exceptId: d.id,
              )
            : null,
      ),
    );
  }

  Future<void> _saveProfile() async {
    final d = _profileDraft;
    if (d == null) return;
    final settings = widget.shell.settings;
    final name = d.name.trim();
    final baseUrl = d.baseUrl.trim();
    final model = d.model.trim();
    final problem = name.isEmpty
        ? 'give it a name'
        : settings.apiProfiles.any(
            (p) => p.id != d.id && p.name.toLowerCase() == name.toLowerCase(),
          )
        ? 'there is already a profile called $name'
        : d.provider == 'compatible' && baseUrl.isEmpty
        ? "add your server's address (base URL)"
        : d.provider == 'compatible' && model.isEmpty
        ? 'add the model id your server runs'
        : null;
    if (problem != null) {
      setState(() => _profileError = problem);
      return;
    }
    final key = _profileKeyDraft.trim();
    try {
      if (key.isNotEmpty) {
        await _apiWrite(d.keyName, key);
      } else if (_profileKeyCleared) {
        await _apiDelete(d.keyName);
      }
    } catch (_) {
      // Never the error's text: it could carry the key.
      if (mounted) {
        setState(() => _profileError = "couldn't save the key; try again");
      }
      return;
    }
    final saved = d.copyWith(name: name, baseUrl: baseUrl, model: model);
    if (!mounted) return;
    setState(() {
      if (key.isNotEmpty) {
        _keyTails = {..._keyTails, d.keyName: _keyTail(key)};
      } else if (_profileKeyCleared) {
        _keyTails = {..._keyTails, d.keyName: ''};
      }
      _profileDraft = null;
      _resetProfileEditor();
    });
    _changeSettings((s) {
      final exists = s.apiProfiles.any((p) => p.id == saved.id);
      return s.copyWith(
        apiProfiles: exists
            ? [for (final p in s.apiProfiles) p.id == saved.id ? saved : p]
            : [...s.apiProfiles, saved],
        // The first profile is the one in use.
        apiActiveProfile: s.activeApiProfile == null ? saved.id : null,
      );
    });
  }

  /// A copy of the saved profile (its key copied too), opened for editing.
  Future<void> _duplicateProfile() async {
    final d = _profileDraft;
    if (d == null) return;
    final settings = widget.shell.settings;
    final original = settings.apiProfile(d.id) ?? d;
    final id = ApiProfile.newId([for (final p in settings.apiProfiles) p.id]);
    final copy = original.copyWith(
      id: id,
      name: _uniqueProfileName(settings, '${original.name} copy'),
      keyName: ApiProfile.keyNameFor(id),
    );
    String tail = '';
    try {
      final key = (await _apiRead(original.keyName)) ?? '';
      if (key.isNotEmpty) {
        await _apiWrite(copy.keyName, key);
        tail = _keyTail(key);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _profileError = "couldn't copy the key; try again");
      }
      return;
    }
    if (!mounted) return;
    _changeSettings((s) => s.copyWith(apiProfiles: [...s.apiProfiles, copy]));
    setState(() {
      _keyTails = {..._keyTails, copy.keyName: tail};
      _profileDraft = copy;
      _profileIsNew = false;
      _profileNameAuto = false;
      _resetProfileEditor();
    });
  }

  /// Asks once ("really delete?"), then deletes the profile and its key.
  Future<void> _deleteProfile() async {
    final d = _profileDraft;
    if (d == null) return;
    if (!_profileConfirmDelete) {
      setState(() => _profileConfirmDelete = true);
      return;
    }
    final settings = widget.shell.settings;
    if (!settings.apiProfiles.any(
      (p) => p.id != d.id && p.keyName == d.keyName,
    )) {
      try {
        await _apiDelete(d.keyName);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() {
      _keyTails = {..._keyTails}..remove(d.keyName);
      _profileDraft = null;
      _resetProfileEditor();
    });
    _changeSettings((s) {
      final rest = [
        for (final p in s.apiProfiles)
          if (p.id != d.id) p,
      ];
      return s.copyWith(
        apiProfiles: rest,
        apiActiveProfile: s.apiActiveProfile == d.id
            ? (rest.isEmpty ? '' : rest.first.id)
            : null,
      );
    });
  }

  /// Tests the draft as it is (a typed key, else the saved one) with one
  /// tiny request; the result shows under the buttons, never with the key.
  Future<void> _testProfile() async {
    final d = _profileDraft;
    if (d == null) return;
    setState(() {
      _profileTesting = true;
      _profileTest = 'testing...';
      _profileTestOk = false;
    });
    String? reason;
    var key = _profileKeyDraft.trim();
    try {
      if (key.isEmpty && !_profileKeyCleared) {
        key = (await _apiRead(d.keyName)) ?? '';
      }
      final config = apiConfigForProfile(
        d.copyWith(baseUrl: d.baseUrl.trim(), model: d.model.trim()),
        key,
      );
      reason = config.problem.isNotEmpty
          ? config.problem
          : await (widget.apiConnectionTest ?? apiTestConnection)(config);
      if (reason == null && mounted) {
        setState(() {
          _profileTesting = false;
          _profileTestOk = true;
          _profileTest =
              'ok: connected to ${_hostOf(config.effectiveBaseUrl)}, ${config.effectiveModel}';
        });
        return;
      }
    } catch (_) {
      reason = 'test failed';
    }
    if (mounted) {
      setState(() {
        _profileTesting = false;
        _profileTestOk = false;
        _profileTest = reason;
      });
    }
  }

  List<Widget> _profileRows(BuildContext context, Settings settings) {
    final profiles = settings.apiProfiles;
    final draft = _profileDraft;
    final api = settings.agentBackend == 'api';
    return [
      if (profiles.isEmpty && draft == null)
        const SettingsRow(
          key: ValueKey('api-profiles-empty'),
          title: 'no API profiles yet',
          hint: 'Claude, OpenAI or a model on your PC',
        ),
      for (final p in profiles)
        if (draft != null && !_profileIsNew && draft.id == p.id)
          _profileEditor(context, settings)
        else
          SettingsRow(
            key: ValueKey('api-profile-${p.id}'),
            selected: p.id == settings.apiActiveProfile,
            leading: Text(
              p.id == settings.apiActiveProfile ? '●' : '○',
              style: context.uiText.code.copyWith(
                color: p.id == settings.apiActiveProfile
                    ? context.ui.primary
                    : context.ui.textMuted,
              ),
            ),
            title: p.id == settings.apiActiveProfile
                ? '${p.name}${api ? '  (in use)' : '  (picked)'}'
                : p.name,
            onTap: () => _useProfile(p),
            trailing: UiButton(
              key: ValueKey('api-profile-edit-${p.id}'),
              label: 'edit',
              size: UiSize.sm,
              variant: UiButtonVariant.ghost,
              onPressed: () => _editProfile(p),
            ),
            // The summary wraps: provider, model, address and key all matter.
            child: Text(
              _profileSummary(p),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.uiText.body.copyWith(
                fontSize: context.ui.fontSizeSm,
                color: context.ui.textMuted,
              ),
            ),
          ),
      if (draft != null && _profileIsNew) _profileEditor(context, settings),
    ];
  }

  /// The profile being added or edited, in a bordered box of its own.
  Widget _profileEditor(BuildContext context, Settings settings) {
    final d = _profileDraft!;
    final compatible = d.provider == 'compatible';
    final endpoint = apiThinkingEndpoint(d.baseUrl);
    final suggested = apiSuggestedModels[d.provider] ?? const <String>[];
    final model = d.model.isNotEmpty
        ? d.model
        : (apiDefaultModels[d.provider] ?? '');
    final savedTail = _profileKeyCleared ? '' : (_keyTails[d.keyName] ?? '');
    final defaultUrl = apiDefaultBaseUrls[d.provider] ?? '';
    final error = _profileError;
    return KeyedSubtree(
      key: ValueKey('api-profile-editor-${d.id}'),
      child: UiList(
        children: [
          SettingsRow(
            title: _profileIsNew ? 'new profile' : 'edit profile',
            hint: 'its own address, key and model',
          ),
          _settingRow(
            context,
            'name',
            UiInput(
              key: const ValueKey('api-profile-name'),
              value: d.name,
              semanticLabel: 'Profile name',
              placeholder: 'e.g. Claude, PC model',
              onChanged: (v) {
                _profileNameAuto = false;
                _changeDraft((d) => d.copyWith(name: v));
              },
            ),
          ),
          _settingRow(
            context,
            'provider',
            SettingsChoices<String>(
              key: const ValueKey('api-provider'),
              label: 'API provider',
              value: d.provider,
              options: [
                for (final p in apiProviders)
                  UiSegmentedOption(value: p, label: apiProviderTitles[p]!),
              ],
              onChanged: _changeDraftProvider,
            ),
            hint: compatible ? 'any OpenAI-style server' : null,
          ),
          if (suggested.isNotEmpty)
            _settingRow(
              context,
              'model',
              SettingsChoices<String>(
                key: const ValueKey('api-model-choice'),
                label: 'API model',
                value: suggested.contains(model) ? model : '',
                options: [
                  for (final m in suggested)
                    UiSegmentedOption(value: m, label: _modelLabel(m)),
                ],
                // Saved as picked, so a later change of the default never moves it.
                onChanged: (m) => _changeDraft((d) => d.copyWith(model: m)),
              ),
            ),
          _settingRow(
            context,
            suggested.isEmpty ? 'model' : 'or another model',
            UiInput(
              key: const ValueKey('api-model'),
              value: suggested.contains(model) ? '' : d.model,
              semanticLabel: 'API model id',
              placeholder: suggested.isEmpty
                  ? 'model id, e.g. llama3.3'
                  : 'any other model id',
              onChanged: (v) =>
                  _changeDraft((d) => d.copyWith(model: v.trim())),
            ),
            hint: 'using: ${model.isEmpty ? 'none yet' : model}',
          ),
          _settingRow(
            context,
            'base URL',
            UiInput(
              key: const ValueKey('api-base-url'),
              value: d.baseUrl,
              semanticLabel: 'API base URL',
              placeholder: compatible
                  ? 'http://your-server:8080/v1'
                  : defaultUrl,
              onChanged: (v) =>
                  _changeDraft((d) => d.copyWith(baseUrl: v.trim())),
            ),
            hint: compatible
                ? "required: your server's address"
                : 'empty: $defaultUrl',
          ),
          SettingsRow(
            title: compatible ? 'token' : 'API key',
            hint: savedTail.isNotEmpty && _profileKeyDraft.isEmpty
                ? 'saved ····$savedTail (encrypted)'
                : compatible
                ? 'only if your server asks for one'
                : 'kept encrypted on this phone only',
            child: UiPasswordInput(
              key: const ValueKey('api-key'),
              value: _profileKeyDraft,
              placeholder: savedTail.isEmpty
                  ? (compatible ? 'paste token' : 'paste key')
                  : 'paste a new one',
              onChanged: (v) => setState(() {
                _profileKeyDraft = v;
                _profileTest = null;
              }),
            ),
          ),
          if (compatible)
            _settingRow(
              context,
              'thinking',
              SettingsChoices<String>(
                key: const ValueKey('api-thinking'),
                label: 'Thinking',
                value: d.thinking,
                options: [
                  for (final m in apiThinkingModes)
                    UiSegmentedOption(value: m, label: m),
                ],
                onChanged: (v) => _changeDraft((d) => d.copyWith(thinking: v)),
              ),
              hint: apiThinkingHint(endpoint, d.thinking),
            ),
          // OpenRouter takes an effort along with thinking on.
          if (!compatible ||
              (endpoint == ApiThinkingEndpoint.openRouter &&
                  d.thinking == 'on'))
            _settingRow(
              context,
              'effort',
              SettingsChoices<String>(
                key: const ValueKey('api-effort'),
                label: 'Reasoning effort',
                value: d.effort,
                options: const [
                  UiSegmentedOption(value: 'low', label: 'low'),
                  UiSegmentedOption(value: 'medium', label: 'medium'),
                  UiSegmentedOption(value: 'high', label: 'high'),
                ],
                onChanged: (v) => _changeDraft((d) => d.copyWith(effort: v)),
              ),
              hint: 'low answers fastest',
            ),
          if (apiSupportsFast(d.provider, model))
            SettingsRow(
              key: const ValueKey('api-fast'),
              title: 'fast mode',
              hint: 'faster answers on this model',
              trailing: UiSwitch(
                value: d.fast,
                semanticLabel: 'API fast mode',
                size: UiSize.sm,
                onChanged: (v) => _changeDraft((d) => d.copyWith(fast: v)),
              ),
            ),
          SettingsRow(
            child: Wrap(
              spacing: context.ui.space2,
              runSpacing: context.ui.space2,
              children: [
                UiButton(
                  key: const ValueKey('api-profile-save'),
                  label: 'save',
                  size: UiSize.sm,
                  onPressed: _saveProfile,
                ),
                UiButton(
                  key: const ValueKey('api-test'),
                  label: _profileTesting ? 'testing...' : 'test connection',
                  size: UiSize.sm,
                  variant: UiButtonVariant.outline,
                  onPressed: _profileTesting ? null : _testProfile,
                ),
                UiButton(
                  key: const ValueKey('api-profile-cancel'),
                  label: 'cancel',
                  size: UiSize.sm,
                  variant: UiButtonVariant.ghost,
                  onPressed: _closeProfileEditor,
                ),
                if (savedTail.isNotEmpty)
                  UiButton(
                    key: const ValueKey('api-key-clear'),
                    label: compatible ? 'clear token' : 'clear key',
                    size: UiSize.sm,
                    variant: UiButtonVariant.ghost,
                    onPressed: () => setState(() {
                      _profileKeyCleared = true;
                      _profileKeyDraft = '';
                      _profileTest = null;
                    }),
                  ),
                if (!_profileIsNew) ...[
                  UiButton(
                    key: const ValueKey('api-profile-duplicate'),
                    label: 'duplicate',
                    size: UiSize.sm,
                    variant: UiButtonVariant.outline,
                    onPressed: _duplicateProfile,
                  ),
                  UiButton(
                    key: const ValueKey('api-profile-delete'),
                    label: _profileConfirmDelete ? 'really delete?' : 'delete',
                    size: UiSize.sm,
                    variant: UiButtonVariant.destructive,
                    onPressed: _deleteProfile,
                  ),
                ],
              ],
            ),
          ),
          if (error != null || _profileTest != null)
            SettingsRow(
              key: const ValueKey('api-test-result'),
              child: Text(
                error ??
                    (_profileTestOk || _profileTesting
                        ? _profileTest!
                        : 'failed: ${_profileTest!}'),
                style: context.uiText.code.copyWith(
                  color: error != null || (!_profileTestOk && !_profileTesting)
                      ? context.ui.danger
                      : _profileTesting
                      ? context.ui.textMuted
                      : context.ui.success,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// "claude-haiku-5-5" -> "haiku 5.5".
  static String _modelLabel(String id) {
    final m = RegExp(r'^claude-([a-z]+)-(\d+)-(\d+)$').firstMatch(id);
    return m == null ? id : '${m[1]} ${m[2]}.${m[3]}';
  }

  List<Widget> _permissionsSection(BuildContext context) {
    bool on(_PermissionRow row) => _permissions[row.permission] ?? false;
    final rows = [for (final g in _permissionGroups) ...g.rows];
    final missing = rows.where((row) => !on(row)).length;
    return [
      SettingsGroup(
        children: [
          SettingsRow(
            key: const ValueKey('grant-all-missing-permissions'),
            title: missing == 0
                ? 'all ${rows.length} granted'
                : '$missing of ${rows.length} missing',
            hint: missing == 0
                ? 'nothing left to do'
                : 'tap to go through them one by one',
            onTap: missing == 0 ? null : _grantAllMissing,
            trailing: missing == 0 ? null : const SettingsTag('grant'),
          ),
        ],
      ),
      for (final group in _permissionGroups)
        SettingsGroup(
          title: group.title,
          children: [
            for (final row in group.rows)
              SettingsRow(
                title: row.name,
                hint: row.use,
                onTap: () => _permission(row.name),
                trailing: SettingsTag(
                  on(row) ? 'on' : 'off',
                  key: ValueKey('permission-${row.name}'),
                  active: on(row),
                ),
              ),
          ],
        ),
    ];
  }

  void _permission(String name) {
    _enqueue(() async {
      final result = await widget.shell.run('permissions $name');
      await _refreshPermissions();
      return result;
    });
  }

  void _grantAllMissing() {
    _enqueue(() async {
      final result = await widget.shell.run('permissions all');
      await _refreshPermissions();
      return result;
    });
  }
}

class _PermissionRow {
  const _PermissionRow(this.name, this.permission, [this.use]);
  final String name;

  /// What it is for, where the name doesn't say.
  final String? use;
  final LauncherPermission permission;
}

class _FeedbackNote {
  const _FeedbackNote(this.name, this.modified);
  final String name;
  final double modified;
  String get label =>
      name.replaceFirst(RegExp(r'\.md$'), '').replaceAll('_', ' ');
}

const _permissionGroups = <({String title, List<_PermissionRow> rows})>[
  (
    title: 'launcher and agent',
    rows: [
      _PermissionRow(
        'home',
        LauncherPermission.home,
        'keeps this as your home app',
      ),
      _PermissionRow(
        'accessibility',
        LauncherPermission.accessibility,
        'the agent reads and taps the screen; blocks reels',
      ),
      _PermissionRow(
        'overlay',
        LauncherPermission.overlay,
        'the agent pill over other apps',
      ),
      _PermissionRow(
        'battery',
        LauncherPermission.battery,
        'keeps Linux and the agent running with the screen off',
      ),
      _PermissionRow(
        'files',
        LauncherPermission.files,
        'all files, for the terminal and Linux',
      ),
      _PermissionRow('usage', LauncherPermission.usage, 'which apps you used'),
    ],
  ),
  (
    title: 'people',
    rows: [
      _PermissionRow('phone', LauncherPermission.phone),
      _PermissionRow('contacts', LauncherPermission.contacts),
      _PermissionRow('call log', LauncherPermission.callLog),
      _PermissionRow('sms', LauncherPermission.sms),
      _PermissionRow('calendar', LauncherPermission.calendar),
    ],
  ),
  (
    title: 'camera, sound and place',
    rows: [
      _PermissionRow('camera', LauncherPermission.camera),
      _PermissionRow('mic', LauncherPermission.mic),
      _PermissionRow('gallery', LauncherPermission.gallery),
      _PermissionRow('location', LauncherPermission.location),
      _PermissionRow(
        'music',
        LauncherPermission.music,
        'notifications and media controls',
      ),
    ],
  ),
  (
    title: 'phone controls',
    rows: [
      _PermissionRow(
        'settings',
        LauncherPermission.settings,
        'brightness and screen settings',
      ),
      _PermissionRow('dnd', LauncherPermission.dnd, 'do not disturb'),
      _PermissionRow('wifi', LauncherPermission.wifi),
      _PermissionRow('bluetooth', LauncherPermission.bluetooth),
    ],
  ),
];
