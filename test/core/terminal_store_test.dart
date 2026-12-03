import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/terminal_store.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('tl-store'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('saves and loads tabs', () async {
    final store = TerminalStore('${dir.path}/sub/terminal_sessions.json');
    expect(await store.load(), isEmpty);
    await store.save(const [
      SavedTerminal(cwd: '/data/data/x/files/home/project', scrollback: 'a\nb'),
      SavedTerminal(cwd: null, scrollback: ''),
    ]);
    final again = await TerminalStore(store.path).load();
    expect(again, hasLength(2));
    expect(again[0].cwd, '/data/data/x/files/home/project');
    expect(again[0].scrollback, 'a\nb');
    expect(again[1].cwd, isNull);
    // Written through a temp file that is renamed away.
    expect(File('${store.path}.tmp').existsSync(), isFalse);
  });

  test('a broken or foreign file loads as no tabs', () async {
    final path = '${dir.path}/terminal_sessions.json';
    for (final text in ['{not json', '[]', '{"version":2,"tabs":[]}', '{"version":1,"tabs":"x"}']) {
      File(path).writeAsStringSync(text);
      expect(await TerminalStore(path).load(), isEmpty, reason: text);
    }
    File(path).writeAsStringSync('{"version":1,"tabs":[{"cwd":5,"scrollback":"ok"},"junk"]}');
    final tabs = await TerminalStore(path).load();
    expect(tabs, hasLength(1));
    expect(tabs.single.cwd, isNull);
    expect(tabs.single.scrollback, 'ok');
  });

  test('saves in order: the last save wins', () async {
    final store = TerminalStore('${dir.path}/terminal_sessions.json');
    final writes = <Future<void>>[
      for (var i = 0; i < 20; i++) store.save([SavedTerminal(cwd: '/$i', scrollback: '')]),
    ];
    await Future.wait(writes);
    expect((await store.load()).single.cwd, '/19');
  });

  test('scrollback: no trailing blanks, no live prompt line, capped', () {
    expect(TerminalStore.trimScrollback('ls   \nfile.txt  \n~ \$ \n\n\n'), 'ls\nfile.txt');
    expect(TerminalStore.trimScrollback(''), '');
    final many = [for (var i = 0; i < 5000; i++) 'line $i'].join('\n');
    final kept = TerminalStore.trimScrollback('$many\nprompt');
    final lines = kept.split('\n');
    expect(lines, hasLength(TerminalStore.maxLines));
    expect(lines.last, 'line 4999');
    final wide = List.filled(10, 'x' * 100000).join('\n');
    expect(TerminalStore.trimScrollback('$wide\nprompt').length, lessThanOrEqualTo(TerminalStore.maxChars));
  });
}
