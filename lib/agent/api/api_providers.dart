import 'dart:async';
import 'dart:convert';

import 'api_agent.dart' show ApiAgentConfig, apiSupportsFast, apiSystemParts;
import 'api_http.dart';
import 'api_labels.dart';
import 'api_thinking.dart';

/// Provider adapters behind one interface: each one turns the conversation
/// (kept in its own wire format) into a streaming request and the stream into
/// [ApiStreamEvent]s, ending with one [ApiRound].

/// Why a model reply ended, in provider-neutral words.
enum ApiStop {
  /// It answered.
  end,

  /// It wants tools run.
  toolUse,

  /// It hit the output length limit.
  maxTokens,

  /// It declined (a safety refusal or content filter).
  refusal,

  /// The server paused a long turn; sending the conversation back continues it.
  pause,
}

sealed class ApiStreamEvent {
  const ApiStreamEvent();
}

/// The server started answering (headers and the first event are in).
class ApiStarted extends ApiStreamEvent {
  const ApiStarted();
}

/// A piece of the visible answer.
class ApiDelta extends ApiStreamEvent {
  const ApiDelta(this.text);
  final String text;
}

/// One tool call the model asked for. [error] is set when its input was not
/// valid (the call is answered with that error instead of being run).
class ApiToolCall {
  ApiToolCall({
    required this.id,
    required this.name,
    required this.input,
    this.error,
  });
  final String id;
  final String name;
  final Map<String, Object?> input;
  final String? error;

  String get command =>
      input['command'] is String ? input['command'] as String : '';

  /// The optional timeout, in seconds.
  int? get timeout {
    final t = input['timeout'];
    if (t is num) return t.round();
    if (t is String) return int.tryParse(t);
    return null;
  }
}

/// The end of one model reply.
class ApiRound extends ApiStreamEvent {
  ApiRound({
    required this.text,
    required this.calls,
    required this.stop,
    required this.message,
    this.detail = '',
  });

  /// The visible text it wrote this round.
  final String text;
  final List<ApiToolCall> calls;
  final ApiStop stop;

  /// The assistant message to append to the conversation, in the provider's
  /// format (null when there is nothing worth keeping).
  final Map<String, Object?>? message;

  /// Extra words for the user (a refusal's category).
  final String detail;
}

/// A finished tool call: what it printed, and whether it failed to run.
class ApiToolResult {
  const ApiToolResult(
    this.call,
    this.output, {
    this.isError = false,
    this.image,
  });
  final ApiToolCall call;
  final String output;
  final bool isError;
  final ApiToolImage? image;
}

class ApiToolImage {
  const ApiToolImage({
    required this.path,
    required this.mime,
    required this.base64,
  });
  final String path;
  final String mime;
  final String base64;
}

const apiBashDescription =
    'Run a bash command in Arch Linux on the user\'s Android phone and get what it '
    'printed (stdout and stderr; the exit code when not 0). The `phone` command '
    'reaches the phone: `phone help` lists everything (phone ask, phone show, '
    'phone screenshot, ...). Long output is cut to its end. To see a screenshot, run '
    '`phone screenshot <absolute path>` then call `view_image` with that path. To wait '
    'for something on screen, `phone screen watch --until-change|--until-text X` blocks '
    'until it happens and prints a frame path (`--sheet 6` adds a contact sheet for '
    'motion); give this tool a timeout above the watch\'s --timeout.';

const apiViewImageDescription =
    'View an image at an absolute path in Arch Linux, including a screenshot made '
    'with `phone screenshot <path>`. Use this for any photo or file the owner wants inspected.';

const _bashSchema = {
  'type': 'object',
  'properties': {
    'command': {'type': 'string', 'description': 'The bash command to run.'},
    'timeout': {
      'type': 'integer',
      'description': 'Seconds to wait for it (default 120, at most 600).',
    },
  },
  'required': ['command'],
};

const _viewImageSchema = {
  'type': 'object',
  'properties': {
    'path': {
      'type': 'string',
      'description': 'Absolute path to the image in Arch Linux.',
    },
  },
  'required': ['path'],
};

abstract class ApiProvider {
  ApiProvider(this.config, this.system);

  factory ApiProvider.of(ApiAgentConfig config, String system) =>
      config.provider == 'anthropic'
      ? AnthropicProvider(config, system)
      : ChatCompletionsProvider(config, system);

  final ApiAgentConfig config;

  /// The system prompt (replaced between turns when the user's files change).
  String system;

