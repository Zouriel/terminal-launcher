import 'dart:convert';
import 'dart:io';

import 'api_agent.dart' show apiAgentSystemPrompt, apiContextHeading;

/// The files the CLI agents read themselves in the Linux userland, read for the
/// API agent's system prompt. Paths are Arch paths; the agents run as root, so
/// `~` is `/root` (the same home as AgentCli's sessions), which on Android is
/// `<rootfs>/root`. Links in there point inside Arch (`~/AGENTS.md` is a link
/// to `/usr/share/terminal-launcher/AGENTS.md`), so they are followed against
/// the rootfs, never against Android's own `/`.
class ApiPromptFiles {
  ApiPromptFiles(String rootfs)
      : rootfs = rootfs.endsWith('/') ? rootfs.substring(0, rootfs.length - 1) : rootfs;

  /// The Arch root folder on the phone (its `/`).
  final String rootfs;

  static const home = '/root';
  static const rules = '/usr/share/terminal-launcher/rules.md';
  static const skill = '/usr/share/terminal-launcher/skills/phone/SKILL.md';
  static const agentsMd = '$home/AGENTS.md';
  static const aboutMe = '$home/memory/about-me.md';
  static const lessonsDir = '$home/phone-lessons';
  static const tasksDir = '$home/tasks';

  /// Lessons are inlined while all of them together are at most this (bytes);
  /// else the prompt lists their names and the agent reads the one it needs.
  static const inlineLessons = 12 * 1024;

  /// The most read of one file (bytes); the rest is cut with a note.
  static const maxRules = 24 * 1024;
  static const maxSkill = 32 * 1024;
  static const maxAgentsMd = 16 * 1024;
  static const maxAboutMe = 12 * 1024;

  /// Lessons listed in the index at most.
  static const maxIndexed = 200;

  static const _maxSymlinkHops = 16;

