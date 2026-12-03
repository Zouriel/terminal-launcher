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

  test('~/AGENTS.md becomes a link to the launcher\'s note pointing agents at the phone skill', () async {
    final r = await _tlExec(home.path);
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(r.stderr, '');
    final link = Link('${home.path}/AGENTS.md');
    expect(link.existsSync(), isTrue);
    expect(link.targetSync(), '/usr/share/terminal-launcher/AGENTS.md');
    // Run again: still the one link, no error.
    expect((await _tlExec(home.path)).stderr, '');
    expect(link.targetSync(), '/usr/share/terminal-launcher/AGENTS.md');
  });

  test('the user\'s own AGENTS.md is left alone', () async {
    final own = File('${home.path}/AGENTS.md')..writeAsStringSync('my rules');
    final r = await _tlExec(home.path);
    expect(r.exitCode, 0);
    expect(FileSystemEntity.isLinkSync(own.path), isFalse);
    expect(own.readAsStringSync(), 'my rules');
  });

  test('the note points at the phone skill, and tabs link it the same way', () {
    final note = File('$_overlay/usr/share/terminal-launcher/AGENTS.md').readAsStringSync();
    expect(note, contains('/usr/share/terminal-launcher/skills/phone/SKILL.md'));
    expect(note, contains('phone help'));
    expect(File('$_overlay/usr/share/terminal-launcher/skills/phone/SKILL.md').existsSync(), isTrue);
    final line = 'ln -s /usr/share/terminal-launcher/AGENTS.md "\$HOME/AGENTS.md"';
    expect(File('$_overlay/usr/local/libexec/tl-exec').readAsStringSync(), contains(line));
    expect(File('$_overlay/usr/local/libexec/tl-login').readAsStringSync(), contains(line));
  });

  test('~/phone-lessons starts with the shipped lessons, once', () async {
    expect((await _tlExec(home.path)).stderr, '');
    final snap = File('${home.path}/phone-lessons/snapchat.md');
    expect(snap.readAsStringSync(), contains('DRAG TO CHANGE FONT SIZE'));
    // The agents' own lessons are theirs: a later start copies nothing over them.
    snap.writeAsStringSync('# Snapchat\nlearned by an agent');
    File('${home.path}/phone-lessons/whatsapp.md').writeAsStringSync('# WhatsApp');
    expect((await _tlExec(home.path)).stderr, '');
    expect(snap.readAsStringSync(), '# Snapchat\nlearned by an agent');
    // A deleted seed stays deleted.
    snap.deleteSync();
    await _tlExec(home.path);
    expect(snap.existsSync(), isFalse);
  });

  test('the skill and the note tell agents to read lessons first and write them after', () {
    final skill = File('$_overlay/usr/share/terminal-launcher/skills/phone/SKILL.md').readAsStringSync();
    expect(skill, contains('## Lessons: read first, write after'));
    expect(skill, contains('~/phone-lessons/'));
    expect(File('$_overlay/usr/share/terminal-launcher/AGENTS.md').readAsStringSync(), contains('~/phone-lessons/'));
    final seed = 'cp "\${TL_LESSONS:-/usr/share/terminal-launcher/lessons}"/*.md "\$HOME/phone-lessons/"';
    expect(File('$_overlay/usr/local/libexec/tl-exec').readAsStringSync(), contains(seed));
    expect(File('$_overlay/usr/local/libexec/tl-login').readAsStringSync(), contains(seed));
  });

  test('shipped lessons fit any phone: no screen coordinates, no one\'s phone named', () {
    for (final f in Directory('$_overlay/usr/share/terminal-launcher/lessons').listSync().whereType<File>()) {
      final text = f.readAsStringSync();
      expect(RegExp(r'\b\d{2,4} ?, ?\d{3,4}\b').hasMatch(text), isFalse, reason: '${f.path} has coordinates');
      expect(text.toLowerCase(), isNot(contains("owner's phone")), reason: f.path);
    }
  });
}