  /// Fast mode, where the provider and model have it ([apiSupportsFast]);
  /// turned off after a rate limit.
  bool get fast => false;
  set fast(bool on) {}

  /// The user's turn: [text], and [images] sent with it (the model sees them).
  Map<String, Object?> userMessage(
    String text, {
    List<ApiToolImage> images = const [],
  });

  /// Streams one reply to [history]. Errors: [ApiHttpError], [ApiNetError], [ApiAborted].
  Stream<ApiStreamEvent> reply(
    ApiConnection conn,
    List<Map<String, Object?>> history,
  );

  /// The messages that carry [results] (appended after the round's assistant message).
  List<Map<String, Object?>> toolResults(List<ApiToolResult> results);

  /// Shrinks the conversation before [keepFrom]: old tool outputs are replaced by
  /// a short note. Also drops whatever the provider can't keep after an edit.
  void compact(List<Map<String, Object?>> history, int keepFrom);

  void compactImages(List<Map<String, Object?>> history);

  /// Keeps only the last [keep] images in [history] (user photos and
  /// view_image results alike): each older one becomes a short
  /// [droppedImageNote] (the file stays on disk for view_image). Runs before
  /// every request, so a long turn of screenshots doesn't resend them all.
  void limitImages(List<Map<String, Object?>> history, int keep) {
    var total = 0;
    for (final m in history) {
      if (m['content'] case final List content) {
        for (final b in content) {
          total += _imagesIn(b);
        }
      }
    }
    var drop = total - (keep < 0 ? 0 : keep);
    for (var i = 0; i < history.length && drop > 0; i++) {
      final m = history[i];
      final content = m['content'];
      if (content is! List || !content.any((b) => _imagesIn(b) > 0)) continue;
      final out = <Object?>[];
      for (final b in content) {
        final n = _imagesIn(b);
        if (drop <= 0 || n == 0 || b is! Map) {
          out.add(b);
          continue;
        }
        drop -= n;
        if (b['type'] == 'tool_result') {
          final path = _imagePath(b['content']);
          out.add({...b, 'content': droppedImageNote(path)});
          continue;
        }
        // A user's image: its "image <path>" line goes with it.
        String? path;
        final before = out.isEmpty ? null : out.last;
        if (before is Map &&
            before['type'] == 'text' &&
            '${before['text']}'.startsWith('image ')) {
          path = '${before['text']}'.substring(6);
          out.removeLast();
        }
        out.add({'type': 'text', 'text': droppedImageNote(path)});
      }
      history[i] = {...m, 'content': _flatten(out)};
    }
  }

  /// [content] as the provider sends it once its images are gone.
  Object? _flatten(List<Object?> content) => content;

  /// One tiny request: null when it works, else a short reason.
  Future<String?> test(ApiConnection conn);

  String scrub(String s) => apiScrub(s, config.apiKey);
}

const droppedOutput = '[old output dropped to keep the conversation short]';

/// What an image the user sent becomes once its turn is over.
const _shownEarlier = '[the image above was shown earlier]';

/// What a `view_image` result says besides `image <path>` (the screenshot
/// line), sent as text after the picture; null when nothing.
String? _imageExtra(ApiToolResult r) {
  final i = r.output.indexOf('\n');
  if (i < 0) return null;
  final extra = r.output.substring(i + 1).trim();
  return extra.isEmpty ? null : extra;
}

/// What an image becomes once newer ones push it out of the conversation.
String droppedImageNote(String? path) => path == null || path.isEmpty
    ? '[earlier screenshot dropped]'
    : '[earlier screenshot $path dropped]';

/// Images carried by one content block (a tool result may hold one).
int _imagesIn(Object? block) {
  if (block is! Map) return 0;
  final type = block['type'];
  if (type == 'image' || type == 'image_url') return 1;
  if (type == 'tool_result' && block['content'] is List) {
    return (block['content'] as List).fold<int>(0, (n, b) => n + _imagesIn(b));
  }
  return 0;
}

/// The path in an `image <path>` text block of [content].
String? _imagePath(Object? content) {
  if (content is! List) return null;
  for (final b in content) {
    if (b is Map &&
        b['type'] == 'text' &&
        '${b['text']}'.startsWith('image ')) {
      return '${b['text']}'.substring(6);
    }
  }
  return null;
}

