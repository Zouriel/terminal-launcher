import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A request the fake server received.
class SeenRequest {
  SeenRequest(this.method, this.path, this.headers, this.body);
  final String method;
  final String path;
  final Map<String, String> headers;
  final Map<String, Object?>? body;
}

/// One scripted answer: a status, and either a JSON body or SSE chunks written
/// with optional pauses (a [Duration] in [sse] waits, a [Completer] waits for it).
class FakeReply {
  FakeReply.sse(this.sse, {this.status = 200, this.headers = const {}})
    : json = null;
  FakeReply.json(this.json, {this.status = 200, this.headers = const {}})
    : sse = null;
  final int status;
  final Map<String, String> headers;
  final List<Object>? sse;
  final Object? json;
}

/// A local HTTP server on 127.0.0.1 that replays [replies] in order and records
/// every request.
class FakeApiServer {
  FakeApiServer._(this._server);

  static Future<FakeApiServer> start() async {
    final s = FakeApiServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    s._server.listen(s._handle);
    return s;
  }

  final HttpServer _server;
  final replies = <FakeReply>[];
  final requests = <SeenRequest>[];

  /// Completes when the server has written all chunks of a reply.
  final written = StreamController<int>.broadcast();

  String get base => 'http://127.0.0.1:${_server.port}';

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final text = await utf8.decoder.bind(req).join();
    Map<String, Object?>? body;
    try {
      final v = jsonDecode(text);
      if (v is Map) body = v.cast<String, Object?>();
    } catch (_) {}
    final headers = <String, String>{};
    req.headers.forEach((k, v) => headers[k] = v.join(','));
    requests.add(SeenRequest(req.method, req.uri.path, headers, body));
    final res = req.response;
    if (replies.isEmpty) {
      res.statusCode = 500;
      res.write('{"error":{"type":"api_error","message":"no scripted reply"}}');
      await res.close();
      return;
    }
    final r = replies.removeAt(0);
    res.statusCode = r.status;
    r.headers.forEach(res.headers.set);
    try {
      if (r.sse != null) {
        res.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        res.bufferOutput = false;
        for (final part in r.sse!) {
          if (part is Duration) {
            await Future<void>.delayed(part);
          } else if (part is Completer) {
            await part.future;
          } else {
            res.write(part);
            await res.flush();
          }
        }
      } else {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode(r.json));
      }
      await res.close();
    } catch (_) {
      // The client went away (stop()).
    }
    written.add(requests.length);
  }
}

/// One SSE event as the server writes it.
String sse(String event, Map<String, Object?> data) =>
    'event: $event\ndata: ${jsonEncode(data)}\n\n';

/// An OpenAI-style SSE chunk (no event name).
String chunk(Object data) =>
    'data: ${data is String ? data : jsonEncode(data)}\n\n';

// ------------------------------------------------ recorded Anthropic streams

Map<String, Object?> _start(String id) => {
  'type': 'message_start',
  'message': {
    'id': id,
    'type': 'message',
    'role': 'assistant',
    'model': 'claude-opus-5-5',
    'content': [],
    'stop_reason': null,
    'stop_sequence': null,
    'usage': {
      'input_tokens': 412,
      'cache_creation_input_tokens': 0,
      'cache_read_input_tokens': 2310,
      'output_tokens': 4,
    },
  },
};

const signature1 = 'EpcCCkYICxgCKkBsig-one-AAAA';
const signature2 = 'EpcCCkYICxgCKkBsig-two-BBBB';

List<Object> _thinking(int index, String signature) => [
  sse('content_block_start', {
    'type': 'content_block_start',
    'index': index,
    'content_block': {'type': 'thinking', 'thinking': '', 'signature': ''},
  }),
  sse('content_block_delta', {
    'type': 'content_block_delta',
    'index': index,
    'delta': {'type': 'signature_delta', 'signature': signature},
  }),
  sse('content_block_stop', {'type': 'content_block_stop', 'index': index}),
];

List<Object> _text(int index, List<Object> pieces) => [
  sse('content_block_start', {
    'type': 'content_block_start',
    'index': index,
    'content_block': {'type': 'text', 'text': ''},
  }),
  for (final p in pieces)
    p is String
        ? sse('content_block_delta', {
            'type': 'content_block_delta',
            'index': index,
            'delta': {'type': 'text_delta', 'text': p},
          })
        : p,
  sse('content_block_stop', {'type': 'content_block_stop', 'index': index}),
];