  /// [archPath] on Android, symlinks followed inside [rootfs] (including
  /// intermediate directories, clamped at [rootfs] so `..` never escapes).
  /// Returns null if a symlink loop/chain exceeds [_maxSymlinkHops] or a
  /// symlink target cannot be read, so callers never fall through to host OS
  /// symlink resolution.
  String? resolve(String archPath) {
    final queue = _normalize(archPath).split('/').where((p) => p.isNotEmpty).toList();
    final resolved = <String>[];
    var hops = 0;
    while (queue.isNotEmpty) {
      final part = queue.removeAt(0);
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (resolved.isNotEmpty) resolved.removeLast();
        continue;
      }
      resolved.add(part);
      final host = '$rootfs/${resolved.join('/')}';
      if (FileSystemEntity.typeSync(host, followLinks: false) == FileSystemEntityType.link) {
        if (hops >= _maxSymlinkHops) return null;
        final String target;
        try {
          target = Link(host).targetSync();
        } catch (_) {
          return null;
        }
        hops++;
        if (target.startsWith('/')) {
          resolved.clear();
        } else {
          resolved.removeLast();
        }
        queue.insertAll(0, target.split('/').where((p) => p.isNotEmpty));
      }
    }
    return resolved.isEmpty ? rootfs : '$rootfs/${resolved.join('/')}';
  }

  static String _normalize(String path) {
    final out = <String>[];
    for (final part in path.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (out.isNotEmpty) out.removeLast();
      } else {
        out.add(part);
      }
    }
    return '/${out.join('/')}';
  }

  FileStat? _statResolved(String hostPath) {
    try {
      final s = File(hostPath).statSync();
      return s.type == FileSystemEntityType.file ? s : null;
    } catch (_) {
      return null;
    }
  }

  FileStat? _stat(String archPath) {
    final host = resolve(archPath);
    return host == null ? null : _statResolved(host);
  }

  /// The lesson files (`*.md` in ~/phone-lessons), by name.
  List<String> lessonNames() => _markdownNames(lessonsDir);

  /// The saved named-task files (`*.md` in ~/tasks), by name.
  List<String> taskNames() => _markdownNames(tasksDir);

  List<String> _markdownNames(String archDir) {
    final host = resolve(archDir);
    if (host == null) return const [];
    try {
      final dir = Directory(host);
      final names = [
        for (final e in dir.listSync(followLinks: false))
          if (e.path.endsWith('.md')) e.path.substring(e.path.lastIndexOf('/') + 1),
      ]..removeWhere((n) => n.startsWith('.'));
      return names..sort();
    } catch (_) {
      return const [];
    }
  }

  /// Path, resolved target, modification time and size of every file the prompt
  /// is built from: when any of them changes, the prompt is built again. Only
  /// stats and readlink, no file reads.
  String signature() {
    final b = StringBuffer();
    for (final p in [
      rules,
      skill,
      agentsMd,
      aboutMe,
      for (final n in lessonNames()) '$lessonsDir/$n',
      for (final n in taskNames()) '$tasksDir/$n',
    ]) {
      final host = resolve(p);
      final s = host == null ? null : _statResolved(host);
      b.write(s == null ? '$p:-;' : '$p->$host:${s.modified.microsecondsSinceEpoch}:${s.size};');
    }
    return b.toString();
  }

  /// [archPath]'s text, at most [max] bytes (then a note says where the rest
  /// is); null when it is missing, not a file or empty.
  String? read(String archPath, int max, {String? shown}) {
    final host = resolve(archPath);
    if (host == null) return null;
    final s = _statResolved(host);
    if (s == null || s.size == 0) return null;
    try {
      final f = File(host).openSync();
      try {
        final bytes = f.readSync(max);
        var text = utf8.decode(bytes, allowMalformed: true).trimRight();
        if (s.size > max) {
          // A cut multibyte character decodes to U+FFFD at the end: drop it.
          text = text.replaceFirst(RegExp(r'\uFFFD+$'), '').trimRight();
          text += '\n[cut here: the file is ${(s.size / 1024).ceil()} KB; '
              'run `cat ${shown ?? archPath}` for the rest]';
        }
        return text.trim().isEmpty ? null : text;
      } finally {
        f.closeSync();
      }
    } catch (_) {
      return null;
    }
  }

  /// The user's files as the second system block (empty when there are none).
  String userContext() {
    String show(String p) => p.startsWith('$home/') ? '~${p.substring(home.length)}' : p;
    final parts = <String>[];
    final agents = read(agentsMd, maxAgentsMd, shown: show(agentsMd));
    if (agents != null) parts.add('## ${show(agentsMd)} (your instructions from the owner)\n$agents');
    final about = read(aboutMe, maxAboutMe, shown: show(aboutMe));
    if (about != null) parts.add('## ${show(aboutMe)} (the owner\'s memory)\n$about');
    final names = lessonNames();
    final sizes = {for (final n in names) n: _stat('$lessonsDir/$n')?.size ?? 0}..removeWhere((_, size) => size == 0);
    if (sizes.isNotEmpty) {
      final total = sizes.values.fold<int>(0, (a, b) => a + b);
      final dir = show(lessonsDir);
      if (total <= inlineLessons) {
        final inlined = [
          for (final n in sizes.keys)
            if (read('$lessonsDir/$n', inlineLessons, shown: '$dir/$n') case final t?) '### $dir/$n\n$t',
        ];
        if (inlined.isNotEmpty) {
          parts.add([
            '## Lessons ($dir: one file per app, the steps that worked)',
            'Follow the app\'s lesson below for an app task; after it, update that file.',
            ...inlined,
          ].join('\n'));
        }
      } else {
        final listed = sizes.keys.take(maxIndexed).toList();
        parts.add([
          '## Lessons ($dir: one file per app, the steps that worked)',
          'Too many to include. Before an app task, run `cat $dir/<app>.md` for that app and follow it; '
              'after it, update that file. The lessons:',
          for (final n in listed) '- $n (${(sizes[n]! / 1024).toStringAsFixed(1)} KB)',
          if (sizes.length > listed.length) '- ... and ${sizes.length - listed.length} more (ls $dir)',
        ].join('\n'));
      }
    }
    final tNames = taskNames();
    final tSizes = {for (final n in tNames) n: _stat('$tasksDir/$n')?.size ?? 0}..removeWhere((_, size) => size == 0);
    if (tSizes.isNotEmpty) {
      final dir = show(tasksDir);
      final listed = tSizes.keys.take(maxIndexed).toList();
      parts.add([
        '## Named tasks ($dir: user-recorded step-by-step tasks)',
        'Read a task file with `cat $dir/<slug>.md` when relevant:',
        for (final n in listed) '- $n (${(tSizes[n]! / 1024).toStringAsFixed(1)} KB)',
      ].join('\n'));
    }
    return parts.join('\n\n');
  }

  /// The whole system prompt: the stable block (instructions, rules.md, the
  /// phone skill), then [apiContextHeading] and the user's files.
  String systemPrompt({bool askBeforeActing = false}) => apiAgentSystemPrompt(
        rules: read(rules, maxRules) ?? '',
        skill: read(skill, maxSkill) ?? '',
        askBeforeActing: askBeforeActing,
        context: userContext(),
      );
}