String? _imageNote(Object? content) {
  if (content is! List) return null;
  for (final block in content) {
    if (block is Map &&
        block['type'] == 'text' &&
        block['text'] is String &&
        (block['text'] as String).startsWith('image ')) {
      return '[${block['text']} was shown earlier]';
    }
  }
  return null;
}

// ---------------------------------------------------------------- Anthropic

/// The Anthropic Messages API, streamed.
class AnthropicProvider extends ApiProvider {
  AnthropicProvider(super.config, super.system)
    : _fast =
          config.fast &&
          apiSupportsFast(config.provider, config.effectiveModel);

  static const version = '2023-06-01';
  static const fallbackBeta = 'server-side-fallback-2026-07-01';
  static const maxTokens = 32000;

  /// Models that take adaptive thinking, output_config.effort and server-side
  /// fallbacks (older ones get a plain request).
  static bool modern(String model) =>
      !RegExp(r'^claude-(3|haiku-4|sonnet-4-[0-5]|opus-4-[0-5])')
          .hasMatch(model);

  static const _fallbackModels = {
    'claude-opus-5-5',
    'claude-opus-5',
    'claude-sonnet-5-5',
    'claude-fable-5-2',
    'claude-fable-5-1',
  };

  bool _fast;
  @override
  bool get fast => _fast;
  @override
  set fast(bool on) => _fast = on;

  String get base => apiTrimBase(config.effectiveBaseUrl);

  /// The real Anthropic endpoint (not a proxy): only it gets the extras that a
  /// proxy may refuse (server-side fallbacks, eager tool input streaming).
  bool get official => Uri.tryParse(base)?.host == 'api.anthropic.com';

  /// Server-side refusal fallback ("default" routing), on by default where offered.
  bool get fallbacks {
    if (!official) return false;
    final m = config.effectiveModel;
    return _fallbackModels.any((f) => m == f || m.startsWith('$f-'));
  }

  String get effort {
    final e = config.effort.trim().toLowerCase();
    return const {'low', 'medium', 'high', 'xhigh', 'max'}.contains(e)
        ? e
        : 'low';
  }

  Map<String, String> get headers => {
    'x-api-key': config.apiKey,
    'anthropic-version': version,
    if (fallbacks) 'anthropic-beta': fallbackBeta,
  };

  Map<String, Object?> body(List<Map<String, Object?>> history) {
    final model = config.effectiveModel;
    final modernModel = modern(model);
    return {
      'model': model,
      'max_tokens': maxTokens,
      'stream': true,
      // Stable prefix, cached: tools, then the system prompt.
      'tools': [
        {
          'name': 'bash',
          'description': apiBashDescription,
          'input_schema': _bashSchema,
          if (official) 'eager_input_streaming': true,
        },
        {
          'name': apiScreenLabelsTool,
          'description': apiScreenLabelsDescription,
          'input_schema': apiScreenLabelsSchema,
        },
        {
          'name': apiScreenActTool,
          'description': apiScreenActDescription,
          'input_schema': apiScreenActSchema,
        },
        {
          'name': 'view_image',
          'description': apiViewImageDescription,
          'input_schema': _viewImageSchema,
          // The tools cache breakpoint must stay on the last tool.
          'cache_control': {'type': 'ephemeral'},
        },
      ],
      // The stable block, then the user's files: each cached, so a change in
      // the files keeps the stable block's cache. Breakpoints: tools, these
      // (at most 2) and the last message: at most 4, the API's limit.
      'system': [
        for (final part in apiSystemParts(system))
          {
            'type': 'text',
            'text': part,
            'cache_control': {'type': 'ephemeral'},
          },
      ],
      if (modernModel) 'thinking': {'type': 'adaptive'},
      if (modernModel) 'output_config': {'effort': effort},
      if (_fast) 'speed': 'fast',
      if (fallbacks && modernModel) 'fallbacks': 'default',
      'messages': _withCacheMark(history),
    };
  }

  /// [history] with a cache breakpoint on the last block, so the next request in
  /// a tool loop reads the conversation so far from the cache. The stored
  /// conversation is not changed.
  static List<Map<String, Object?>> _withCacheMark(
    List<Map<String, Object?>> history,
  ) {
    if (history.isEmpty) return history;
    final last = history.last;
    final content = last['content'];
    final blocks = content is List
        ? <Object?>[
            for (final b in content)
              b is Map ? Map<String, Object?>.from(b) : b,
          ]
        : <Object?>[
            <String, Object?>{'type': 'text', 'text': '$content'},
          ];
    if (blocks.isNotEmpty && blocks.last is Map) {
      (blocks.last as Map)['cache_control'] = {'type': 'ephemeral'};
    }
    return [
      ...history.sublist(0, history.length - 1),
      {...last, 'content': blocks},
    ];
  }

