import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Voice mode through a model API instead of a coding agent: Google (Gemini),
/// OpenAI or xAI (Grok), with the user's own key. The model gets one tool,
/// `shell`, that runs a command in the phone's Arch Linux, where the `phone`
/// command controls the phone, so it can do what the agents do.
///
/// Speech in and out stays Android's (the same as with an agent); only the
/// thinking happens at the API.

/// Runs a shell command inside Arch and returns what it printed.
typedef ShellTool = Future<String> Function(String command);

/// Reads an image from the Arch filesystem.  Kept separate from [ShellTool]
/// because ordinary shell output is intentionally capped for voice mode.
typedef ImageReader = Future<Uint8List?> Function(String path);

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
    'To see the screen, run `phone screenshot <path>` and then call '
    '`view_image` with that same absolute path. Use `view_image` too for any '
    'photo or file the user wants you to inspect. '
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
      throw VoiceApiError(
        '${url.host} answered ${res.statusCode}: ${msg ?? text.trim().split('\n').first}',
      );
    }
    if (decoded is! Map)
      throw VoiceApiError('${url.host} sent an answer that is not JSON');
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
  VoiceApi({
    required this.key,
    required this.model,
    required this.shell,
    required this.system,
    ImageReader? imageReader,
    JsonPost? post,
  }) : imageReader = imageReader ?? _imageReaderFromShell(shell),
       post = post ?? _post;

  final String key;
  final String model;
  final ShellTool shell;
  final ImageReader imageReader;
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
    ImageReader? imageReader,
    JsonPost? post,
  }) {
    final m = model.trim().isEmpty
        ? voiceDefaultModels[provider]!
        : model.trim();
    return switch (provider) {
      'google' => GeminiVoice(
        key: key,
        model: m,
        shell: shell,
        system: system,
        imageReader: imageReader,
        post: post,
      ),
      'grok' => OpenAiVoice(
        key: key,
        model: m,
        shell: shell,
        system: system,
        imageReader: imageReader,
        post: post,
        base: Uri.parse('https://api.x.ai/v1/chat/completions'),
      ),
      _ => OpenAiVoice(
        key: key,
        model: m,
        shell: shell,
        system: system,
        imageReader: imageReader,
        post: post,
      ),
    };
  }

  static const toolDescription =
      'Run a bash command in Arch Linux on the user\'s phone and get its output. '
      'The `phone` command controls the phone (phone help lists everything).';

  static const imageToolDescription =
      'View an image at an absolute path in Arch Linux, including screenshots made '
      'with `phone screenshot <path>`.';
}

ImageReader _imageReaderFromShell(ShellTool shell) => (path) async {
  // Single quotes make the path one bash argument, including spaces and quotes.
  final quoted = "'${path.replaceAll("'", r"'\''")}'";
  final output = await shell('base64 -w0 -- $quoted');
  try {
    return base64Decode(output.replaceAll(RegExp(r'\s'), ''));
  } catch (_) {
    return null;
  }
};

class _ViewedImage {
  _ViewedImage(this.path, this.mime, this.bytes);
  final String path;
  final String mime;
  final Uint8List bytes;
}

Future<_ViewedImage?> _readImage(ImageReader reader, String path) async {
  Uint8List? bytes;
  try {
    bytes = await reader(path);
  } catch (_) {
    return null;
  }
  if (bytes == null || bytes.isEmpty) return null;
  final mime = _imageMime(bytes);
  if (mime == null) return null;
  ui.Codec? codec;
  ui.Image? image;
  ui.Codec? resizedCodec;
  ui.Image? resizedImage;
  try {
    codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    image = frame.image;
    final longest = image.width > image.height ? image.width : image.height;
    if (longest > 1600) {
      final scale = 1600 / longest;
      resizedCodec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: (image.width * scale).round(),
        targetHeight: (image.height * scale).round(),
      );
      final resizedFrame = await resizedCodec.getNextFrame();
      resizedImage = resizedFrame.image;
      final data = await resizedImage.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (data != null) {
        bytes = data.buffer.asUint8List();
        final resizedMime = _imageMime(bytes);
        if (resizedMime != null) return _checkedImage(path, resizedMime, bytes);
      }
    }
  } catch (_) {
    // A supported magic header is still useful when the platform decoder cannot
    // decode it; send the original bytes below.
  } finally {
    resizedImage?.dispose();
    resizedCodec?.dispose();
    image?.dispose();
    codec?.dispose();
  }
  return _checkedImage(path, mime, bytes!);
}

_ViewedImage? _checkedImage(String path, String mime, Uint8List bytes) =>
    bytes.length > 8 * 1024 * 1024 ? null : _ViewedImage(path, mime, bytes);

String? _imageMime(Uint8List b) {
  if (b.length >= 8 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4e &&
      b[3] == 0x47 &&
      b[4] == 0x0d &&
      b[5] == 0x0a &&
      b[6] == 0x1a &&
      b[7] == 0x0a) {
    return 'image/png';
  }
  if (b.length >= 3 && b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff) {
    return 'image/jpeg';
  }
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return 'image/webp';
  }
  return null;
}

