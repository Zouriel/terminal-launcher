import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/named_task.dart';

void main() {
  test('replay schema parses commands and rejects malformed steps', () {
    final replay = parseTaskReplay(
      '[{"cmd":"phone screen tap 1 2","wait_ms":10,"expect":{"texts_any":["Done"]}}]',
    );
    expect(replay, hasLength(1));
    expect(replay!.single.expect['texts_any'], ['Done']);
    expect(parseTaskReplay('[{"cmd":"rm -rf /"}]'), isNull);
  });

  test('named-task prompt aborts rather than asking on any mismatch', () {
    const task = NamedTaskFile(
      slug: 'pay-rent',
      name: 'Pay rent',
      steps: '1. Open Bank.',
    );
    final prompt = buildNamedTaskPrompt(task: task, scheduled: true);
    expect(prompt, contains('STRICT MODE'));
    expect(prompt, contains('ABORT immediately'));
    expect(prompt, contains('phone screenshot'));
    expect(prompt, contains('phone screen key home'));
    expect(prompt, contains('phone screen key lock'));
    expect(
      prompt,
      contains('phone notify "Task Pay rent aborted" "step N: short reason"'),
    );
    expect(prompt, contains('<password: ask the user>'));
    expect(prompt, contains('phone ask --auth'));
    expect(prompt, isNot(contains('retry once')));
    expect(prompt, isNot(contains('ask via `phone ask`')));
  });

  test('free scheduled-task prompt uses the same strict abort rules', () {
    final prompt = buildScheduledPrompt(
      title: 'Morning',
      prompt: 'Open weather.',
    );
    expect(prompt, contains('STRICT MODE'));
    expect(prompt, contains('phone notify "Task Morning aborted"'));
    expect(prompt, isNot(contains('If anything ambiguous comes up')));
  });

  test('sampled gesture paths round-trip in raw events', () {
    const event = RecordedTaskEvent(
      type: 'touch_swipe',
      paths: [
        [RecordedTouchPoint(1, 2, 0), RecordedTouchPoint(3, 4, 25)],
      ],
    );
    final decoded = RecordedTaskEvent.fromJson(event.toJson());
    expect(decoded?.paths.single.last.tMs, 25);
  });

  test('formatter preserves literal values and redacts passwords', () {
    final task = TaskEventFormatter.format(
      slug: 'pay-rent',
      name: 'Pay rent',
      events: const [
        RecordedTaskEvent(type: 'app', appLabel: 'Bank', package: 'bank.app'),
        RecordedTaskEvent(type: 'type', text: '500', hint: 'Amount'),
        RecordedTaskEvent(type: 'type', text: 'Ava', hint: 'Recipient'),
        RecordedTaskEvent(
          type: 'type',
          text: passwordPlaceholder,
          hint: 'Password',
          isPassword: true,
        ),
      ],
    );
    expect(task.steps, contains('Type "500"'));
    expect(task.steps, contains('Type "Ava"'));
    expect(task.steps, contains(passwordPlaceholder));
    expect(task.steps, isNot(contains('{amount}')));
  });

  test(
    'old markdown variables read as literals and are dropped on save',
    () async {
      final task = NamedTaskFile.parseMarkdown('''# Pay rent

## Variables
- `{amount}` (recorded: 500)

## Steps
1. Type {amount} (recorded: 500) into field "00.00".
''', slug: 'pay-rent');
      expect(task.steps, '1. Type 500 into field "00.00".');
      expect(task.toMarkdown(), isNot(contains('## Variables')));
      final dir = await Directory.systemTemp.createTemp('named_task_test_');
      addTearDown(() => dir.delete(recursive: true));
      final store = TaskStore(dir.path);
      await store.save(task);
      expect(
        await File(store.taskFilePath(task.slug)).readAsString(),
        isNot(contains('Variables')),
      );
    },
  );

  test('old settings JSON variables parse but are not retained', () {
    final task = NamedTaskSummary.fromJson({
      'slug': 'pay-rent',
      'name': 'Pay rent',
      'variables': [
        {'name': 'amount', 'default': '500'},
      ],
    });
    expect(task?.toJson().containsKey('variables'), isFalse);
  });

  test('formatter drops leading overview noise', () {
    final task = TaskEventFormatter.format(
      slug: 'open-bank',
      name: 'Open bank',
      events: const [
        RecordedTaskEvent(
          type: 'screen',
          package: 'com.android.systemui',
          texts: ['Recent apps'],
        ),
        RecordedTaskEvent(type: 'click', package: 'launcher', text: 'taskView'),
        RecordedTaskEvent(type: 'app', package: 'bank.app', appLabel: 'Bank'),
      ],
    );
    expect(task.steps, isNot(contains('Recent apps')));
    expect(task.steps, isNot(contains('taskView')));
    expect(task.steps, contains('Launch "Bank"'));
  });

  test('formatter keeps actions but omits dynamic screen verification', () {
    final task = TaskEventFormatter.format(
      slug: 'message-ava',
      name: 'Message Ava',
      events: const [
        RecordedTaskEvent(
          type: 'screen',
          title: 'Messages',
          texts: ['Ava: typing…', '3 new', '12:42'],
        ),
        RecordedTaskEvent(type: 'click', text: 'Ava'),
        RecordedTaskEvent(type: 'type', text: 'On my way', hint: 'Message'),
      ],
    );
    expect(task.steps, isNot(contains('Verify screen')));
    expect(task.steps, isNot(contains('typing')));
    expect(task.steps, contains('Tap "Ava"'));
    expect(task.steps, contains('Type "On my way"'));
  });

  test('formatter writes raw touch gestures as executable screen commands', () {
    final task = TaskEventFormatter.format(
      slug: 'decorate',
      name: 'Decorate',
      events: const [
        RecordedTaskEvent(type: 'touch_tap', x: 100, y: 200, text: 'Stickers'),
        RecordedTaskEvent(
          type: 'touch_swipe',
          x: 10,
          y: 20,
          x2: 300,
          y2: 400,
          waitMs: 350,
        ),
        RecordedTaskEvent(
          type: 'touch_pinch',
          x: 200,
          y: 300,
          startSpan: 80,
          endSpan: 240,
          waitMs: 500,
          shot: '~/tasks/decorate/step-3.jpg',
        ),
      ],
    );
    expect(task.steps, contains('phone screen tap 100 200'));
    expect(task.steps, contains('phone screen swipe 10 20 300 400 350'));
    expect(task.steps, contains('Pinch to zoom in'));
    expect(task.steps, contains('phone screen pinch 200 300 80 240 500'));
    expect(task.steps, contains('inspect screenshot'));
  });

  test('touch JSON coordinates and screenshot round-trip', () {
    const event = RecordedTaskEvent(
      type: 'touch_tap',
      x: 12,
      y: 34,
      shot: '~/tasks/x/step-1.jpg',
    );
    final decoded = RecordedTaskEvent.fromJson(event.toJson());
    expect(decoded?.x, 12);
    expect(decoded?.y, 34);
    expect(decoded?.shot, event.shot);
  });

  test('change screenshots stay out of the deterministic steps', () {
    const events = [
      RecordedTaskEvent(type: 'meta', touchObserved: false),
      RecordedTaskEvent(
        type: 'change',
        atMs: 1200,
        texts: ['Sticker tray'],
        shot: '~/tasks/decorate/step-2.jpg',
      ),
      RecordedTaskEvent(type: 'touch_tap', atMs: 1300, x: 980, y: 410),
    ];
    final task = TaskEventFormatter.format(
      slug: 'decorate',
      name: 'Decorate',
      events: events,
    );
    expect(task.steps, isNot(contains('Sticker tray')));
    expect(task.steps, contains('phone screen tap 980 410'));
    expect(
      RecordedTaskEvent.fromJson(events.first.toJson())?.touchObserved,
      isFalse,
    );
  });

  test('refinement prompt names absolute screenshot paths and validation keeps them', () {
    const events = [
      RecordedTaskEvent(
        type: 'touch_tap',
        x: 980,
        y: 410,
        shot: '~/tasks/decorate/step-2.jpg',
      ),
      RecordedTaskEvent(type: 'type', text: 'heart', hint: 'Sticker search'),
    ];
    final baseline = TaskEventFormatter.format(
      slug: 'decorate',
      name: 'Decorate',
      events: events,
    );
    final prompt = TaskEventFormatter.buildRefinementPrompt(
      taskName: 'Decorate',
      events: events,
      baseline: baseline,
    );
    expect(prompt, contains('/root/tasks/decorate/step-2.jpg'));
    expect(prompt, contains('view_image'));
    expect(prompt, contains('inferred from screenshots'));
    expect(prompt, contains('SHORT, lean action steps'));
    expect(prompt, contains('never a list of screen text'));
    final refined = TaskEventFormatter.validateOrFallback(
      agentOutput: '1. Tap the sticker button (`phone screen tap 980 410`) (screenshot: /root/tasks/decorate/step-2.jpg).\n2. Type "heart" in the sticker search.',
      baseline: baseline,
      events: events,
    );
    expect(refined.steps, contains('Tap the sticker button'));
    expect(refined.steps, contains('heart'));
    final dropped = TaskEventFormatter.validateOrFallback(
      agentOutput: '1. Type "heart" in the sticker search.',
      baseline: baseline,
      events: events,
    );
    expect(dropped.steps, baseline.steps);
  });

  test('strict prompts define mismatch without dynamic screen comparisons', () {
    const task = NamedTaskFile(
      slug: 'message-ava',
      name: 'Message Ava',
      steps: '1. Tap Ava.',
    );
    final prompt = buildNamedTaskPrompt(task: task);
    expect(prompt, contains('different dynamic content is not a mismatch'));
    expect(prompt, contains('AT MOST one stable text'));
    expect(prompt, isNot(contains('After EACH action, verify')));
  });

  test('validation accepts inferred screenshot actions without dropping recorded ones', () {
    const events = [
      RecordedTaskEvent(type: 'change', shot: '~/tasks/decorate/step-1.jpg'),
      RecordedTaskEvent(type: 'touch_tap', x: 980, y: 410),
      RecordedTaskEvent(type: 'type', text: 'heart'),
    ];
    final baseline = TaskEventFormatter.format(
      slug: 'decorate',
      name: 'Decorate',
      events: events,
    );
    final refined = TaskEventFormatter.validateOrFallback(
      agentOutput: '''1. Open the sticker picker (`phone screen tap 820 1560`) (inferred from screenshots) (screenshot: /root/tasks/decorate/step-1.jpg).
2. Tap the sticker button (`phone screen tap 980 410`).
3. Type "heart" in the sticker search.''',
      baseline: baseline,
      events: events,
    );
    expect(refined.steps, contains('inferred from screenshots'));
    expect(refined.steps, contains('phone screen tap 980 410'));
    expect(refined.steps, contains('heart'));
  });

  test('named tasks only invoke on their exact name', () {
    const task = NamedTaskSummary(slug: 'pay-rent', name: 'pay rent');
    expect(TaskMatcher.resolveInvocation('pay rent', [task])?.task, task);
    expect(TaskMatcher.resolveInvocation('pay rent 300', [task]), isNull);
  });
}
