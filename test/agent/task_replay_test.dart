import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/task_replay.dart';

void main() {
  late Directory dir;
  late List<List<String>> calls;
  late Map<String, TaskReplayCommandResult> replies;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('task_replay_test_');
    calls = [];
    replies = {};
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<TaskReplayResult> run(String source) async {
    final file = File('${dir.path}/task.replay.json')
      ..writeAsStringSync(source);
    return TaskReplayRunner(
      exec: (argv) async {
        calls.add(argv);
        return replies[argv.join('\u0000')] ??
            const TaskReplayCommandResult(0, '', '');
      },
    ).run(file.path);
  }

  const screen =
      '{"package":"com.example","nodes":[{"text":"Welcome"},{"description":"Continue now"}]}';

  test('runs commands and validates package and node text', () async {
    replies['phone\u0000--json\u0000screen'] = const TaskReplayCommandResult(
      0,
      screen,
      '',
    );
    final result = await run(
      '[{"cmd":"phone screen tap 1 2","wait_ms":0,"expect":{"package":"com.example","texts_any":["Continue"]}}]',
    );
    expect(result.status, TaskReplayStatus.complete);
    expect(calls, [
      ['bash', '-lc', 'phone screen tap 1 2'],
      ['phone', '--json', 'screen'],
    ]);
  });

  test('reports an expectation mismatch with what was seen', () async {
    replies['phone\u0000--json\u0000screen'] = const TaskReplayCommandResult(
      0,
      screen,
      '',
    );
    final result = await run(
      '[{"cmd":"phone screen tap 1 2","expect":{"texts_any":["Missing"]}}]',
    );
    expect(result.status, TaskReplayStatus.failed);
    expect(result.step, 1);
    expect(result.seen, screen);
  });

  test('stops on a failed command', () async {
    replies['bash\u0000-lc\u0000phone screen tap 1 2'] =
        const TaskReplayCommandResult(1, '', 'no screen');
    final result = await run('[{"cmd":"phone screen tap 1 2"}]');
    expect(result.status, TaskReplayStatus.failed);
    expect(result.summary, contains('command failed: no screen'));
    expect(calls, hasLength(1));
  });

  test('hands password steps to the agent without running them', () async {
    final result = await run(
      '[{"password":true,"cmd":"<password: ask the user>","wait_ms":0,"expect":{}}]',
    );
    expect(result.status, TaskReplayStatus.needsAgent);
    expect(result.step, 1);
    expect(calls, isEmpty);
  });

  test('rejects invalid JSON and invalid schema', () async {
    expect((await run('{')).status, TaskReplayStatus.failed);
    expect(
      (await run('[{"cmd":"phone screen tap 1 2","expect":{"other":true}}]'))
          .summary,
      'invalid replay JSON',
    );
  });
}
