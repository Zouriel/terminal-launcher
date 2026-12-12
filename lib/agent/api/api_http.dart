import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Plumbing shared by the API providers: one streaming HTTP request that can be
/// aborted, a Server-Sent Events parser, base URL handling and error types.
/// Nothing here ever puts the API key into a message.

/// The server answered with an error status.
class ApiHttpError implements Exception {
  ApiHttpError(this.status, this.message, {this.retryAfter, this.type = ''});
  final int status;

  /// The server's own short reason (already one line, key scrubbed by the caller).
  final String message;

  /// The error type the server named (`overloaded_error`, `rate_limit_error`...).
  final String type;
  final Duration? retryAfter;

  /// Worth a short retry: rate limited, overloaded or a server failure.
  bool get retryable => status == 408 || status == 409 || status == 429 || status >= 500;

  @override
  String toString() => 'HTTP $status: $message';
}

/// The server could not be reached, or the connection broke.
class ApiNetError implements Exception {
  ApiNetError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The request was ended by [ApiConnection.abort].
class ApiAborted implements Exception {
  @override
  String toString() => 'stopped';
}

/// One SSE event: its `event:` name ('' when none) and its joined `data:` lines.
class SseEvent {
  const SseEvent(this.event, this.data);
  final String event;
  final String data;

  /// [data] as a JSON object, or null when it isn't one (a malformed line).
  Map<String, Object?>? get json {
    try {
      final v = jsonDecode(data);
      return v is Map ? v.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }
}

/// Splits a text/event-stream body (already split into lines) into events.
/// Comment lines (`:`) and unknown fields are skipped.
Stream<SseEvent> parseSse(Stream<String> lines) async* {
  var event = '';
  final data = StringBuffer();
  var hasData = false;
  await for (final raw in lines) {
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    if (line.isEmpty) {
      if (hasData) yield SseEvent(event, data.toString());
      event = '';
      data.clear();
      hasData = false;
      continue;
    }
    if (line.startsWith(':')) continue;
    final colon = line.indexOf(':');
    final field = colon < 0 ? line : line.substring(0, colon);
    var value = colon < 0 ? '' : line.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    if (field == 'event') {
      event = value;
    } else if (field == 'data') {
      if (hasData) data.write('\n');
      data.write(value);
      hasData = true;
    }
  }
  if (hasData) yield SseEvent(event, data.toString());
}

/// [base] without trailing slashes and without a trailing `/v1` (the adapter
/// adds its own path).
String apiTrimBase(String base) {
  var b = base.trim();
  while (b.endsWith('/')) {
    b = b.substring(0, b.length - 1);
  }
  if (b.endsWith('/v1')) b = b.substring(0, b.length - 3);
  return b;
}

/// The chat completions URL for an OpenAI-compatible [base]: `/v1` is added
/// unless the base already has a version segment (`.../v1`, `.../api/v1`,
/// Gemini's `.../v1beta/openai`); a pasted `/chat/completions` is accepted.
Uri chatCompletionsUrl(String base) {
  var b = base.trim();
  while (b.endsWith('/')) {
    b = b.substring(0, b.length - 1);
  }
  if (b.endsWith('/chat/completions')) b = b.substring(0, b.length - '/chat/completions'.length);
  final uri = Uri.parse(b);
  final versioned = uri.pathSegments.any((s) => RegExp(r'^v\d+').hasMatch(s));
  return Uri.parse(versioned ? '$b/chat/completions' : '$b/v1/chat/completions');
}

/// One line, at most [max] characters.
String apiOneLine(String s, [int max = 160]) {
  final flat = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return flat.length <= max ? flat : '${flat.substring(0, max - 1)}…';
}

/// [text] with every occurrence of [secret] (and of its longer pieces) hidden.
///
/// Short keys (placeholders like `x` or `ollama` for local servers) are not
/// scrubbed: hiding every "x" would wreck the answer, and they hide nothing.
String apiScrub(String text, String secret) {
  if (secret.length < 16) return text;
  var t = text.replaceAll(secret, '[key]');
  // A server may quote part of the key ("sk-ant-...abcd"): hide any run of 12+
  // of its characters too.
  if (secret.length >= 16) {
    for (var i = 0; i + 12 <= secret.length; i += 4) {
      t = t.replaceAll(secret.substring(i, i + 12), '[key]');
    }
  }
  return t;
}

/// One HTTP exchange at a time with a model API, which [abort] ends at once.
class ApiConnection {
  ApiConnection({this.connectTimeout = const Duration(seconds: 20)});

