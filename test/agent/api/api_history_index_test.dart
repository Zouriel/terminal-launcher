// The earlier-turns index and the image cap: the context sent to the model
// must grow at most linearly with the turns (never nesting the index into
// itself), and only the newest images are resent.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/api/api_agent.dart';
import 'package:terminal_launcher/agent/api/api_providers.dart';
import 'package:terminal_launcher/agent/api/api_session.dart'
    show apiRequestSummary;

import 'fake_api_server.dart';

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL0RwAAAABJRU5ErkJggg==';

/// What home_agent.dart puts before each thing said in voice mode (shortened).
const _voice =
    '[Voice mode: the user said this aloud and your reply will be read aloud. '
    'Answer in one to three short spoken sentences, no markdown. '
    'Do not run `phone say` yourself.]';

void main() {
  late FakeApiServer server;
  setUp(() async => server = await FakeApiServer.start());
  tearDown(() => server.close());

  ApiAgentSessionImpl session(String provider, {int keepTurns = 8}) =>
      ApiAgentSessionImpl(
        config: ApiAgentConfig(
          provider: provider,
          baseUrl: server.base,
          apiKey: 'test-key',
        ),
        shell: (c) async => c.startsWith('mkdir') || c.startsWith('printf')
            ? ''
            : 'output line\n' * 40,
        imageReader: (_) async => base64Decode(_png),
        system: 'sys',
        keepTurns: keepTurns,
        retryDelays: const [],
      );

  String firstUserText(Map<String, Object?> body, String provider) {
    final msgs =
        (provider == 'anthropic'
                ? body['messages']
                : (body['messages'] as List).skip(1).toList())
            as List;
    final c = (msgs.first as Map)['content'];
    if (c is String) return c;
    return (c as List)
        .whereType<Map>()
        .where((b) => b['type'] == 'text')
        .map((b) => b['text'])
        .join('\n');
  }

  for (final provider in ['openai', 'anthropic']) {
    test('$provider: 30 voice turns, the index is one short line per turn, '
        'never nested, and requests grow linearly', () async {
      final s = session(provider, keepTurns: 3);
      final sizes = <int>[];
      for (var i = 1; i <= 30; i++) {
        server.replies
          ..add(
            FakeReply.sse(
              provider == 'anthropic'
                  ? anthropicToolCall('ls $i', id: 'toolu_$i')
                  : openAiToolCall('ls $i', id: 'call_$i'),
            ),
          )
          ..add(
            FakeReply.sse(
              provider == 'anthropic'
                  ? anthropicAnswer(['Done $i.'])
                  : openAiAnswer(['Done $i.']),
            ),
          );
        await s
            .run('$_voice check all the chats in my snap, request $i')
            .toList();
        sizes.add(utf8.encode(jsonEncode(server.requests.last.body)).length);
      }
      final last = server.requests.last.body!;
      final index = firstUserText(last, provider);
      final lines = index.split('\n');
      expect(lines.first, startsWith('Earlier turns of this conversation'));
      // Turns 1..27 are compacted (3 kept, counting the new one).
      final entries = lines.where((l) => l.startsWith('turn ')).toList();
      expect(entries, hasLength(27));
      for (var n = 1; n <= 27; n++) {
        final e = entries[n - 1];
        expect(
          e,
          startsWith(
            'turn $n: "check all the chats in my snap, request $n" -> ~/.agent-history/',
          ),
        );
        expect(e, endsWith('/turn-$n-tools.txt'));
        expect(e.length, lessThan(160), reason: e);
      }
      expect('Earlier turns'.allMatches(jsonEncode(last)), hasLength(1));
      expect(index, isNot(contains('Voice mode')));
      expect(index.length, lessThan(27 * 160 + 200));
      // Linear growth: each later turn adds about one index line, not a copy
      // of the whole index.
      final step = sizes[29] - sizes[28];
      expect(step, lessThan(400), reason: 'sizes: $sizes');
      expect(sizes[29], lessThan(sizes[9] + 20 * 400), reason: 'sizes: $sizes');
    });
  }

  test('a spilled turn file holds that turn only, never the index', () async {
    final files = <String, String>{};
    final s = ApiAgentSessionImpl(
      config: ApiAgentConfig(
        provider: 'openai',
        baseUrl: server.base,
        apiKey: 'test-key',
      ),
      shell: (c) async {
        final m = RegExp(r"printf %s '([^']*)' \| base64 -d >(>?) '([^']*)'")
            .firstMatch(c);
        if (m != null) {
          final text = utf8.decode(base64Decode(m[1]!));
          files[m[3]!] = m[2]!.isEmpty ? text : '${files[m[3]!]}$text';
        }
        return '';
      },
      system: 'sys',
      keepTurns: 2,
      retryDelays: const [],
    );
    for (var i = 1; i <= 12; i++) {
      server.replies.add(FakeReply.sse(openAiAnswer(['ok $i'])));
      await s.run('ask $i').toList();
    }
    final spills = files.entries
        .where((e) => e.key.contains('/turn-'))
        .toList();
    expect(spills, hasLength(10)); // turns 1-10; 11 and 12 are kept
    final sizes = {for (final e in spills) e.value.length};
    expect(sizes, hasLength(lessThanOrEqualTo(2)), reason: '$sizes');
    for (final e in spills) {
      expect(e.value, isNot(contains('Earlier')), reason: e.key);
    }
  });

  test(
    'the index keeps its newest 40 entries; older turns are named once',
    () async {
      final s = session('openai', keepTurns: 1);
      for (var i = 1; i <= 45; i++) {
        server.replies.add(FakeReply.sse(openAiAnswer(['ok'])));
        await s.run('ask $i').toList();
      }
      final index = firstUserText(server.requests.last.body!, 'openai');
      final entries = index
          .split('\n')
          .where((l) => l.startsWith('turn '))
          .toList();
      expect(entries, hasLength(40));
      expect(entries.first, startsWith('turn 5: "ask 5"'));
      expect(index, contains('(turns 1-4: ~/.agent-history/'));
    },
  );

  test('a summary is the user\'s words, not wrappers or notes', () {
    expect(apiRequestSummary('$_voice open the camera'), 'open the camera');
    expect(
      apiRequestSummary(
        '(My previous message, "open the camera", was interrupted before you '
        'finished; check the current state before repeating anything.)\n\n'
        'take a photo',
      ),
      'take a photo',
    );
    final long = apiRequestSummary('word ' * 100);
    expect(long.length, lessThanOrEqualTo(80));
    expect(long, endsWith('…'));
    expect(apiRequestSummary(''), '(images only)');
  });

  for (final provider in ['openai', 'anthropic']) {
    test(
      '$provider: only the newest 2 images are sent; older ones become a note',
      () async {
        final s = session(provider);
        for (var i = 0; i < 5; i++) {
          final input = {'path': '/root/shot-$i.png'};
          server.replies.add(
            FakeReply.sse(
              provider == 'anthropic'
                  ? anthropicToolCall(
                      '',
                      name: 'view_image',
                      input: input,
                      id: 'toolu_$i',
                    )
                  : openAiToolCall(
                      '',
                      name: 'view_image',
                      input: input,
                      id: 'call_$i',
                    ),
            ),
          );
        }
        server.replies.add(
          FakeReply.sse(
            provider == 'anthropic'
                ? anthropicAnswer(['seen'])
                : openAiAnswer(['seen']),
          ),
        );
        await s.run('look at the screen five times').toList();
        expect(server.requests, hasLength(6));
        for (var r = 0; r < 6; r++) {
          final text = jsonEncode(server.requests[r].body);
          // Count only image payloads (not the tools' schemas).
          final sent = 'iVBORw0KGgo'.allMatches(text).length;
          expect(sent, r < 2 ? r : 2, reason: 'request $r');
          expect(
            RegExp('"type":"(image|image_url)"').allMatches(text).length,
            sent,
            reason: 'request $r',
          );
        }
        final last = jsonEncode(server.requests.last.body);
        for (var i = 0; i < 3; i++) {
          expect(
            last,
            contains('[earlier screenshot /root/shot-$i.png dropped]'),
          );
        }
        expect(last, isNot(contains('/root/shot-3.png dropped')));
        expect(last, isNot(contains('/root/shot-4.png dropped')));
      },
    );
  }

  test('limitImages: a user photo keeps its words, drops its picture', () {
    final p = ChatCompletionsProvider(
      ApiAgentConfig(provider: 'openai', apiKey: 'k'),
      'sys',
    );
    final img = ApiToolImage(
      path: '/root/a.png',
      mime: 'image/png',
      base64: _png,
    );
    final history = <Map<String, Object?>>[
      p.userMessage('what is this', images: [img]),
      ...p.toolResults([
        ApiToolResult(
          ApiToolCall(
            id: 'c1',
            name: 'view_image',
            input: {'path': '/root/b.png'},
          ),
          'image /root/b.png',
          image: ApiToolImage(
            path: '/root/b.png',
            mime: 'image/png',
            base64: _png,
          ),
        ),
      ]),
    ];
    p.limitImages(history, 1);
    expect(
      history.first['content'],
      'what is this\n[earlier screenshot /root/a.png dropped]',
    );
    expect(jsonEncode(history.last), contains(_png));
    p.limitImages(history, 0);
    expect(history.last['content'], '[earlier screenshot /root/b.png dropped]');
  });
}