  @override
  Map<String, Object?> userMessage(
    String text, {
    List<ApiToolImage> images = const [],
  }) => {
    'role': 'user',
    'content': [
      // Images first, then the words about them (Anthropic's advice).
      for (final image in images) ...[
        {'type': 'text', 'text': 'image ${image.path}'},
        {
          'type': 'image',
          'source': {
            'type': 'base64',
            'media_type': image.mime,
            'data': image.base64,
          },
        },
      ],
      {'type': 'text', 'text': text},
    ],
  };

  @override
  List<Map<String, Object?>> toolResults(List<ApiToolResult> results) => [
    {
      'role': 'user',
      'content': [
        for (final r in results)
          {
            'type': 'tool_result',
            'tool_use_id': r.call.id,
            'content': r.image == null
                ? r.output
                : [
                    {'type': 'text', 'text': 'image ${r.image!.path}'},
                    {
                      'type': 'image',
                      'source': {
                        'type': 'base64',
                        'media_type': r.image!.mime,
                        'data': r.image!.base64,
                      },
                    },
                    if (_imageExtra(r) case final extra?)
                      {'type': 'text', 'text': extra},
                  ],
            if (r.isError) 'is_error': true,
          },
      ],
    },
  ];

  @override
  Stream<ApiStreamEvent> reply(
    ApiConnection conn,
    List<Map<String, Object?>> history,
  ) async* {
    final url = Uri.parse('$base/v1/messages');
    final res = await conn.send('POST', url, headers, body(history));
    if (res.statusCode != 200)
      throw await apiErrorFrom(conn, res, config.apiKey);
    yield const ApiStarted();
    final blocks = <int, Map<String, Object?>>{};
    final json = <int, StringBuffer>{};
    var stopReason = '';
    var detail = '';
    var stopped = false;
    await for (final e in parseSse(conn.lines(res))) {
      final d = e.json;
      if (d == null) continue; // a malformed line: skip it
      switch (d['type']) {
        case 'content_block_start':
          final i = d['index'];
          final b = d['content_block'];
          if (i is int && b is Map) {
            blocks[i] = jsonDecode(jsonEncode(b)) as Map<String, Object?>;
            final text = blocks[i]!['type'] == 'text'
                ? blocks[i]!['text']
                : null;
            if (text is String && text.isNotEmpty) yield ApiDelta(text);
          }
        case 'content_block_delta':
          final i = d['index'];
          final delta = d['delta'];
          final b = blocks[i];
          if (b == null || delta is! Map) continue;
          switch (delta['type']) {
            case 'text_delta':
              final t = '${delta['text'] ?? ''}';
              b['text'] = '${b['text'] ?? ''}$t';
              if (t.isNotEmpty) yield ApiDelta(t);
            case 'thinking_delta':
              b['thinking'] =
                  '${b['thinking'] ?? ''}${delta['thinking'] ?? ''}';
            case 'signature_delta':
              b['signature'] =
                  '${b['signature'] ?? ''}${delta['signature'] ?? ''}';
            case 'input_json_delta':
              (json[i as int] ??= StringBuffer()).write(
                '${delta['partial_json'] ?? ''}',
              );
          }
        case 'content_block_stop':
          final i = d['index'];
          final b = blocks[i];
          if (b != null && b['type'] == 'tool_use') b['_done'] = true;
        case 'message_delta':
          final delta = d['delta'];
          if (delta is Map) {
            if (delta['stop_reason'] is String)
              stopReason = delta['stop_reason'] as String;
            final sd = delta['stop_details'];
            if (sd is Map && sd['category'] != null)
              detail = '${sd['category']}';
          }
        case 'message_stop':
          stopped = true;
        case 'error':
          final err = d['error'];
          final type = err is Map ? '${err['type'] ?? ''}' : '';
          final message = err is Map ? '${err['message'] ?? ''}' : '';
          throw ApiHttpError(
            type == 'overloaded_error'
                ? 529
                : (type == 'rate_limit_error' ? 429 : 500),
            apiOneLine(scrub(message), 200),
            type: type,
          );
      }
      if (stopped) break;
    }
    if (!stopped && stopReason.isEmpty) {
      throw ApiNetError('the answer ended early (the connection closed)');
    }

    final ordered = [
      for (final k in (blocks.keys.toList()..sort())) blocks[k]!,
    ];
    final calls = <ApiToolCall>[];
    for (final entry in blocks.entries) {
      final b = entry.value;
      if (b['type'] != 'tool_use') continue;
      final raw = json[entry.key]?.toString() ?? '';
      Map<String, Object?> input = b['input'] is Map
          ? (b['input'] as Map).cast<String, Object?>()
          : {};
      String? error;
      if (raw.trim().isNotEmpty) {
        try {
          final v = jsonDecode(raw);
          if (v is Map) {
            input = v.cast<String, Object?>();
          } else {
            error = 'the tool input was not a JSON object';
          }
        } catch (_) {
          error = 'the tool input was not valid JSON (cut short?)';
        }
      }
      if (b['_done'] != true) error ??= 'the tool call was cut short';
      if (error == null &&
          b['name'] == 'bash' &&
          (input['command'] is! String ||
              (input['command'] as String).trim().isEmpty)) {
        error = 'no command given';
      }
      if (error == null &&
          b['name'] == 'view_image' &&
          (input['path'] is! String ||
              (input['path'] as String).trim().isEmpty)) {
        error = 'no image path given';
      }
      b['input'] = input;
      b.remove('_done');
      calls.add(
        ApiToolCall(
          id: '${b['id']}',
          name: '${b['name']}',
          input: input,
          error: error,
        ),
      );
    }
    for (final b in ordered) {
      b.remove('_done');
    }
    final text = [
      for (final b in ordered)
        if (b['type'] == 'text') '${b['text'] ?? ''}',
    ].join('\n\n').trim();
    final stop = switch (stopReason) {
      'tool_use' => ApiStop.toolUse,
      'max_tokens' || 'model_context_window_exceeded' => ApiStop.maxTokens,
      'refusal' => ApiStop.refusal,
      'pause_turn' => ApiStop.pause,
      _ => calls.isNotEmpty ? ApiStop.toolUse : ApiStop.end,
    };
    yield ApiRound(
      text: text,
      calls: calls,
      stop: stop,
      detail: detail,
      message: _assistant(
        ordered,
        keepCalls:
            stop != ApiStop.maxTokens || calls.every((c) => c.error == null),
      ),
    );
  }