  final Duration connectTimeout;
  HttpClient? _client;
  HttpClientRequest? _request;
  bool _aborted = false;

  bool get aborted => _aborted;

  HttpClient get _http => _client ??= HttpClient()
    ..connectionTimeout = connectTimeout
    ..idleTimeout = const Duration(seconds: 30);

  /// Sends [body] as JSON ([method] POST) or nothing (GET) and returns the
  /// response once its status is known. Errors: [ApiNetError], [ApiAborted].
  Future<HttpClientResponse> send(
    String method,
    Uri url,
    Map<String, String> headers, [
    Object? body,
  ]) async {
    _aborted = false;
    try {
      final req = await _http.openUrl(method, url);
      _request = req;
      if (_aborted) throw ApiAborted();
      headers.forEach(req.headers.set);
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(body)));
      }
      return await req.close();
    } on ApiAborted {
      rethrow;
    } catch (e) {
      if (_aborted) throw ApiAborted();
      throw ApiNetError(_netReason(url, e));
    }
  }

  /// The body's lines as they arrive; a gap longer than [idle] is an error.
  Stream<String> lines(HttpClientResponse res, {Duration idle = const Duration(seconds: 90)}) async* {
    try {
      await for (final l in res.transform(utf8.decoder).transform(const LineSplitter()).timeout(idle)) {
        if (_aborted) throw ApiAborted();
        yield l;
      }
      if (_aborted) throw ApiAborted();
    } on ApiAborted {
      rethrow;
    } on TimeoutException {
      if (_aborted) throw ApiAborted();
      throw ApiNetError('the answer stopped coming (nothing for ${idle.inSeconds} s)');
    } catch (e) {
      if (_aborted) throw ApiAborted();
      throw ApiNetError('the connection broke: ${apiOneLine('$e', 120)}');
    }
  }

  /// The whole body as text (for errors and non-streaming calls).
  Future<String> text(HttpClientResponse res) async {
    try {
      return await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 60));
    } catch (e) {
      if (_aborted) throw ApiAborted();
      throw ApiNetError('the connection broke: ${apiOneLine('$e', 120)}');
    }
  }

  /// Ends the request under way (its stream ends with [ApiAborted]).
  void abort() {
    _aborted = true;
    try {
      _request?.abort(ApiAborted());
    } catch (_) {}
    _client?.close(force: true);
    _client = null;
    _request = null;
  }

  void close() {
    _client?.close(force: true);
    _client = null;
  }

  static String _netReason(Uri url, Object e) {
    if (e is SocketException) {
      return 'could not reach ${url.host}: ${e.osError?.message ?? e.message}';
    }
    if (e is HandshakeException) return 'could not reach ${url.host}: secure connection failed';
    if (e is TimeoutException) return 'could not reach ${url.host}: timed out';
    return 'could not reach ${url.host}: ${apiOneLine('$e', 120)}';
  }
}

/// Reads an error response into an [ApiHttpError] (the body's message, one line).
Future<ApiHttpError> apiErrorFrom(ApiConnection conn, HttpClientResponse res, String key) async {
  var body = '';
  try {
    body = await conn.text(res);
  } catch (_) {}
  var message = '';
  var type = '';
  try {
    final v = jsonDecode(body);
    final err = v is Map ? v['error'] : null;
    if (err is Map) {
      message = '${err['message'] ?? ''}';
      type = '${err['type'] ?? err['code'] ?? ''}';
    } else if (err is String) {
      message = err;
    } else if (v is Map && v['message'] is String) {
      message = v['message'] as String;
    }
  } catch (_) {
    message = body.trim().split('\n').first;
  }
  final ra = res.headers.value('retry-after');
  final seconds = ra == null ? null : double.tryParse(ra.trim());
  return ApiHttpError(
    res.statusCode,
    apiOneLine(apiScrub(message, key), 200),
    type: type,
    retryAfter: seconds == null ? null : Duration(milliseconds: (seconds * 1000).round()),
  );
}
