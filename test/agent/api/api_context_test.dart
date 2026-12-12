import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/agent/api/api_context.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('api-ctx');
  });

  tearDown(() {
    root.deleteSync(recursive: true);
  });

  File write(String archPath, String text) {
    final f = File('${root.path}$archPath');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text);
    return f;
  }

  test('reads rules, skill, AGENTS.md, about-me.md and small lessons inline', () {
    write(ApiPromptFiles.rules, 'SHIPPED RULES');
    write(ApiPromptFiles.skill, 'PHONE SKILL');
    write(ApiPromptFiles.agentsMd, 'OWNER AGENTS');
    write(ApiPromptFiles.aboutMe, '- 2026-12-10: likes brief replies');
    write('${ApiPromptFiles.lessonsDir}/chat.md', '## send\ntap Send');
    write('${ApiPromptFiles.lessonsDir}/.terminal-launcher-seeded', 'ignore');
    write('${ApiPromptFiles.lessonsDir}/notes.txt', 'ignore');

    final files = ApiPromptFiles('${root.path}/');
    final prompt = files.systemPrompt();
    final parts = apiSystemParts(prompt);
    expect(parts, hasLength(2), reason: 'stable block + user context block');
    expect(parts[0], contains('SHIPPED RULES'));
    expect(parts[0], contains('PHONE SKILL'));
    expect(parts[0], isNot(contains('OWNER AGENTS')));
    expect(parts[0], isNot(contains(askBeforeActingNote)));
    expect(parts[1], startsWith(apiContextHeading));
    expect(parts[1], contains('OWNER AGENTS'));
    expect(parts[1], contains('likes brief replies'));
    expect(parts[1], contains('### ~/phone-lessons/chat.md'));
    expect(parts[1], contains('tap Send'));
    expect(parts[1], isNot(contains('ignore')));
  });

  test('without user files there is only the stable block', () {
    write(ApiPromptFiles.rules, 'RULES');
    write(ApiPromptFiles.skill, 'SKILL');
    final parts = apiSystemParts(ApiPromptFiles(root.path).systemPrompt());
    expect(parts, hasLength(1));
    expect(parts.single, contains('RULES'));
    expect(parts.single, isNot(contains(apiContextHeading)));
  });

  test('large lessons switch to an index with cat instructions', () {
    write('${ApiPromptFiles.lessonsDir}/alpha.md', 'A' * 7000);
    write('${ApiPromptFiles.lessonsDir}/beta.md', 'B' * 7000);
    final ctx = ApiPromptFiles(root.path).userContext();
    expect(ctx, contains('Too many to include'));
    expect(ctx, contains('cat ~/phone-lessons/<app>.md'));
    expect(ctx, contains('- alpha.md'));
    expect(ctx, contains('- beta.md'));
    expect(ctx, isNot(contains('A' * 100)));
  });

  test('resolves Arch symlinks inside rootfs, including intermediate dirs, and clamps escapes', () {
    write('/usr/share/terminal-launcher/AGENTS.md', 'LINKED AGENTS');
    Directory('${root.path}/root').createSync(recursive: true);
    Link('${root.path}/root/AGENTS.md').createSync('/usr/share/terminal-launcher/AGENTS.md');

    write('/var/shared-lessons/app.md', 'LINKED LESSON');
    Link('${root.path}/root/phone-lessons').createSync('/var/shared-lessons');

    write('/etc/fake', 'INSIDE ROOTFS');
    Link('${root.path}/root/escape').createSync('/../../../../etc/fake');

    Link('${root.path}/root/loop-a').createSync('/root/loop-b');
    Link('${root.path}/root/loop-b').createSync('/root/loop-a');

    // A chain longer than 16 hops must be rejected (null), never passed to OS stat/open.
    final outside = File('${root.path}/root/target.txt')..writeAsStringSync('SHOULD NOT READ');
    for (var i = 0; i < 18; i++) {
      final target = i == 0 ? '/root/target.txt' : '/root/hop-${i - 1}';
      Link('${root.path}/root/hop-$i').createSync(target);
    }
    expect(outside.existsSync(), isTrue);

    final files = ApiPromptFiles(root.path);
    expect(files.resolve('/root/AGENTS.md'), '${root.path}/usr/share/terminal-launcher/AGENTS.md');
    expect(files.resolve('/root/phone-lessons/app.md'), '${root.path}/var/shared-lessons/app.md');
    expect(files.resolve('/root/escape'), '${root.path}/etc/fake');
    expect(files.resolve('/root/loop-a'), isNull);
    expect(files.resolve('/root/hop-17'), isNull);
    expect(files.read('/root/hop-17', 1024), isNull);

    final ctx = files.userContext();
    expect(ctx, contains('LINKED AGENTS'));
    expect(ctx, contains('LINKED LESSON'));
  });

  test('signature changes when a symlink is retargeted to a file with identical size and mtime', () {
    final t = DateTime.utc(2026, 12, 10, 12, 0, 0);
    final a = write('/usr/share/a.md', 'SAME_LEN_A')..setLastModifiedSync(t);
    final b = write('/usr/share/b.md', 'SAME_LEN_B')..setLastModifiedSync(t);
    expect(a.lengthSync(), b.lengthSync());
    Directory('${root.path}/root').createSync(recursive: true);
    final link = Link('${root.path}/root/AGENTS.md')..createSync('/usr/share/a.md');

    final files = ApiPromptFiles(root.path);
    final sigA = files.signature();
    link.deleteSync();
    link.createSync('/usr/share/b.md');
    final sigB = files.signature();
    expect(sigB, isNot(sigA));
  });

  test('cuts oversized files with a cat note and strips trailing broken UTF-8', () {
    // 2-byte UTF-8 char 'é' (0xC3 0xA9): odd max byte count cuts in the middle.
    write(ApiPromptFiles.aboutMe, 'é' * 20);
    final text = ApiPromptFiles(root.path).read(ApiPromptFiles.aboutMe, 11, shown: '~/memory/about-me.md');
    expect(text, isNotNull);
    expect(text, isNot(contains('\uFFFD')));
    expect(text, contains('run `cat ~/memory/about-me.md` for the rest'));
  });

  test('whitespace-only lessons do not emit an empty Lessons heading', () {
    write('${ApiPromptFiles.lessonsDir}/blank.md', '   \n\t\n');
    expect(ApiPromptFiles(root.path).userContext(), isEmpty);
  });

  test('signature changes on add, edit (mtime or size) and delete', () {
    final files = ApiPromptFiles(root.path);
    final s0 = files.signature();
    final f = write('${ApiPromptFiles.lessonsDir}/x.md', 'step 1');
    final s1 = files.signature();
    expect(s1, isNot(s0));
    expect(files.signature(), s1);

    // Same size, later mtime.
    f.writeAsStringSync('step 2');
    f.setLastModifiedSync(f.lastModifiedSync().add(const Duration(seconds: 2)));
    final s2 = files.signature();
    expect(s2, isNot(s1));

    // Deleted.
    f.deleteSync();
    expect(files.signature(), s0);
  });
}
