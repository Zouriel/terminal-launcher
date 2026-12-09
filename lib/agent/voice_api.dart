import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Voice mode through a model API instead of a coding agent: Google (Gemini),
/// OpenAI or xAI (Grok), with the user's own key. The model gets one tool,
/// `shell`, that runs a command in the phone's Arch Linux, where the `phone`
/// command controls the phone, so it can do what the agents do.
///
/// Speech in and out stays Android's (the same as with an agent); only the
/// thinking happens at the API.

/// Runs a shell command inside Arch and returns what it printed.
typedef ShellTool = Future<String> Function(String command);

/// Sends a JSON body and returns the decoded answer; a seam for tests.
typedef JsonPost = Future<Map<String, Object?>> Function(
  Uri url,
  Map<String, String> headers,
  Map<String, Object?> body,
);

class VoiceApiError implements Exception {
  VoiceApiError(this.message);
  final String message;
  @override
  String toString() => message;
}

const voiceProviderTitles = {
  'google': 'Google (Gemini)',
  'openai': 'OpenAI',
  'grok': 'xAI (Grok)',
  'server': 'Custom voice server (SSH)',
};

/// Models used when the user hasn't chosen one (`voice model <name>`).
const voiceDefaultModels = {
  'google': 'gemini-flash-latest',
  'openai': 'gpt-5',
  'grok': 'grok-4',
};

String voiceSystemPrompt(String phoneSkill) =>
    'You are the voice assistant of the user\'s Android phone, speaking through '
    'Terminal Launcher. Everything you write is read aloud: answer in one to three '
    'short spoken sentences, plain words, no markdown, lists or symbols. '
    'To find things out or act on the phone, call the shell tool: it runs a bash '
    'command in Arch Linux on the phone, where the `phone` command reaches the '
    'phone (run `phone help` for the exact syntax). Do things rather than describe '
    'how. Never call `phone say` yourself: your reply is spoken for you. '
    'Ask before anything that sends a message, places a call, spends money or '
    'deletes data, unless the user clearly asked for exactly that.\n\n'
    'The phone skill:\n$phoneSkill';

Future<Map<String, Object?>> _post(
  Uri url,
  Map<String, String> headers,
  Map<String, Object?> body,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  try {
    final req = await client.postUrl(url);
    headers.forEach(req.headers.set);
    req.headers.contentType = ContentType.json;
    req.add(utf8.encode(jsonEncode(body)));
    final res = await req.close().timeout(const Duration(seconds: 90));
    final text = await res.transform(utf8.decoder).join();
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {}
    if (res.statusCode >= 300) {
      final err = decoded is Map ? decoded['error'] : null;
      final msg = err is Map ? err['message'] : (err is String ? err : null);
      throw VoiceApiError('${url.host} answered ${res.statusCode}: ${msg ?? text.trim().split('\n').first}');
    }
    if (decoded is! Map) throw VoiceApiError('${url.host} sent an answer that is not JSON');
    return decoded.cast<String, Object?>();
  } on TimeoutException {
    throw VoiceApiError('${url.host} took too long to answer');
  } on SocketException catch (e) {
    throw VoiceApiError('could not reach ${url.host}: ${e.message}');
  } finally {
    client.close(force: true);
  }
}

/// A conversation with one API provider, kept while voice mode is on.
abstract class VoiceApi {
  VoiceApi({required this.key, required this.model, required this.shell, required this.system, JsonPost? post})
      : post = post ?? _post;

  final String key;
  final String model;
  final ShellTool shell;
  final String system;
  final JsonPost post;

  /// At most this many tool calls in one answer.
  static const maxSteps = 10;

  /// Shown in the log while it works.
  void Function(String command)? onTool;

  Future<String> ask(String text);

  static VoiceApi create(
    String provider, {
    required String key,
    required String model,
    required ShellTool shell,
    required String system,
    JsonPost? post,
  }) {
    final m = model.trim().isEmpty ? voiceDefaultModels[provider]! : model.trim();
    return switch (provider) {
      'google' => GeminiVoice(key: key, model: m, shell: shell, system: system, post: post),
      'grok' => OpenAiVoice(
          key: key, model: m, shell: shell, system: system, post: post,
          base: Uri.parse('https://api.x.ai/v1/chat/completions')),
      _ => OpenAiVoice(key: key, model: m, shell: shell, system: system, post: post),
    };
  }

  static const toolDescription =
      'Run a bash command in Arch Linux on the user\'s phone and get its output. '
      'The `phone` command controls the phone (phone help lists everything).';
}