List<Object> _end(String stopReason, {Map<String, Object?>? details}) => [
  sse('message_delta', {
    'type': 'message_delta',
    'delta': {
      'stop_reason': stopReason,
      'stop_sequence': null,
      'stop_details': ?details,
    },
    'usage': {'output_tokens': 57},
  }),
  sse('message_stop', {'type': 'message_stop'}),
];

/// A plain answer: thinking (signature only), then text in pieces. [pieces]
/// may hold [Duration]s / [Completer]s to pause between them.
List<Object> anthropicAnswer(List<Object> pieces, {String stop = 'end_turn'}) =>
    [
      sse('message_start', _start('msg_01A')),
      ..._thinking(0, signature2),
      'event: ping\ndata: {"type": "ping"}\n\n',
      ..._text(1, pieces),
      ..._end(stop),
    ];

/// Thinking, a short preamble, then a bash call whose input streams in pieces.
List<Object> anthropicToolCall(
  String command, {
  String id = 'toolu_01Bash',
  String stop = 'tool_use',
  String name = 'bash',
  Map<String, Object?>? input,
}) {
  final json = jsonEncode(input ?? {'command': command});
  final cut = json.length ~/ 2;
  return [
    sse('message_start', _start('msg_01T')),
    ..._thinking(0, signature1),
    ..._text(1, ['Checking.']),
    sse('content_block_start', {
      'type': 'content_block_start',
      'index': 2,
      'content_block': {
        'type': 'tool_use',
        'id': id,
        'name': name,
        'input': {},
      },
    }),
    sse('content_block_delta', {
      'type': 'content_block_delta',
      'index': 2,
      'delta': {'type': 'input_json_delta', 'partial_json': ''},
    }),
    sse('content_block_delta', {
      'type': 'content_block_delta',
      'index': 2,
      'delta': {
        'type': 'input_json_delta',
        'partial_json': json.substring(0, cut),
      },
    }),
    sse('content_block_delta', {
      'type': 'content_block_delta',
      'index': 2,
      'delta': {
        'type': 'input_json_delta',
        'partial_json': json.substring(cut),
      },
    }),
    sse('content_block_stop', {'type': 'content_block_stop', 'index': 2}),
    ..._end(stop),
  ];
}

/// A safety refusal before any output.
List<Object> anthropicRefusal() => [
  sse('message_start', _start('msg_01R')),
  ..._end(
    'refusal',
    details: {'type': 'refusal', 'category': 'cyber', 'explanation': null},
  ),
];

/// An overloaded error in the middle of the stream.
List<Object> anthropicOverloadedMidStream() => [
  sse('message_start', _start('msg_01O')),
  sse('error', {
    'type': 'error',
    'error': {'type': 'overloaded_error', 'message': 'Overloaded'},
  }),
];

Map<String, Object?> anthropicError(String type, String message) => {
  'type': 'error',
  'error': {'type': type, 'message': message},
};

// ------------------------------------------------- recorded OpenAI streams

Map<String, Object?> _oaChunk(Map<String, Object?> delta, {String? finish}) => {
  'id': 'chatcmpl-1',
  'object': 'chat.completion.chunk',
  'created': 1765400000,
  'model': 'gpt-5',
  'choices': [
    {'index': 0, 'delta': delta, 'finish_reason': finish},
  ],
};

List<Object> openAiAnswer(List<Object> pieces, {String finish = 'stop'}) => [
  chunk(_oaChunk({'role': 'assistant', 'content': ''})),
  for (final p in pieces) p is String ? chunk(_oaChunk({'content': p})) : p,
  chunk(_oaChunk({}, finish: finish)),
  chunk('[DONE]'),
];

List<Object> openAiToolCall(
  String command, {
  String id = 'call_abc',
  String name = 'bash',
  Map<String, Object?>? input,
}) {
  final args = jsonEncode(input ?? {'command': command});
  final cut = args.length ~/ 2;
  return [
    chunk(
      _oaChunk({
        'role': 'assistant',
        'content': null,
        'tool_calls': [
          {
            'index': 0,
            'id': id,
            'type': 'function',
            'function': {'name': name, 'arguments': ''},
          },
        ],
      }),
    ),
    chunk(
      _oaChunk({
        'tool_calls': [
          {
            'index': 0,
            'function': {'arguments': args.substring(0, cut)},
          },
        ],
      }),
    ),
    chunk(
      _oaChunk({
        'tool_calls': [
          {
            'index': 0,
            'function': {'arguments': args.substring(cut)},
          },
        ],
      }),
    ),
    chunk(_oaChunk({}, finish: 'tool_calls')),
    chunk('[DONE]'),
  ];
}
