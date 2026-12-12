import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';

import 'api/fake_api_server.dart';

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL0RwAAAABJRU5ErkJggg==';

void main() {
  late FakeApiServer server;
  setUp(() async => server = await FakeApiServer.start());
  tearDown(() => server.close());

  ApiAgentSessionImpl session(
    String provider,
    Future<Uint8List?> Function(String) reader,
  ) => ApiAgentSession(
    config: ApiAgentConfig(
      provider: provider,
      baseUrl: server.base,
      apiKey: 'test-key',
    ),
    shell: (_) async => 'not used',
    imageReader: reader,
    system: 'test',
  ) as ApiAgentSessionImpl;

  test(
    'Anthropic sends view_image tool and base64 image result, then compacts it',
    () async {
      server.replies
        ..add(
          FakeReply.sse(
            anthropicToolCall(
              '',
              name: 'view_image',
              input: {'path': '/tmp/screen.png'},
            ),
          ),
        )
        ..add(FakeReply.sse(anthropicAnswer(['seen'])))
        ..add(FakeReply.sse(anthropicAnswer(['next'])));
      final s = session('anthropic', (_) async => base64Decode(_png));
      await s.run('look').toList();
      await s.run('again').toList();
      final tools = server.requests.first.body!['tools'] as List;
      expect(tools.map((x) => (x as Map)['name']), ['bash', 'view_image']);
      expect((tools.last as Map)['cache_control'], {'type': 'ephemeral'});
      final result =
          ((server.requests[1].body!['messages'] as List).last
                  as Map)['content']
              as List;
      final blocks = (result.single as Map)['content'] as List;
      expect(
        (blocks[1] as Map)['source'],
        containsPair('media_type', 'image/png'),
      );
      final old = server.requests[2].body!['messages'] as List;
      expect('$old', contains('[image /tmp/screen.png was shown earlier]'));
      expect('$old', isNot(contains('iVBORw0KGgo')));
    },
  );

  test('Chat Completions attaches a data URL and compacts it', () async {
    server.replies
      ..add(
        FakeReply.sse(
          openAiToolCall(
            '',
            name: 'view_image',
            input: {'path': '/tmp/screen.png'},
          ),
        ),
      )
      ..add(FakeReply.sse(openAiAnswer(['seen'])))
      ..add(FakeReply.sse(openAiAnswer(['next'])));
    final s = session('openai', (_) async => base64Decode(_png));
    await s.run('look').toList();
    await s.run('again').toList();
    final tools = server.requests.first.body!['tools'] as List;
    expect(tools.map((x) => ((x as Map)['function'] as Map)['name']), [
      'bash',
      'view_image',
    ]);
    final messages = server.requests[1].body!['messages'] as List;
    expect(
      (messages[messages.length - 2] as Map)['content'],
      'image attached below',
    );
    expect('${messages.last}', contains('data:image/png;base64,'));
    final old = server.requests[2].body!['messages'] as List;
    expect('$old', contains('[image /tmp/screen.png was shown earlier]'));
    expect('$old', isNot(contains('data:image')));
  });

  test(
    'view_image rejects bad paths, non-images, and images over 8 MB',
    () async {
      for (final entry in <(Map<String, Object?>, Uint8List?, String)>[
        ({'path': 'relative.png'}, base64Decode(_png), 'absolute'),
        (
          {'path': '/tmp/nope'},
          Uint8List.fromList([1, 2, 3]),
          'not a supported image',
        ),
        (
          {'path': '/tmp/large.png'},
          Uint8List.fromList([
            ...base64Decode(_png),
            ...List<int>.filled(8 * 1024 * 1024, 0),
          ]),
          'larger than 8 MB',
        ),
      ]) {
        server.replies
          ..add(
            FakeReply.sse(
              anthropicToolCall('', name: 'view_image', input: entry.$1),
            ),
          )
          ..add(FakeReply.sse(anthropicAnswer(['ok'])));
        final s = session('anthropic', (_) async => entry.$2);
        await s.run('look').toList();
        expect(
          '${server.requests[server.requests.length - 1].body}',
          contains(entry.$3),
        );
      }
    },
  );
}
