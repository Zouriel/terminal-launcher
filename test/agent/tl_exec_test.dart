import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// tl-exec runs on the host's bash here (it is plain bash in Arch too).
const _overlay = 'android/app/src/main/assets/rootfs-overlay';

Future<ProcessResult> _tlExec(String home) => Process.run(
  'bash',
  ['$_overlay/usr/local/libexec/tl-exec', 'true'],
  environment: {
    'HOME': home,
    'PATH': Platform.environment['PATH']!,
    // The shipped lessons, from the repo instead of /usr/share in Arch.
    'TL_LESSONS': '$_overlay/usr/share/terminal-launcher/lessons',
  },
  includeParentEnvironment: false,
);

void main() {
  late Directory home;
  setUp(() => home = Directory.systemTemp.createTempSync('tl-home'));
  tearDown(() => home.deleteSync(recursive: true));

  test(
    'installs launcher-owned rules and an empty durable-memory file',
    () async {
      final r = await _tlExec(home.path);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(r.stderr, '');
      final link = Link('${home.path}/AGENTS.md');
      expect(link.existsSync(), isTrue);
      expect(link.targetSync(), '/usr/share/terminal-launcher/AGENTS.md');
      expect(
        Link('${home.path}/.gemini/GEMINI.md').targetSync(),
        '/usr/share/terminal-launcher/rules.md',
      );
      expect(
        Link('${home.path}/.gemini/AGENTS.md').targetSync(),
        '${home.path}/memory/about-me.md',
      );
      expect(
        Link('${home.path}/.claude/CLAUDE.md').targetSync(),
        '/usr/share/terminal-launcher/CLAUDE.md',
      );
      expect(
        Link('${home.path}/.codex/AGENTS.md').targetSync(),
        '/usr/share/terminal-launcher/rules.md',
      );
      expect(
        File('${home.path}/memory/about-me.md').readAsStringSync(),
        contains('## Preferences'),
      );
      // Run again: still the one link, no error.
      expect((await _tlExec(home.path)).stderr, '');
      expect(link.targetSync(), '/usr/share/terminal-launcher/AGENTS.md');
    },
  );

  test('the user\'s own rules and memory are left alone', () async {
    final own = File('${home.path}/AGENTS.md')..writeAsStringSync('my rules');
    final gemini = Directory('${home.path}/.gemini')..createSync();
    final ownGemini = File('${gemini.path}/GEMINI.md')
      ..writeAsStringSync('my gemini rules');
    final memory = Directory('${home.path}/memory')..createSync();
    final ownMemory = File('${memory.path}/about-me.md')
      ..writeAsStringSync('my memory');
    final r = await _tlExec(home.path);
    expect(r.exitCode, 0);
    expect(FileSystemEntity.isLinkSync(own.path), isFalse);
    expect(own.readAsStringSync(), 'my rules');
    expect(ownGemini.readAsStringSync(), 'my gemini rules');
    expect(ownMemory.readAsStringSync(), 'my memory');
  });

  test('rules contain fast phone, memory, and safety policy; both launch paths install them', () {
    final note = File('$_overlay/usr/share/terminal-launcher/AGENTS.md')
        .readAsStringSync();
    final rules = File('$_overlay/usr/share/terminal-launcher/rules.md')
        .readAsStringSync();
    expect(note, contains('/usr/share/terminal-launcher/rules.md'));
    expect(rules, contains('phone screen tap-text'));
    expect(rules, contains('Acting on requests'));
    expect(rules, contains('irreversible outward action'));
    expect(rules, contains('A reply ending in ? is not a question signal'));
    expect(rules, contains('phone permission request <name>'));
    expect(rules, contains('about-me.md'));
    expect(rules.length, lessThan(7 * 1024));
    expect(
      File('$_overlay/usr/share/terminal-launcher/CLAUDE.md')
          .readAsStringSync(),
      contains('@~/memory/about-me.md'),
    );
    expect(
      File('$_overlay/usr/share/terminal-launcher/skills/phone/SKILL.md')
          .existsSync(),
      isTrue,
    );
    final login = File('$_overlay/usr/local/libexec/tl-login')
        .readAsStringSync();
    final exec = File('$_overlay/usr/local/libexec/tl-exec').readAsStringSync();
    for (final line in [
      'launcher_link /usr/share/terminal-launcher/rules.md "\$HOME/.gemini/GEMINI.md"',
      'launcher_link "\$HOME/memory/about-me.md" "\$HOME/.gemini/AGENTS.md"',
      'launcher_link /usr/share/terminal-launcher/CLAUDE.md "\$HOME/.claude/CLAUDE.md"',
      'launcher_link /usr/share/terminal-launcher/rules.md "\$HOME/.codex/AGENTS.md"',
    ]) {
      expect(login, contains(line));
      expect(exec, contains(line));
    }
  });

  test('phone lessons add missing shipped files without overwriting or restoring deleted ones', () async {
    expect((await _tlExec(home.path)).stderr, '');
    final snap = File('${home.path}/phone-lessons/snapchat.md');
    expect(snap.readAsStringSync(), contains('DRAG TO CHANGE FONT SIZE'));
    // The agents' own lessons are theirs: a later start copies nothing over them.
    snap.writeAsStringSync('# Snapchat\nlearned by an agent');
    File('${home.path}/phone-lessons/whatsapp.md')
        .writeAsStringSync('# WhatsApp');
    expect((await _tlExec(home.path)).stderr, '');
    expect(snap.readAsStringSync(), '# Snapchat\nlearned by an agent');
    // A deleted seed stays deleted. Removing a name from the marker simulates a
    // lesson newly shipped by a later launcher version.
    snap.deleteSync();
    File('${home.path}/phone-lessons/chrome.md').deleteSync();
    final marker = File('${home.path}/phone-lessons/.terminal-launcher-seeded');
    marker.writeAsStringSync(
      marker.readAsLinesSync().where((name) => name != 'chrome.md').join('\n'),
    );
    await _tlExec(home.path);
    expect(snap.existsSync(), isFalse);
    expect(File('${home.path}/phone-lessons/chrome.md').existsSync(), isTrue);
  });

  test('the skill and the note tell agents to read lessons first and write them after', () {
    final skill = File(
      '$_overlay/usr/share/terminal-launcher/skills/phone/SKILL.md',
    ).readAsStringSync();
    expect(skill, contains('## Lessons: read first, write after'));
    expect(skill, contains('~/phone-lessons/'));
    expect(
      File('$_overlay/usr/share/terminal-launcher/rules.md').readAsStringSync(),
      contains('~/phone-lessons/'),
    );
    final seed =
        'for lesson in "\${TL_LESSONS:-/usr/share/terminal-launcher/lessons}"/*.md; do';
    expect(
      File('$_overlay/usr/local/libexec/tl-exec').readAsStringSync(),
      contains(seed),
    );
    expect(
      File('$_overlay/usr/local/libexec/tl-login').readAsStringSync(),
      contains(seed),
    );
  });

  test('shipped lessons fit any phone: no screen coordinates, no one\'s phone named', () {
    for (final f in Directory(
      '$_overlay/usr/share/terminal-launcher/lessons',
    ).listSync().whereType<File>()) {
      final text = f.readAsStringSync();
      expect(
        RegExp(r'\b\d{2,4} ?, ?\d{3,4}\b').hasMatch(text),
        isFalse,
        reason: '${f.path} has coordinates',
      );
      expect(
        text.toLowerCase(),
        isNot(contains("owner's phone")),
        reason: f.path,
      );
    }
  });
}