  /// The reply as it goes back: every block unchanged (thinking blocks keep their
  /// signatures), except empty text blocks, which the API refuses, and the
  /// blocks a mid-answer fallback makes stale.
  static Map<String, Object?>? _assistant(
    List<Map<String, Object?>> blocks, {
    bool keepCalls = true,
  }) {
    var content = [
      for (final b in blocks)
        if (!(b['type'] == 'text' && '${b['text'] ?? ''}'.isEmpty) &&
            (keepCalls || b['type'] != 'tool_use'))
          b,
    ];
    // After a fallback mid-answer, the model-internal blocks before the last
    // `fallback` block are left out; the fallback block itself stays in place.
    final lastFallback = content.lastIndexWhere((b) => b['type'] == 'fallback');
    if (lastFallback > 0) {
      const keep = {'text', 'fallback'};
      content = [
        for (var i = 0; i < content.length; i++)
          if (i >= lastFallback || keep.contains(content[i]['type']))
            content[i],
      ];
    }
    final visible = content.any(
      (b) =>
          b['type'] != 'thinking' &&
          b['type'] != 'redacted_thinking' &&
          b['type'] != 'fallback',
    );
    if (!visible) return null;
    return {'role': 'assistant', 'content': content};
  }

  @override
  void compact(List<Map<String, Object?>> history, int keepFrom) {
    for (var i = 0; i < history.length; i++) {
      final m = history[i];
      final content = m['content'];
      if (content is! List) continue;
      final out = <Object?>[];
      for (final b in content) {
        if (b is! Map) {
          out.add(b);
          continue;
        }
        // The history is being edited: thinking blocks are only valid in the
        // conversation that produced them, so all of them go (removing every
        // one is allowed; keeping some after an edit is not).
        if (b['type'] == 'thinking' || b['type'] == 'redacted_thinking')
          continue;
        if (i < keepFrom && b['type'] == 'tool_result') {
          final c = b['content'];
          final size = c is String ? c.length : jsonEncode(c).length;
          if (size > droppedOutput.length) {
            out.add({...b, 'content': droppedOutput});
            continue;
          }
        }
        out.add(b);
      }
      history[i] = {...m, 'content': out};
    }
  }