/// OpenAI's chat completions API, which xAI also speaks.
class OpenAiVoice extends VoiceApi {
  OpenAiVoice({
    required super.key,
    required super.model,
    required super.shell,
    required super.system,
    super.imageReader,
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
    {
      'type': 'function',
      'function': {
        'name': 'view_image',
        'description': VoiceApi.imageToolDescription,
        'parameters': {
          'type': 'object',
          'properties': {
            'path': {
              'type': 'string',
              'description': 'Absolute path in Arch Linux',
            },
          },
          'required': ['path'],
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
      _stripOldImages();
      final choices = answer['choices'];
      final message =
          choices is List && choices.isNotEmpty && choices.first is Map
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
      final attachments = <_ViewedImage>[];
      for (final call in calls.whereType<Map>()) {
        final fn = call['function'];
        var command = '';
        var path = '';
        var name = '';
        try {
          final args = jsonDecode(fn is Map ? '${fn['arguments']}' : '{}');
          if (fn is Map && fn['name'] is String) name = fn['name'] as String;
          if (args is Map) {
            if (args['command'] is String) command = args['command'] as String;
            if (args['path'] is String) path = args['path'] as String;
          }
        } catch (_) {}
        String output;
        if (name == 'view_image') {
          onTool?.call('view_image $path');
          final image = path.isEmpty
              ? null
              : await _readImage(imageReader, path);
          if (image == null) {
            output =
                'error: could not read a supported image under 8 MB at $path';
          } else {
            attachments.add(image);
            output = 'image attached below';
          }
        } else {
          onTool?.call(command);
          output = command.isEmpty
              ? 'error: no command given'
              : await shell(command);
        }
        _messages.add({
          'role': 'tool',
          'tool_call_id': call['id'],
          'content': output,
        });
      }
      for (final image in attachments) {
        _messages.add({
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Image from view_image ${image.path}'},
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:${image.mime};base64,${base64Encode(image.bytes)}',
              },
            },
          ],
        });
      }
    }
    return '';
  }

  void _stripOldImages() {
    for (final message in _messages) {
      final content = message['content'];
      if (content is List &&
          content.any((p) => p is Map && p['type'] == 'image_url')) {
        final first = content.whereType<Map>().firstWhere(
          (p) => p['type'] == 'text',
          orElse: () => {},
        );
        final text = first['text'] is String
            ? first['text'] as String
            : 'image';
        message['content'] =
            '[${text.replaceFirst('Image from view_image ', 'image ')} was shown earlier]';
      }
    }
  }
}

/// Google's Gemini API (generateContent).
class GeminiVoice extends VoiceApi {
  GeminiVoice({
    required super.key,
    required super.model,
    required super.shell,
    required super.system,
    super.imageReader,
    super.post,
  });

  final List<Map<String, Object?>> _contents = [];
  final Map<Map<String, Object?>, String> _imagePaths = {};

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
      final answer = await post(
        url,
        {'x-goog-api-key': key},
        {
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
                      'command': {
                        'type': 'STRING',
                        'description': 'The bash command',
                      },
                    },
                    'required': ['command'],
                  },
                },
                {
                  'name': 'view_image',
                  'description': VoiceApi.imageToolDescription,
                  'parameters': {
                    'type': 'OBJECT',
                    'properties': {
                      'path': {
                        'type': 'STRING',
                        'description': 'Absolute path in Arch Linux',
                      },
                    },
                    'required': ['path'],
                  },
                },
              ],
            },
          ],
        },
      );
      _stripOldImages();
      final candidates = answer['candidates'];
      final content =
          candidates is List && candidates.isNotEmpty && candidates.first is Map
          ? ((candidates.first as Map)['content'] as Map?)
                ?.cast<String, Object?>()
          : null;
      if (content == null) {
        final feedback = answer['promptFeedback'];
        throw VoiceApiError(
          'Gemini gave no answer${feedback is Map ? ' (${feedback['blockReason']})' : ''}',
        );
      }
      // Sent back exactly as received: Gemini needs its thought signatures.
      _contents.add({...content, 'role': 'model'});
      final parts =
          (content['parts'] as List?)?.whereType<Map>().toList() ?? const [];
      final calls = [
        for (final p in parts)
          if (p['functionCall'] is Map) p['functionCall'] as Map,
      ];
      if (calls.isEmpty || step == VoiceApi.maxSteps) {
        return [
          for (final p in parts)
            if (p['text'] is String && p['thought'] != true)
              p['text'] as String,
        ].join(' ').trim();
      }
      final responses = <Map<String, Object?>>[];
      for (final call in calls) {
        final args = call['args'];
        final command = args is Map && args['command'] is String
            ? args['command'] as String
            : '';
        final path = args is Map && args['path'] is String
            ? args['path'] as String
            : '';
        final isImage = call['name'] == 'view_image';
        onTool?.call(isImage ? 'view_image $path' : command);
        final image = isImage && path.isNotEmpty
            ? await _readImage(imageReader, path)
            : null;
        final output = isImage
            ? (image == null
                  ? 'error: could not read a supported image under 8 MB at $path'
                  : 'image attached below')
            : (command.isEmpty
                  ? 'error: no command given'
                  : await shell(command));
        responses.add({
          'functionResponse': {
            'name': call['name'] ?? 'shell',
            if (call['id'] != null) 'id': call['id'],
            'response': {'output': output},
          },
        });
        if (image != null) {
          final inlineData = <String, Object?>{
            'inlineData': {
              'mimeType': image.mime,
              'data': base64Encode(image.bytes),
            },
          };
          responses.add(inlineData);
          _imagePaths[inlineData] = path;
        }
      }
      final responseContent = <String, Object?>{
        'role': 'user',
        'parts': responses,
      };
      _contents.add(responseContent);
    }
    return '';
  }

  void _stripOldImages() {
    for (final content in _contents) {
      final parts = content['parts'];
      if (parts is List) {
        for (var i = 0; i < parts.length; i++) {
          final part = parts[i];
          if (part is Map && part['inlineData'] is Map) {
            final path = _imagePaths[part];
            parts[i] = {
              'text':
                  '[image ${path ?? 'at an unknown path'} was shown earlier]',
            };
          }
        }
      }
    }
  }
}
