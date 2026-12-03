import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/voice_api.dart';

void main() {
  test('OpenAI: runs the shell tool the model asks for, then returns its words', () async {
    final bodies = <Map<String, Object?>>[];
    final urls = <Uri>[];
    final headers = <Map<String, String>>[];
    final ran = <String>[];
    var turn = 0;
    final api = VoiceApi.create(
      'openai',
      key: 'sk-test',
      model: '',
      system: 'system words',
      shell: (c) async {
        ran.add(c);
        return '87%';
      },
      post: (url, h, body) async {
        urls.add(url);
        headers.add(h);
        // A deep copy: the conversation list keeps growing after the call.
        bodies.add((jsonDecode(jsonEncode(body)) as Map).cast<String, Object?>());
        turn++;
        if (turn == 1) {
          return {
            'choices': [
              {
                'message': {
                  'role': 'assistant',
                  'content': null,
                  'tool_calls': [
                    {
                      'id': 'call_1',
                      'type': 'function',
                      'function': {'name': 'shell', 'arguments': '{"command":"phone battery"}'},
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
              'message': {'role': 'assistant', 'content': 'The battery is at 87 percent.'},
            },
          ],
        };
      },
    );
    expect(await api.ask('how much battery'), 'The battery is at 87 percent.');
    expect(ran, ['phone battery']);
    expect(urls.first.host, 'api.openai.com');
    expect(headers.first['Authorization'], 'Bearer sk-test');
    expect(bodies.first['model'], voiceDefaultModels['openai']);
    final second = bodies[1]['messages'] as List;
    expect((second.first as Map)['content'], 'system words');
    expect(second.last, {'role': 'tool', 'tool_call_id': 'call_1', 'content': '87%'});
  });

  test('Grok talks to xAI with the same format and the chosen model', () async {
    Uri? url;
    Object? model;
    final api = VoiceApi.create('grok', key: 'k', model: 'grok-9', system: '', shell: (_) async => '',
        post: (u, _, body) async {
      url = u;
      model = body['model'];
      return {
        'choices': [
          {
            'message': {'content': 'hi'},
          },
        ],
      };
    });
    expect(await api.ask('hello'), 'hi');
    expect(url!.host, 'api.x.ai');
    expect(model, 'grok-9');
  });

  test('Gemini: function call answered with a functionResponse; its parts go back unchanged', () async {
    final sent = <Map<String, Object?>>[];
    var turn = 0;
    final api = VoiceApi.create('google', key: 'g', model: '', system: 's', shell: (c) async => 'ok: $c',
        post: (url, headers, body) async {
      expect(url.path, endsWith('/models/${voiceDefaultModels['google']}:generateContent'));
      expect(headers['x-goog-api-key'], 'g');
      sent.add((jsonDecode(jsonEncode(body)) as Map).cast<String, Object?>());
      turn++;
      if (turn == 1) {
        return {
          'candidates': [
            {
              'content': {
                'role': 'model',
                'parts': [
                  {
                    'functionCall': {
                      'name': 'shell',
                      'args': {'command': 'phone torch on'},
                    },
                    'thoughtSignature': 'sig123',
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
              'role': 'model',
              'parts': [
                {'text': 'thinking', 'thought': true},
                {'text': 'The torch is on.'},
              ],
            },
          },
        ],
      };
    });
    expect(await api.ask('torch on'), 'The torch is on.');
    final contents = sent[1]['contents'] as List;
    // Sent back with its thought signature, then our answer to the call.
    expect(((contents[1] as Map)['parts'] as List).first, containsPair('thoughtSignature', 'sig123'));
    expect(
      (((contents[2] as Map)['parts'] as List).first as Map)['functionResponse'],
      {
        'name': 'shell',
        'response': {'output': 'ok: phone torch on'},
      },
    );
  });

  test('an API error is reported in words', () async {
    final api = VoiceApi.create('openai', key: 'bad', model: '', system: '', shell: (_) async => '',
        post: (_, _, _) async => throw VoiceApiError('api.openai.com answered 401: Incorrect API key'));
    expect(() => api.ask('hi'), throwsA(isA<VoiceApiError>().having((e) => e.message, 'message', contains('401'))));
  });
}