/// OpenAI's chat completions API, which xAI also speaks.
class OpenAiVoice extends VoiceApi {
  OpenAiVoice({
    required super.key,
    required super.model,
    required super.shell,
    required super.system,
    super.post,
    Uri? base,
  }) : base = base ?? Uri.parse('https://api.openai.com/v1/chat/completions');

  final Uri base;
  late final List<Map<String, Object?>> _messages = [
    {'role': 'system', 'content': system},
  ];

  static const _tools = [
    {
      'type': 'function',
      'function': {
        'name': 'shell',
        'description': VoiceApi.toolDescription,
        'parameters': {
          'type': 'object',
          'properties': {
            'command': {'type': 'string', 'description': 'The bash command'},
          },
          'required': ['command'],
        },
      },
    },
  ];

  @override
  Future<String> ask(String text) async {
    _messages.add({'role': 'user', 'content': text});
    for (var step = 0; step <= VoiceApi.maxSteps; step++) {
      final answer = await post(
        base,
        {'Authorization': 'Bearer $key'},
        {'model': model, 'messages': _messages, 'tools': _tools},
      );
      final choices = answer['choices'];
      final message = choices is List && choices.isNotEmpty && choices.first is Map
          ? ((choices.first as Map)['message'] as Map?)?.cast<String, Object?>()
          : null;
      if (message == null) throw VoiceApiError('the answer had no message');
      final calls = message['tool_calls'];
      _messages.add({
        'role': 'assistant',
        'content': message['content'],
        if (calls is List && calls.isNotEmpty) 'tool_calls': calls,
      });
      if (calls is! List || calls.isEmpty || step == VoiceApi.maxSteps) {
        return '${message['content'] ?? ''}'.trim();
      }
      for (final call in calls.whereType<Map>()) {
        final fn = call['function'];
        var command = '';
        try {
          final args = jsonDecode(fn is Map ? '${fn['arguments']}' : '{}');
          if (args is Map && args['command'] is String) command = args['command'] as String;
        } catch (_) {}
        onTool?.call(command);
        final output = command.isEmpty ? 'error: no command given' : await shell(command);
        _messages.add({'role': 'tool', 'tool_call_id': call['id'], 'content': output});
      }
    }
    return '';
  }
}

/// Google's Gemini API (generateContent).
class GeminiVoice extends VoiceApi {
  GeminiVoice({required super.key, required super.model, required super.shell, required super.system, super.post});

  final List<Map<String, Object?>> _contents = [];

  @override
  Future<String> ask(String text) async {
    _contents.add({
      'role': 'user',
      'parts': [
        {'text': text},
      ],
    });
    final url = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/${Uri.encodeComponent(model)}:generateContent',
    );
    for (var step = 0; step <= VoiceApi.maxSteps; step++) {
      final answer = await post(url, {'x-goog-api-key': key}, {
        'systemInstruction': {
          'parts': [
            {'text': system},
          ],
        },
        'contents': _contents,
        'tools': [
          {
            'functionDeclarations': [
              {
                'name': 'shell',
                'description': VoiceApi.toolDescription,
                'parameters': {
                  'type': 'OBJECT',
                  'properties': {
                    'command': {'type': 'STRING', 'description': 'The bash command'},
                  },
                  'required': ['command'],
                },
              },
            ],
          },
        ],
      });
      final candidates = answer['candidates'];
      final content = candidates is List && candidates.isNotEmpty && candidates.first is Map
          ? ((candidates.first as Map)['content'] as Map?)?.cast<String, Object?>()
          : null;
      if (content == null) {
        final feedback = answer['promptFeedback'];
        throw VoiceApiError('Gemini gave no answer${feedback is Map ? ' (${feedback['blockReason']})' : ''}');
      }
      // Sent back exactly as received: Gemini needs its thought signatures.
      _contents.add({...content, 'role': 'model'});
      final parts = (content['parts'] as List?)?.whereType<Map>().toList() ?? const [];
      final calls = [for (final p in parts) if (p['functionCall'] is Map) p['functionCall'] as Map];
      if (calls.isEmpty || step == VoiceApi.maxSteps) {
        return [for (final p in parts) if (p['text'] is String && p['thought'] != true) p['text'] as String]
            .join(' ')
            .trim();
      }
      final responses = <Map<String, Object?>>[];
      for (final call in calls) {
        final args = call['args'];
        final command = args is Map && args['command'] is String ? args['command'] as String : '';
        onTool?.call(command);
        final output = command.isEmpty ? 'error: no command given' : await shell(command);
        responses.add({
          'functionResponse': {
            'name': call['name'] ?? 'shell',
            if (call['id'] != null) 'id': call['id'],
            'response': {'output': output},
          },
        });
      }
      _contents.add({'role': 'user', 'parts': responses});
    }
    return '';
  }
}
