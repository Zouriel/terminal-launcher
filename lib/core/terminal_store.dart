import 'dart:convert';
import 'dart:io';

/// One terminal tab as saved: the folder its shell was in and the end of its
/// output (plain text). Running programs can't be saved; the tab comes back
/// with a fresh shell in that folder under its old output.
class SavedTerminal {
  const SavedTerminal({required this.cwd, required this.scrollback});

  final String? cwd;
  final String scrollback;

  Map<String, Object?> toJson() => {'cwd': cwd, 'scrollback': scrollback};

  static SavedTerminal? fromJson(Object? json) {
    if (json is! Map) return null;
    final cwd = json['cwd'];
    final scrollback = json['scrollback'];
    return SavedTerminal(
      cwd: cwd is String && cwd.isNotEmpty ? cwd : null,
      scrollback: scrollback is String ? scrollback : '',
    );
  }
}

/// The open tabs, kept in one JSON file so they come back after the app is
/// killed or the phone restarts.
class TerminalStore {
  TerminalStore(this.path);

  /// Lines of output kept per tab (and a character cap, for very long lines).
  static const maxLines = 2000;
  static const maxChars = 400000;

  final String path;
  Future<void> _writing = Future.value();

  /// The saved tabs; empty when there is no file or it can't be read.
  Future<List<SavedTerminal>> load() async {
    try {
      final file = File(path);
      if (!await file.exists()) return const [];
      final json = jsonDecode(await file.readAsString());
      if (json is! Map || json['version'] != 1 || json['tabs'] is! List) return const [];
      return [
        for (final t in json['tabs'] as List) ?SavedTerminal.fromJson(t),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Writes all tabs at once (a temp file renamed over the old one, so a kill
  /// mid-write leaves the previous save). Saves run one after another.
  Future<void> save(List<SavedTerminal> tabs) {
    final json = jsonEncode({
      'version': 1,
      'tabs': [for (final t in tabs) t.toJson()],
    });
    _writing = _writing.then((_) async {
      try {
        final tmp = File('$path.tmp');
        await tmp.parent.create(recursive: true);
        await tmp.writeAsString(json, flush: true);
        await tmp.rename(path);
      } catch (_) {}
    });
    return _writing;
  }

  /// The end of a terminal's text: trailing spaces and blank lines dropped,
  /// the live prompt line (the last one) left out, then capped.
  static String trimScrollback(String text) {
    final lines = text.split('\n').map((l) => l.trimRight()).toList();
    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    if (lines.isNotEmpty) lines.removeLast();
    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    var kept = lines.length > maxLines ? lines.sublist(lines.length - maxLines) : lines;
    var out = kept.join('\n');
    if (out.length > maxChars) {
      out = out.substring(out.length - maxChars);
      final cut = out.indexOf('\n');
      if (cut >= 0) out = out.substring(cut + 1);
    }
    return out;
  }
}
