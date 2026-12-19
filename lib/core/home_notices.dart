import 'dart:convert';
import 'dart:io';

/// What a [HomeNotice] is about: its icon in the strip, and its history line.
enum HomeNoticeKind {
  /// A message another agent left (`phone inbox`).
  inbox,

  /// A scheduled task ran (Settings -> Agent -> Scheduled tasks).
  scheduled,

  /// A newer version of the launcher is out.
  update,

  /// Anything else.
  other;

  static HomeNoticeKind parse(Object? name) =>
      values.asNameMap()[name] ?? HomeNoticeKind.other;
}

/// One notice in the home screen's strip (under the calendar).
///
/// Opened, it becomes a history entry: the one at [historyAt] when it has one
/// (an inbox message or a scheduled run already logged its turn there), or a
/// new one made of [title] and [body]. A notice with [onOpen] runs that
/// instead.
class HomeNotice {
  HomeNotice({
    required this.id,
    required this.kind,
    required this.title,
    this.body = '',
    DateTime? createdAt,
    this.opened = false,
    this.historyAt,
    this.onOpen,
  }) : createdAt = createdAt ?? DateTime.now();

  /// Unique; adding a notice with an id already there replaces that one
  /// (and keeps it read if it was).
  final String id;
  final HomeNoticeKind kind;
  final String title;

  /// Its text in full (plain or markdown), for the history entry.
  final String body;
  final DateTime createdAt;

  /// Seen (tapped or swiped away): no longer in the strip.
  bool opened;

  /// The time of the history entry it opens (its typed line's time, see
  /// `logLineTime`); null until it has one.
  DateTime? historyAt;

  /// Runs on open instead of the history entry. Not saved: whoever adds such
  /// a notice adds it again (same [id]) at every start.
  final void Function()? onOpen;

  /// Its typed line when it goes into the history as a new entry.
  String get historyLine => '[${kind.name}] $title';

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'title': title,
    if (body.isNotEmpty) 'body': body,
    'createdAt': createdAt.toIso8601String(),
    if (opened) 'opened': true,
    if (historyAt case final t?) 'historyAt': t.toIso8601String(),
  };

  static HomeNotice? fromJson(Object? value) {
    if (value is! Map) return null;
    final id = value['id'];
    final title = value['title'];
    final created = DateTime.tryParse(value['createdAt']?.toString() ?? '');
    if (id is! String || title is! String || created == null) return null;
    return HomeNotice(
      id: id,
      kind: HomeNoticeKind.parse(value['kind']),
      title: title,
      body: value['body'] is String ? value['body'] as String : '',
      createdAt: created,
      opened: value['opened'] == true,
      historyAt: DateTime.tryParse(value['historyAt']?.toString() ?? ''),
    );
  }
}

/// The notices for the home screen's strip, newest first, saved across
/// restarts. The strip shows the [unopened] ones and hides when there are
/// none.
///
/// To post one from anywhere that has it (the home agent, the shell as
/// `ShellApi.notices`, an update check):
///
/// ```dart
/// notices.add(HomeNotice(
///   id: 'update-1.10.57',              // the same id again replaces it
///   kind: HomeNoticeKind.update,
///   title: 'update available: 1.10.57',
///   body: 'what is new ...',           // its history entry's text
///   onOpen: () => openTheUpdate(),     // optional: instead of the history
/// ));
/// notices.remove('update-1.10.57');    // gone, read or not
/// ```
///
/// [markOpened] is what a tap or a swipe does; `notices clear` in the
/// terminal marks them all.
class HomeNotices {
  HomeNotices({this.store});

  /// Notices kept (read ones go first past this).
  static const maxNotices = 100;

  /// Where they are saved; none in tests that don't need it.
  HomeNoticeStore? store;

  final _all = <HomeNotice>[];
  final _listeners = <void Function()>[];
  bool _loaded = false;

  /// Every notice kept, newest first.
  List<HomeNotice> get all => List.unmodifiable(_all);

  /// The strip's rows, newest first.
  List<HomeNotice> get unopened => [
    for (final n in _all)
      if (!n.opened) n,
  ];

  HomeNotice? byId(String id) {
    for (final n in _all) {
      if (n.id == id) return n;
    }
    return null;
  }

  void addListener(void Function() listener) => _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);

  /// Adds [notice] on top (replacing one with its id, which stays read if it
  /// was) and saves.
  HomeNotice add(HomeNotice notice) {
    final old = byId(notice.id);
    if (old != null) {
      notice.opened = notice.opened || old.opened;
      notice.historyAt ??= old.historyAt;
      _all.remove(old);
    }
    _all.insert(0, notice);
    _trim();
    _changed();
    return notice;
  }

  /// Gone from the strip and the saved list.
  void remove(String id) {
    final before = _all.length;
    _all.removeWhere((n) => n.id == id);
    if (_all.length != before) _changed();
  }

  /// Seen: out of the strip (kept, so the same id doesn't come back unread).
  void markOpened(String id, {DateTime? historyAt}) {
    final n = byId(id);
    if (n == null) return;
    n.opened = true;
    n.historyAt ??= historyAt;
    _changed();
  }

  /// Every notice read; how many were new.
  int markAllOpened() {
    var count = 0;
    for (final n in _all) {
      if (!n.opened) {
        n.opened = true;
        count++;
      }
    }
    if (count > 0) _changed();
    return count;
  }

  /// Reads the saved notices; ones added meanwhile stay on top.
  Future<void> load() async {
    final saved = await store?.load() ?? const <HomeNotice>[];
    _loaded = true;
    for (final n in saved) {
      if (byId(n.id) == null) _all.add(n);
    }
    _all.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _trim();
    _changed();
  }

  void _trim() {
    while (_all.length > maxNotices) {
      final i = _all.lastIndexWhere((n) => n.opened);
      _all.removeAt(i < 0 ? _all.length - 1 : i);
    }
  }

  void _changed() {
    // Not before the saved ones are read: that would overwrite them.
    if (_loaded) save();
    for (final l in [..._listeners]) {
      l();
    }
  }

  /// Writes them to [store] (each change does).
  Future<void> save() => store?.save(_all) ?? Future.value();
}

/// The notices' file.
class HomeNoticeStore {
  HomeNoticeStore(this.path);
  final String path;
  Future<void> _writing = Future.value();

  Future<List<HomeNotice>> load() async {
    try {
      final value = jsonDecode(await File(path).readAsString());
      if (value is! Map || value['version'] != 1 || value['notices'] is! List) {
        return const [];
      }
      return [
        for (final item in value['notices'] as List) ?HomeNotice.fromJson(item),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> save(List<HomeNotice> notices) {
    final payload = jsonEncode({
      'version': 1,
      'notices': [for (final n in notices) n.toJson()],
    });
    _writing = _writing.then((_) async {
      try {
        final file = File(path);
        await file.parent.create(recursive: true);
        final temp = File('$path.tmp');
        await temp.writeAsString(payload, flush: true);
        await temp.rename(path);
      } catch (_) {}
    });
    return _writing;
  }
}