  @override
  void compactImages(List<Map<String, Object?>> history) {
    for (var i = 0; i < history.length; i++) {
      final m = history[i];
      if (m['content'] is! List) continue;
      history[i] = {
        ...m,
        'content': [
          for (final b in m['content'] as List)
            if (b is Map &&
                b['type'] == 'tool_result' &&
                _imageNote(b['content']) != null)
              {...b, 'content': _imageNote(b['content'])}
            // A photo the user sent: its "image <path>" line stays before it.
            else if (b is Map && b['type'] == 'image')
              {'type': 'text', 'text': _shownEarlier}
            else
              b,
        ],
      };
    }
  }

  @override
  Future<String?> test(ApiConnection conn) async {
    final model = config.effectiveModel;
    final url = Uri.parse('$base/v1/models/${Uri.encodeComponent(model)}');
    final res = await conn.send('GET', url, {
      'x-api-key': config.apiKey,
      'anthropic-version': version,
    });
    if (res.statusCode == 200) {
      await conn.text(res);
      return null;
    }
    final e = await apiErrorFrom(conn, res, config.apiKey);
    if (e.status == 404) return 'model $model not found';
    throw e;
  }
}

// ------------------------------------------------- OpenAI chat completions

/// OpenAI Chat Completions, streamed; also any OpenAI-compatible endpoint.
class ChatCompletionsProvider extends ApiProvider {
  ChatCompletionsProvider(super.config, super.system);

  bool get openai => config.provider == 'openai';

  /// Which thinking switch the address has (`other`: none that is known).
  late final ApiThinkingEndpoint endpoint = openai
      ? ApiThinkingEndpoint.other
      : apiThinkingEndpoint(config.effectiveBaseUrl);

  /// The model refused to have its thinking turned off.
  bool _thinkingMandatory = false;

  /// DeepSeek's own API wants the thinking of earlier replies back whenever a
  /// request has tools (ours always do), else it answers 400:
  /// https://api-docs.deepseek.com/guides/thinking_mode. Nobody else gets it.
  bool get _returnsThinking =>
      endpoint == ApiThinkingEndpoint.deepSeek && config.thinking != 'off';

  Uri get url => chatCompletionsUrl(config.effectiveBaseUrl);

  Map<String, String> get headers => {
    if (config.apiKey.isNotEmpty) 'Authorization': 'Bearer ${config.apiKey}',
  };

  static const _tools = [
    {
      'type': 'function',
      'function': {
        'name': 'bash',
        'description': apiBashDescription,
        'parameters': _bashSchema,
      },
    },
    {
      'type': 'function',
      'function': {
        'name': apiScreenLabelsTool,
        'description': apiScreenLabelsDescription,
        'parameters': apiScreenLabelsSchema,
      },
    },
    {
      'type': 'function',
      'function': {
        'name': apiScreenActTool,
        'description': apiScreenActDescription,
        'parameters': apiScreenActSchema,
      },
    },
    {
      'type': 'function',
      'function': {
        'name': 'view_image',
        'description': apiViewImageDescription,
        'parameters': _viewImageSchema,
      },
    },
  ];

  String? get reasoningEffort {
    final e = config.effort.trim().toLowerCase();
    return const {'minimal', 'low', 'medium', 'high'}.contains(e) ? e : null;
  }

  Map<String, Object?> body(List<Map<String, Object?>> history) => {
    'model': config.effectiveModel,
    'stream': true,
    'messages': [
      {'role': 'system', 'content': system},
      ...history,
    ],
    'tools': _tools,
    if (openai && reasoningEffort != null) 'reasoning_effort': reasoningEffort,
    if (openai) 'stream_options': {'include_usage': true},
    ...apiThinkingParams(
      endpoint,
      config.thinking,
      effort: reasoningEffort,
      mandatory: _thinkingMandatory,
    ),
  };

  @override
  Map<String, Object?> userMessage(
    String text, {
    List<ApiToolImage> images = const [],
  }) => {
    'role': 'user',
    'content': images.isEmpty
        ? text
        : [
            {'type': 'text', 'text': text},
            for (final image in images) ...[
              {'type': 'text', 'text': 'image ${image.path}'},
              {
                'type': 'image_url',
                'image_url': {
                  'url': 'data:${image.mime};base64,${image.base64}',
                },
              },
            ],
          ],
  };

