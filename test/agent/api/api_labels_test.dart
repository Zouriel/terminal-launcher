import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/agent/api/api_labels.dart';

import 'fake_api_server.dart';

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL0RwAAAABJRU5ErkJggg==';

void main() {
  test('tool calls become phone commands, text quoted', () {
    String? cmd(String tool, Map<String, Object?> input) =>
        apiLabelCommand(tool, input).$1;
    expect(cmd('screen_labels', {}), 'phone screen labels');
    expect(cmd('screen_labels', {'all': true}), 'phone screen labels --all');
    expect(
      cmd('screen_labels', {'image': true}),
      'phone screen labels --image $apiLabelsImage',
    );
    expect(
      cmd('screen_act', {'action': 'tap', 'label': 'sd'}),
      'phone screen tap SD',
    );
    expect(
      cmd('screen_act', {'action': 'long_press', 'label': 'xf'}),
      'phone screen long-press XF',
    );
    expect(
      cmd('screen_act', {'action': 'scroll_down', 'label': 'XF'}),
      'phone screen scroll XF down',
    );
    expect(
      cmd('screen_act', {
        'action': 'type',
        'label': 'SD',
        'text': "it's \$(rm) `x`",
        'enter': true,
      }),
      "phone screen type SD 'it'\\''s \$(rm) `x`' --enter",
    );
  });

  test('names work like labels, always quoted', () {
    String? cmd(Map<String, Object?> input) =>
        apiLabelCommand('screen_act', input).$1;
    expect(
      cmd({'action': 'tap', 'label': 'Message, 5 unread messages'}),
      "phone screen tap 'Message, 5 unread messages'",
    );
    expect(
      cmd({'action': 'tap', 'label': 'SD; reboot'}),
      "phone screen tap 'SD; reboot'",
    );
    expect(
      cmd({'action': 'tap', 'label': "Sam's"}),
      "phone screen tap 'Sam'\\''s'",
    );
    expect(cmd({'action': 'tap', 'label': '5'}), "phone screen tap '5'");
    expect(
      cmd({'action': 'scroll_down', 'label': 'Chat list'}),
      "phone screen scroll 'Chat list' down",
    );
    expect(
      cmd({
        'action': 'type',
        'label': 'Send a chat',
        'text': 'hi',
        'enter': true,
        'until_text': 'Delivered',
      }),
      "phone screen type 'Send a chat' 'hi' --enter --until-text 'Delivered'",
    );
    expect(
      cmd({'action': 'tap', 'label': 'XD', 'until_gone': 'Loading'}),
      "phone screen tap XD --until-gone 'Loading'",
    );
  });

  test('force is passed for a tap only', () {
    String? cmd(Map<String, Object?> input) =>
        apiLabelCommand('screen_act', input).$1;
    expect(
      cmd({'action': 'tap', 'label': 'Nora', 'force': true}),
      "phone screen tap 'Nora' --force",
    );
    expect(
      cmd({'action': 'tap', 'label': 'Nora', 'force': false}),
      "phone screen tap 'Nora'",
    );
    expect(
      cmd({'action': 'long_press', 'label': 'XD', 'force': true}),
      'phone screen long-press XD',
    );
  });

  test('bad input is refused, never run', () {
    for (final input in <Map<String, Object?>>[
      {'action': 'tap'},
      {'action': 'tap', 'label': ' '},
      {'action': 'tap', 'label': '--quiet'},
      {'action': 'type', 'label': 'SD'},
      {'action': 'fling', 'label': 'SD'},
      {'label': 'SD'},
    ]) {
      final (command, problem) = apiLabelCommand('screen_act', input);
      expect(command, isNull, reason: '$input');
      expect(problem, isNotEmpty);
    }
  });

  for (final provider in ['anthropic', 'openai']) {
    test('$provider: read labels, act by label, results go back', () async {
      final server = await FakeApiServer.start();
      addTearDown(server.close);
      FakeReply call(String name, Map<String, Object?> input) => FakeReply.sse(
        provider == 'anthropic'
            ? anthropicToolCall('', name: name, input: input)
            : openAiToolCall('', name: name, input: input),
      );
      server.replies
        ..add(call('screen_labels', {'image': true}))
        ..add(call('screen_act', {'action': 'tap', 'label': 'SD'}))
        ..add(
          FakeReply.sse(
            provider == 'anthropic'
                ? anthropicAnswer(['done'])
                : openAiAnswer(['done']),
          ),
        );
      final commands = <String>[];
      final s = ApiAgentSession(
        config: ApiAgentConfig(
          provider: provider,
          baseUrl: server.base,
          apiKey: 'test-key',
        ),
        shell: (c) async {
          commands.add(c);
          return c.contains('labels')
              ? 'app x  labels 1\nSD  button "Send"  px 1,1'
              : 'tapped SD\n+ XK button "Undo"';
        },
        imageReader: (_) async => base64Decode(_png),
        system: 'test',
      );
      await s.run('send it').toList();
      expect(commands, [
        'phone screen labels --image $apiLabelsImage',
        'phone screen tap SD',
      ]);
      expect('${server.requests[0].body!['tools']}', contains('screen_act'));
      final first = jsonEncode(server.requests[1].body!['messages']);
      expect(first, contains(r'SD  button \"Send\"'));
      expect(first, contains('iVBORw0KGgo'));
      expect(
        jsonEncode(server.requests[2].body!['messages']),
        contains(r'+ XK button \"Undo\"'),
      );
    });
  }
}
