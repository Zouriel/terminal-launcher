import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/voice_api.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLx4QAAAABJRU5ErkJggg==',
);

void main() {
  test(
    'OpenAI attaches an image after a view_image tool result and strips it',
    () async {
      final sent = <Map<String, Object?>>[];
      var turn = 0;
      final api = VoiceApi.create(
        'openai',
        key: 'k',
        model: 'm',
        system: 's',
        shell: (_) async => 'unused',
        imageReader: (_) async => Uint8List.fromList(_png),
        post: (_, _, body) async {
          sent.add(
            (jsonDecode(jsonEncode(body)) as Map).cast<String, Object?>(),
          );
          if (turn++ == 0) {
            return {
              'choices': [
                {
                  'message': {
                    'tool_calls': [
                      {
                        'id': 'image_1',
                        'function': {
                          'name': 'view_image',
                          'arguments': '{"path":"/tmp/screen.png"}',
                        },
                      },
                    ],
                  },
                },
              ],
            };
          }
          return {
            'choices': [
              {
                'message': {'content': 'I see it.'},
              },
            ],
          };
        },
      );
      expect(await api.ask('look'), 'I see it.');
      final messages = sent[1]['messages'] as List;
      expect(messages[messages.length - 2], {
        'role': 'tool',
        'tool_call_id': 'image_1',
        'content': 'image attached below',
      });
      final attached = messages.last as Map;
      final content = attached['content'] as List;
      expect(
        (content[0] as Map)['text'],
        'Image from view_image /tmp/screen.png',
      );
      expect(
        ((content[1] as Map)['image_url'] as Map)['url'],
        startsWith('data:image/png;base64,'),
      );

      await api.ask('what colour?');
      final later = sent[2]['messages'] as List;
      expect(
        later.any(
          (m) =>
              m is Map &&
              m['content'] == '[image /tmp/screen.png was shown earlier]',
        ),
        isTrue,
      );
    },
  );

  test(
    'Gemini returns functionResponse and inlineData for view_image',
    () async {
      final sent = <Map<String, Object?>>[];
      var turn = 0;
      final api = VoiceApi.create(
        'google',
        key: 'k',
        model: 'm',
        system: 's',
        shell: (_) async => 'unused',
        imageReader: (_) async => Uint8List.fromList(_png),
        post: (_, _, body) async {
          sent.add(
            (jsonDecode(jsonEncode(body)) as Map).cast<String, Object?>(),
          );
          if (turn++ == 0) {
            return {
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'functionCall': {
                          'name': 'view_image',
                          'id': 'image_1',
                          'args': {'path': '/tmp/screen.png'},
                        },
                      },
                    ],
                  },
                },
              ],
            };
          }
          return {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'I see it.'},
                  ],
                },
              },
            ],
          };
        },
      );
      expect(await api.ask('look'), 'I see it.');
      final contents = sent[1]['contents'] as List;
      final parts = (contents.last as Map)['parts'] as List;
      expect((parts[0] as Map)['functionResponse'], {
        'name': 'view_image',
        'id': 'image_1',
        'response': {'output': 'image attached below'},
      });
      expect((parts[1] as Map)['inlineData'], {
        'mimeType': 'image/png',
        'data': base64Encode(_png),
      });

      await api.ask('what colour?');
      final later = sent[2]['contents'] as List;
      expect(
        later
            .expand((c) => ((c as Map)['parts'] as List))
            .any(
              (p) =>
                  p is Map &&
                  p['text'] == '[image /tmp/screen.png was shown earlier]',
            ),
        isTrue,
      );
    },
  );
}
