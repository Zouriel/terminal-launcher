import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/core.dart';

/// Replays recorded Claude Code sessions (61x53) and compares the screen and
/// the scrollback with what xterm.js 5 shows for the same bytes.
void main() {
  for (final name in ['claude_code_fullscreen', 'claude_code_main_screen']) {
    // Whole recording at once, and in small pieces that cut sequences apart.
    for (final chunk in [null, 7]) {
      test('$name matches xterm.js${chunk == null ? '' : ' in pieces'}', () {
        final bytes = File(
          'test/xterm/fixtures/$name.json.gz',
        ).readAsBytesSync();
        final recording =
            jsonDecode(utf8.decode(gzip.decode(bytes))) as Map<String, dynamic>;
        final replies = StringBuffer();
        final terminal = Terminal(maxLines: 10000);
        terminal.resize(recording['cols'] as int, recording['rows'] as int);
        terminal.onOutput = replies.write;

        var checks = 0;
        for (final step in recording['steps'] as List) {
          if (step['out'] case final String out) {
            if (chunk == null) {
              terminal.write(out);
            } else {
              final runes = out.runes.toList();
              for (var i = 0; i < runes.length; i += chunk) {
                terminal.write(
                  String.fromCharCodes(runes.skip(i).take(chunk)),
                );
              }
            }
          } else if (step['resize'] case final List size) {
            terminal.resize(size[0] as int, size[1] as int);
          } else {
            final buffer = terminal.buffer;
            final where = '$name, check ${++checks}';
            expect(
              [
                for (var i = 0; i < buffer.lines.length; i++)
                  buffer.lines[i].getText().trimRight(),
              ],
              step['screen'],
              reason: where,
            );
            expect([buffer.cursorX, buffer.cursorY], step['cursor'],
                reason: where);
            expect(terminal.isUsingAltBuffer, step['alt'], reason: where);
          }
        }
        expect(checks, greaterThan(1));
        expect(replies.toString(), recording['replies']);
      });
    }
  }
}