  @override
  List<Map<String, Object?>> toolResults(List<ApiToolResult> results) => [
    for (final r in results)
      {
        'role': 'tool',
        'tool_call_id': r.call.id,
        'content': r.image == null ? r.output : 'image attached below',
      },
    for (final r in results.where((r) => r.image != null))
      {
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'image ${r.image!.path}'},
          {
            'type': 'image_url',
            'image_url': {
              'url': 'data:${r.image!.mime};base64,${r.image!.base64}',
            },
          },
          if (_imageExtra(r) case final extra?) {'type': 'text', 'text': extra},
        ],
      },
  ];

  @override
  Stream<ApiStreamEvent> reply(
    ApiConnection conn,
    List<Map<String, Object?>> history,
  ) async* {
    var res = await conn.send('POST', url, headers, body(history));
    if (res.statusCode != 200) {
      final e = await apiErrorFrom(conn, res, config.apiKey);
      // Some models can't stop thinking and refuse the switch: ask again, only
      // for the thinking not to be sent back.
      if (e.status != 400 ||
          _thinkingMandatory ||
          endpoint != ApiThinkingEndpoint.openRouter ||
          config.thinking != 'off' ||
          !e.message.toLowerCase().contains('reasoning')) {
        throw e;
      }
      _thinkingMandatory = true;
      res = await conn.send('POST', url, headers, body(history));
      if (res.statusCode != 200)
        throw await apiErrorFrom(conn, res, config.apiKey);
    }
    yield const ApiStarted();
    final text = StringBuffer();
    final thinking = StringBuffer();
    final refusal = StringBuffer();
    final calls = <int, Map<String, Object?>>{};
    final args = <int, StringBuffer>{};
    var finish = '';
    var done = false;
    await for (final e in parseSse(conn.lines(res))) {
      if (e.data.trim() == '[DONE]') {
        done = true;
        break;
      }
      final d = e.json;
      if (d == null) continue; // a malformed line: skip it
      final err = d['error'];
      if (err != null) {
        final message = err is Map ? '${err['message'] ?? ''}' : '$err';
        final code = err is Map ? err['code'] : null;
        throw ApiHttpError(
          code is int ? code : 500,
          apiOneLine(scrub(message), 200),
        );
      }
      final choices = d['choices'];
      if (choices is! List || choices.isEmpty || choices.first is! Map)
        continue;
      final choice = choices.first as Map;
      final delta = choice['delta'];
      if (delta is Map) {
        final c = delta['content'];
        if (c is String && c.isNotEmpty) {
          text.write(c);
          yield ApiDelta(c);
        }
        // The model's thinking (`reasoning`, `reasoning_details`,
        // `reasoning_content`) is never part of the answer.
        final t = delta['reasoning_content'];
        if (_returnsThinking && t is String) thinking.write(t);
        final r = delta['refusal'];
        if (r is String) refusal.write(r);
        final tc = delta['tool_calls'];
        if (tc is List) {
          for (final t in tc.whereType<Map>()) {
            var i = t['index'] is int ? t['index'] as int : -1;
            if (i < 0) {
              // Servers that leave out the index send each call whole.
              i = calls.length;
            }
            final call = calls[i] ??= {'id': '', 'name': ''};
            if (t['id'] is String && (t['id'] as String).isNotEmpty)
              call['id'] = t['id'];
            final fn = t['function'];
            if (fn is Map) {
              if (fn['name'] is String && (fn['name'] as String).isNotEmpty)
                call['name'] = fn['name'];
              final a = fn['arguments'];
              if (a is String) {
                (args[i] ??= StringBuffer()).write(a);
              } else if (a is Map) {
                (args[i] ??= StringBuffer()).write(jsonEncode(a));
              }
            }
          }
        }
      }
      if (choice['finish_reason'] is String)
        finish = choice['finish_reason'] as String;
    }
    if (!done && finish.isEmpty)
      throw ApiNetError('the answer ended early (the connection closed)');

    final parsed = <ApiToolCall>[];
    final wire = <Map<String, Object?>>[];
    for (final i in calls.keys.toList()..sort()) {
      final c = calls[i]!;
      final raw = args[i]?.toString() ?? '';
      var id = '${c['id']}';
      if (id.isEmpty) id = 'call_$i';
      Map<String, Object?> input = {};
      String? error;
      try {
        final v = raw.trim().isEmpty ? <String, Object?>{} : jsonDecode(raw);
        if (v is Map) {
          input = v.cast<String, Object?>();
        } else {
          error = 'the tool input was not a JSON object';
        }
      } catch (_) {
        error = 'the tool input was not valid JSON (cut short?)';
      }
      if (error == null &&
          c['name'] == 'bash' &&
          (input['command'] is! String ||
              (input['command'] as String).trim().isEmpty)) {
        error = 'no command given';
      }
      if (error == null &&
          c['name'] == 'view_image' &&
          (input['path'] is! String ||
              (input['path'] as String).trim().isEmpty)) {
        error = 'no image path given';
      }
      parsed.add(
        ApiToolCall(id: id, name: '${c['name']}', input: input, error: error),
      );
      wire.add({
        'id': id,
        'type': 'function',
        'function': {'name': c['name'], 'arguments': raw.isEmpty ? '{}' : raw},
      });
    }
    final stop = refusal.isNotEmpty || finish == 'content_filter'
        ? ApiStop.refusal
        : switch (finish) {
            'length' => ApiStop.maxTokens,
            'tool_calls' || 'function_call' => ApiStop.toolUse,
            _ => parsed.isNotEmpty ? ApiStop.toolUse : ApiStop.end,
          };
    final words = text.toString().trim();
    final keepCalls = stop != ApiStop.maxTokens && stop != ApiStop.refusal;
    yield ApiRound(
      text: words,
      calls: keepCalls ? parsed : const [],
      stop: stop,
      detail: apiOneLine(refusal.toString(), 160),
      message: words.isEmpty && (!keepCalls || wire.isEmpty)
          ? null
          : {
              'role': 'assistant',
              'content': words.isEmpty ? null : words,
              if (thinking.isNotEmpty) 'reasoning_content': thinking.toString(),
              if (keepCalls && wire.isNotEmpty) 'tool_calls': wire,
            },
    );
  }

  @override
  void compact(List<Map<String, Object?>> history, int keepFrom) {
    for (var i = 0; i < keepFrom && i < history.length; i++) {
      final m = history[i];
      if (m['role'] == 'tool' &&
          '${m['content']}'.length > droppedOutput.length) {
        history[i] = {...m, 'content': droppedOutput};
      }
    }
  }

  /// Text-only content goes back to a plain string (what every
  /// OpenAI-compatible server takes).
  @override
  Object? _flatten(List<Object?> content) =>
      content.every((b) => b is Map && b['type'] == 'text')
      ? content.map((b) => (b as Map)['text']).join('\n')
      : content;

  @override
  void compactImages(List<Map<String, Object?>> history) {
    for (var i = 0; i < history.length; i++) {
      final m = history[i];
      final note = m['role'] == 'user' ? _imageNote(m['content']) : null;
      if (note != null &&
          (m['content'] as List).any(
            (b) => b is Map && b['type'] == 'image_url',
          )) {
        final content = m['content'] as List;
        // The user's own turn with a photo keeps its words; a tool's image
        // message becomes the note alone, as before.
        final said = content.any(
          (b) =>
              b is Map &&
              b['type'] == 'text' &&
              !'${b['text']}'.startsWith('image '),
        );
        history[i] = {
          ...m,
          'content': said
              ? [
                  for (final b in content)
                    if (b is Map && b['type'] == 'image_url')
                      {'type': 'text', 'text': _shownEarlier}
                    else
                      b,
                ]
              : note,
        };
      }
    }
  }

  @override
  Future<String?> test(ApiConnection conn) async {
    if (openai) {
      final models = Uri.parse(
        url.toString().replaceFirst(
          RegExp(r'/chat/completions$'),
          '/models/${Uri.encodeComponent(config.effectiveModel)}',
        ),
      );
      final res = await conn.send('GET', models, headers);
      if (res.statusCode == 200) {
        await conn.text(res);
        return null;
      }
      final e = await apiErrorFrom(conn, res, config.apiKey);
      if (e.status == 404) return 'model ${config.effectiveModel} not found';
      throw e;
    }
    // Any OpenAI-compatible server: the smallest possible chat request.
    final res = await conn.send('POST', url, headers, {
      'model': config.effectiveModel,
      'max_tokens': 1,
      'messages': [
        {'role': 'user', 'content': 'hi'},
      ],
    });
    if (res.statusCode == 200) {
      await conn.text(res);
      return null;
    }
    final e = await apiErrorFrom(conn, res, config.apiKey);
    if (e.status == 404)
      return 'not found at ${url.host}${url.path} (check the base URL and model)';
    throw e;
  }
}
