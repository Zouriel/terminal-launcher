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
      expect(tools.map((x) => (x as Map)['name']), [
        'bash',
        'screen_labels',
        'screen_act',
        'view_image',
      ]);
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

  test(
    'a phone screenshot gets a line: its size, the screen size, use tapon',
    () async {
      server.replies
        ..add(
          FakeReply.sse(
            anthropicToolCall(
              '',
              name: 'bash',
              input: {'command': 'phone screenshot /tmp/s.png --scale 0.5'},
            ),
          ),
        )
        ..add(
          FakeReply.sse(
            anthropicToolCall(
              '',
              name: 'view_image',
              input: {'path': '/tmp/s.png'},
            ),
          ),
        )
        ..add(
          FakeReply.sse(
            anthropicToolCall(
              '',
              name: 'view_image',
              input: {'path': '/tmp/photo.png'},
            ),
          ),
        )
        ..add(FakeReply.sse(anthropicAnswer(['seen'])));
      final commands = <String>[];
      final s = ApiAgentSession(
        config: ApiAgentConfig(
          provider: 'anthropic',
          baseUrl: server.base,
          apiKey: 'test-key',
        ),
        shell: (c) async {
          commands.add(c);
          return c.contains('screen size')
              ? '{"width":1080,"height":2340}'
              : '/tmp/s.png';
        },
        imageReader: (_) async => base64Decode(_png),
        system: 'test',
      );
      await s.run('look').toList();
      String resultText(int request) {
        final content =
            ((server.requests[request].body!['messages'] as List).last
                    as Map)['content']
                as List;
        return '${(content.single as Map)['content']}';
      }

      expect(
        resultText(2),
        contains(
          'Screenshot 1x1 of a 1080x2340 screen. Don\'t pass positions to phone screen tap directly: use tapon "<what>" (or tapn X Y for 0-1000 grid points).',
        ),
      );
      // Any other picture: no line, and no extra phone call.
      expect(resultText(3), isNot(contains('tapon')));
      expect(commands.where((c) => c.contains('screen size')).length, 1);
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
      'screen_labels',
      'screen_act',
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
    'Anthropic: a photo sent with the prompt is attached to it, then compacted keeping the caption',
    () async {
      server.replies
        ..add(FakeReply.sse(anthropicAnswer(['a cat'])))
        ..add(FakeReply.sse(anthropicAnswer(['next'])));
      final read = <String>[];
      final s = session('anthropic', (path) async {
        read.add(path);
        return base64Decode(_png);
      });
      await s
          .run('what is this?', images: ['/root/images/photo-1.jpg'])
          .toList();
      expect(read, ['/root/images/photo-1.jpg']);
      final user =
          (server.requests.first.body!['messages'] as List).last as Map;
      final blocks = user['content'] as List;
      expect(blocks.map((b) => (b as Map)['type']), ['text', 'image', 'text']);
      expect((blocks[0] as Map)['text'], 'image /root/images/photo-1.jpg');
      expect(
        ((blocks[1] as Map)['source'] as Map)['media_type'],
        'image/png',
      );
      expect((blocks.last as Map)['text'], 'what is this?');
      await s.run('and now?').toList();
      final old = '${server.requests[1].body!['messages']}';
      expect(old, contains('what is this?'));
      expect(old, contains('[the image above was shown earlier]'));
      expect(old, isNot(contains('iVBORw0KGgo')));
    },
  );

  test(
    'Chat Completions: a photo sent with the prompt is a data URL, then compacted keeping the caption',
    () async {
      server.replies
        ..add(FakeReply.sse(openAiAnswer(['a cat'])))
        ..add(FakeReply.sse(openAiAnswer(['next'])));
      final s = session('openai', (_) async => base64Decode(_png));
      await s
          .run('what is this?', images: ['/root/images/photo-1.jpg'])
          .toList();
      final user =
          (server.requests.first.body!['messages'] as List).last as Map;
      final blocks = user['content'] as List;
      expect((blocks.first as Map)['text'], 'what is this?');
      expect('$blocks', contains('data:image/png;base64,'));
      await s.run('and now?').toList();
      final old = '${server.requests[1].body!['messages']}';
      expect(old, contains('what is this?'));
      expect(old, isNot(contains('data:image')));
      // Without images the user turn stays plain text.
      final last =
          (server.requests[1].body!['messages'] as List).last as Map;
      expect(last['content'], 'and now?');
    },
  );

  test('a photo that cannot be read is said in the prompt instead', () async {
    server.replies.add(FakeReply.sse(anthropicAnswer(['ok'])));
    final s = session('anthropic', (_) async => null);
    await s.run('look', images: ['/root/images/gone.jpg']).toList();
    final user = (server.requests.first.body!['messages'] as List).last as Map;
    final blocks = user['content'] as List;
    expect(blocks, hasLength(1));
    expect(
      (blocks.single as Map)['text'],
      'look\n(could not read image /root/images/gone.jpg)',
    );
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
