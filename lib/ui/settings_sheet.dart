import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import '../agent/agent_cli.dart';
import '../agent/voice_api.dart';
import '../core/contracts.dart';
import 'home_agent.dart';

enum SettingsCategory {
  wallpaper,
  lockscreen,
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
  });

  /// The home bar's agent (agent category: logins, voice keys).
  final HomeAgent? agent;
  final SettingsCategory category;
  final ShellApi shell;
  final PlatformServices? platform;
  final ScrollController? controller;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet>
    with WidgetsBindingObserver {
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

  @override
  void initState() {
    super.initState();
    _banner = widget.shell.settings.banner;
    WidgetsBinding.instance.addObserver(this);
    if (widget.category == SettingsCategory.permissions) _refreshPermissions();
    if (widget.category == SettingsCategory.quick) _loadApps();
    if (widget.category == SettingsCategory.lockscreen) {
      _loadLockWallpaperPreview();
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

  Widget _section(BuildContext context, String title, List<Widget> children) =>
      Padding(
        padding: EdgeInsets.only(bottom: context.ui.space3),
        child: UiCard(
          // Sheets and edit tiles are deliberately solid: no live blur while editing.
          glass: false,
          padding: UiSize.sm,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.only(
                  left: context.ui.space2,
                  right: context.ui.space2,
                  bottom: context.ui.space1,
                ),
                child: Text(
                  title,
                  style: context.uiText.caption.copyWith(
                    color: context.ui.primary,
                  ),
                ),
              ),
              UiList(children: children),
            ],
          ),
        ),
      );

  Widget _settingRow(
    BuildContext context,
    String title,
    Widget child, {
    String? hint,
    VoidCallback? onTap,
  }) => UiListItem(title: title, hint: hint, onTap: onTap, child: child);

  @override
  Widget build(BuildContext context) {
    final settings = widget.shell.settings;
    final children = switch (widget.category) {
      SettingsCategory.wallpaper => _wallpaper(context, settings),
      SettingsCategory.lockscreen => _lockscreen(context, settings),
      SettingsCategory.colours => _colours(context, settings),
      SettingsCategory.text => _text(context, settings),
      SettingsCategory.clock => _clock(context, settings),
      SettingsCategory.keys => _keys(context, settings),
      SettingsCategory.reels => _reels(context, settings),
      SettingsCategory.permissions => _permissionsSection(context),
      SettingsCategory.quick => _quick(context, settings),
      SettingsCategory.agent => _agentSection(context, settings),
    };
    return ListView(
      controller: widget.controller,
      padding: UiBottomSheet.bodyPadding(context),
      children: [_section(context, '[${widget.category.name}]', children)],
    );
  }

  List<Widget> _wallpaper(BuildContext context, Settings settings) => [
    _settingRow(
      context,
      'mode',
      UiSegmented<BgMode>(
        label: 'Wallpaper mode',
        size: UiSize.sm,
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
    if (settings.bgMode == BgMode.image) ...[
      _settingRow(
        context,
        'wallpapers',
        _wallpaperGrid(context, settings),
        hint: 'tap to select · × to remove',
      ),
    ],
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
  ];

  List<Widget> _lockscreen(BuildContext context, Settings settings) => [
    _settingRow(
      context,
      'lock screen',
      Wrap(
        key: const ValueKey('lock-screen-wallpaper'),
        spacing: context.ui.space2,
        runSpacing: context.ui.space1,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          UiButton(
            label: 'use current wallpaper',
            size: UiSize.sm,
            onPressed: () => _setLockWallpaper(settings.currentWallpaperPath),
          ),
          UiButton(
            label: 'pick photo',
            size: UiSize.sm,
            onPressed: () async {
              final path = await widget.platform?.pickWallpaper();
              await _setLockWallpaper(path);
            },
          ),
          if (_lockWallpaperPreview != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Image.memory(
                _lockWallpaperPreview!,
                key: const ValueKey('lock-screen-wallpaper-preview'),
                width: 42,
                height: 42,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              ),
            ),
        ],
      ),
      hint: _lockWallpaperMessage ?? 'set the Android lock screen only',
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
    _settingRow(
      context,
      'accent',
      UiColorPicker(
        value: uiColorToHex(Color(settings.accent)),
        swatches: const ['#7ce38b', '#e8b04a', '#7fb7ff', '#ff8fc7'],
        onChanged: _accentChanged,
      ),
      hint: _accentError,
    ),
    UiListItem(
      title: 'colour icons',
      trailing: UiSwitch(
        value: settings.colourIcons,
        semanticLabel: 'colour icons',
        size: UiSize.sm,
        onChanged: (value) =>
            _changeSettings((s) => s.copyWith(colourIcons: value)),
      ),
    ),
  ];

  List<Widget> _text(BuildContext context, Settings settings) => [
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
          UiSelectOption(value: 'fira', label: 'fira', fontFamily: 'Fira Code'),
          UiSelectOption(value: 'vt323', label: 'vt323', fontFamily: 'VT323'),
        ],
        onChanged: (font) => _changeSettings((s) => s.copyWith(font: font)),
      ),
    ),
    _settingRow(
      context,
      'banner',
      UiInput(
        value: _banner,
        semanticLabel: 'Banner text',
        placeholder: 'A-Z0-9, max 8',
        invalid: _bannerError != null,
        onChanged: _bannerChanged,
      ),
      hint: _bannerError,
    ),
    UiListItem(
      title: 'glitch',
      trailing: UiSwitch(
        value: settings.glitch,
        semanticLabel: 'glitch',
        size: UiSize.sm,
        onChanged: (value) => _changeSettings((s) => s.copyWith(glitch: value)),
      ),
    ),
  ];

  List<Widget> _clock(BuildContext context, Settings settings) => [
    _settingRow(
      context,
      'format',
      UiSegmented<bool>(
        label: 'Clock format',
        size: UiSize.sm,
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
      'week starts',
      UiSegmented<WeekStart>(
        label: 'Week start',
        size: UiSize.sm,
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
  ];

  List<Widget> _keys(BuildContext context, Settings settings) => [
    _settingRow(
      context,
      'bracket pair',
      UiSegmented<String>(
        label: 'Bracket pair',
        size: UiSize.sm,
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
    ),
  ];

  List<Widget> _reels(BuildContext context, Settings settings) => [
    for (final app in const [
      'instagram',
      'snapchat',
      ...Settings.teachOnlyApps,
    ])
      UiListItem(
        key: ValueKey('reels-$app'),
        title: '$app blocked',
        trailing: UiSwitch(
          value: settings.reelsBlockedFor(app),
          semanticLabel: '$app blocked',
          size: UiSize.sm,
          onChanged: (value) => _run('reels $app ${value ? 'block' : 'allow'}'),
        ),
      ),
    Padding(
      padding: EdgeInsets.all(context.ui.space2),
      child: Text(
        'To block a reels screen: open it, pull down Quick Settings, tap "Block this screen". '
        '"Allow this screen" undoes a mistake. In the terminal: reels rules, reels forget <app>.',
        style: context.uiText.caption.copyWith(color: context.ui.textMuted),
      ),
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
      for (var i = 0; i < 2; i++)
        _settingRow(
          context,
          'button ${i + 1}',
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
          hint: i == 0 ? 'top' : 'bottom',
        ),
      _settingRow(
        context,
        'reset',
        UiButton(
          label: 'camera + assistant',
          size: UiSize.sm,
          onPressed: () => _changeSettings(
            (s) => s.copyWith(quickApps: Settings.defaultQuickApps),
          ),
        ),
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
  Widget _agentPicker(String key, String label, String value, List<String> choices, ValueChanged<String> onChanged) =>
      choices.length <= Settings.agentBackends.length
          ? UiSegmented<String>(
              key: ValueKey(key),
              label: label,
              size: UiSize.sm,
              value: value,
              options: [for (final c in choices) UiSegmentedOption(value: c, label: c)],
              onChanged: onChanged,
            )
          : UiCombobox(
              key: ValueKey(key),
              label: label,
              value: value,
              clearable: false,
              options: [for (final c in choices) UiComboboxOption(value: c, label: c)],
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
    final others = [for (final c in settings.customAgents) if (c.name != old) c.name];
    final problem =
        CustomAgent.nameProblem(name, others) ?? (_draftCommand.trim().isEmpty ? 'give it a command' : null);
    if (problem != null) {
      setState(() => _agentError = problem);
      return;
    }
    final agent = CustomAgent(name: name, command: _draftCommand.trim(), workdir: _draftWorkdir.trim());
    setState(() => _agentEditing = null);
    _changeSettings((s) => s.copyWith(
          customAgents: old.isEmpty
              ? [...s.customAgents, agent]
              : [for (final c in s.customAgents) c.name == old ? agent : c],
          // A renamed agent stays chosen where it was.
          agentBackend: old.isNotEmpty && s.agentBackend == old ? name : null,
        ));
  }

  void _deleteAgent(String name) {
    setState(() => _agentEditing = null);
    _changeSettings((s) => s.copyWith(
          customAgents: [for (final c in s.customAgents) if (c.name != name) c],
          // Where it was chosen, Claude takes over.
          agentBackend: s.agentBackend == name ? 'claude' : null,
          agentModel: s.agentBackend == name ? '' : null,
        ));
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
        hint: 'runs in Linux with bash, like the built-in agents (it can run anything). '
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
      _settingRow(
        context,
        _agentError ?? '',
        Wrap(
          spacing: context.ui.space2,
          runSpacing: context.ui.space2,
          children: [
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
              variant: UiButtonVariant.outline,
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
          ],
        ),
      ),
    ];
  }

  List<Widget> _customAgents(BuildContext context, Settings settings) => [
        for (final a in settings.customAgents)
          if (_agentEditing == a.name)
            ..._agentEditor(context)
          else
            UiListItem(
              key: ValueKey('custom-agent-${a.name}'),
              title: a.name,
              hint: '${a.command}${a.workdir.isEmpty ? '' : '  (in ${a.workdir})'}',
              onTap: () => _editAgent(a),
              trailing: Text(
                '[edit]',
                style: context.uiText.code.copyWith(color: context.ui.textMuted),
              ),
            ),
        if (_agentEditing == '') ..._agentEditor(context),
        if (_agentEditing == null)
          _settingRow(
            context,
            'your agents',
            UiButton(
              key: const ValueKey('custom-agent-add'),
              label: 'add an agent',
              size: UiSize.sm,
              variant: UiButtonVariant.outline,
              onPressed: () => _editAgent(null),
            ),
            hint: 'your own command as an agent, for the home chat',
          ),
      ];

  List<Widget> _agentSection(BuildContext context, Settings settings) {
    final agent = widget.agent;
    final status = agent?.status;
    final provider = settings.voiceProvider;
    final custom = settings.customAgent(settings.agentBackend);
    return [
      _settingRow(
        context,
        'home chat',
        _agentPicker('agent-picker', 'Home chat agent', settings.agentBackend, settings.agentChoices,
            (b) => _run('agent use $b')),
        hint: custom != null
            ? 'what you type that is not a command goes to your command; each message runs it afresh'
            : settings.agentBackend == 'agy'
                ? 'what you type that is not a command goes to it. agy stays running while the screen is on; /clear starts a new conversation'
                : 'what you type that is not a command goes to it. /clear starts a new conversation',
      ),
      if (custom == null)
      _settingRow(
        context,
        'chat model',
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
      for (final cli in AgentCli.all)
        UiListItem(
          key: ValueKey('agent-${cli.name}'),
          title: cli.title,
          hint: status == null
              ? 'Linux not installed yet: open a terminal tab once'
              : !status.of(cli).installed
              ? 'not installed: tap to install and log in'
              : status.of(cli).loggedIn
              ? 'logged in: tap to log in again'
              : 'not logged in: tap to log in',
          onTap: status == null || agent == null
              ? null
              : () {
                  Navigator.of(context).maybePop();
                  agent.handle(AgentRequest(AgentRequestKind.login, cli.name));
                },
          trailing: Text(
            status == null
                ? '[--]'
                : !status.of(cli).installed
                ? '[install]'
                : status.of(cli).loggedIn
                ? '[ready]'
                : '[log in]',
            style: context.uiText.code.copyWith(
              color:
                  status != null &&
                      status.of(cli).installed &&
                      status.of(cli).loggedIn
                  ? context.ui.primary
                  : context.ui.textMuted,
            ),
          ),
        ),
      ..._customAgents(context, settings),
      _settingRow(
        context,
        'voice',
        UiSegmented<String>(
          label: 'Voice mode answered by',
          size: UiSize.sm,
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
          'agent' => 'the agent above answers (it must be logged in); the mic button by the prompt starts voice',
          'server' => 'custom voice server (SSH): a speech server of your own hears and speaks, '
              'the home chat agent above answers and works the phone. off until you set the target and command',
          _ => 'your own ${voiceProviderTitles[provider]} API key; it can run phone commands in Linux',
        },
      ),
      UiListItem(
        key: const ValueKey('voice-trigger'),
        title: 'voice button',
        hint: settings.voiceTrigger ? voiceTriggerSetup : 'a long press of the side button or your earbuds turns voice on and off',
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
            onChanged: (t) => _changeSettings((s) => s.copyWith(speechServerTarget: t.trim())),
          ),
          hint: 'reached from Linux with your own ssh config, keys and known hosts (key login, host key already trusted)',
        ),
        _settingRow(
          context,
          'command',
          UiInput(
            key: const ValueKey('speech-server-command'),
            value: settings.speechServerCommand,
            semanticLabel: 'Voice server command',
            placeholder: 'e.g. ~/bin/speech-server',
            onChanged: (c) => _changeSettings((s) => s.copyWith(speechServerCommand: c.trim())),
          ),
          hint: 'runs your server there; it speaks the voice server protocol on its input and output (docs/voice-server-protocol.md)',
        ),
      ],
      if (voiceDefaultModels.containsKey(provider) && agent != null) ...[
        _settingRow(
          context,
          'api key',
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
    ];
  }

  List<Widget> _permissionsSection(BuildContext context) => [
    for (final row in _permissionRows)
      UiListItem(
        title: row.name,
        onTap: () => _permission(row.name),
        trailing: Text(
          (_permissions[row.permission] ?? false) ? '[on]' : '[off]',
          key: ValueKey('permission-${row.name}'),
          style: context.uiText.code.copyWith(
            color: (_permissions[row.permission] ?? false)
                ? context.ui.primary
                : context.ui.textMuted,
          ),
        ),
      ),
  ];

  void _permission(String name) {
    _enqueue(() async {
      final result = await widget.shell.run('permissions $name');
      await _refreshPermissions();
      return result;
    });
  }
}

class _PermissionRow {
  const _PermissionRow(this.name, this.permission);
  final String name;
  final LauncherPermission permission;
}

const _permissionRows = [
  _PermissionRow('home', LauncherPermission.home),
  _PermissionRow('phone', LauncherPermission.phone),
  _PermissionRow('contacts', LauncherPermission.contacts),
  _PermissionRow('call log', LauncherPermission.callLog),
  _PermissionRow('files', LauncherPermission.files),
  _PermissionRow('accessibility', LauncherPermission.accessibility),
  _PermissionRow('battery', LauncherPermission.battery),
  _PermissionRow('music', LauncherPermission.music),
  _PermissionRow('wifi', LauncherPermission.wifi),
  _PermissionRow('bluetooth', LauncherPermission.bluetooth),
  _PermissionRow('sms', LauncherPermission.sms),
  _PermissionRow('location', LauncherPermission.location),
  _PermissionRow('mic', LauncherPermission.mic),
  _PermissionRow('camera', LauncherPermission.camera),
  _PermissionRow('gallery', LauncherPermission.gallery),
  _PermissionRow('dnd', LauncherPermission.dnd),
  _PermissionRow('settings', LauncherPermission.settings),
  _PermissionRow('calendar', LauncherPermission.calendar),
  _PermissionRow('usage', LauncherPermission.usage),
];
