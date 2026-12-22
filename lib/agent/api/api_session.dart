import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../agent_cli.dart' show AgentEvent, AgentEventKind, oneLine;
import 'api_agent.dart';
import 'api_http.dart';
import 'api_labels.dart';
import 'api_providers.dart';
import 'api_vision.dart';

/// How fast one turn was, measured from the call to [ApiAgentSession.run]:
/// voice adds its own "end of speech" to get "end of speech -> first word".
class ApiTurnTiming {
  ApiTurnTiming({
    this.firstResponse,
    this.firstToken,
    this.firstSentence,
    required this.total,
    required this.requests,
    required this.toolCalls,
  });

  /// The server started answering the first request (headers and first event).
  final Duration? firstResponse;

  /// The first visible word arrived.
  final Duration? firstToken;

  /// The first whole sentence was there (what voice can start speaking).
  final Duration? firstSentence;
  final Duration total;

  /// Model requests made (one per tool round, plus retries).
  final int requests;
  final int toolCalls;

  @override
  String toString() =>
      'first response ${_ms(firstResponse)}, first token ${_ms(firstToken)}, '
      'first sentence ${_ms(firstSentence)}, total ${_ms(total)}, '
      '$requests request${requests == 1 ? '' : 's'}, $toolCalls tool call${toolCalls == 1 ? '' : 's'}';

  static String _ms(Duration? d) => d == null ? '-' : '${d.inMilliseconds} ms';
}

/// A sentence is complete once it ends with . ! ? or … followed by a space or
/// line break (or a line break on its own).
final _sentenceEnd = RegExp(r'[.!?…]["\x27)\]]?\s|\n');

ApiImageReader _imageReaderFromShell(ApiShell shell) => (path) async {
  final quoted = "'${path.replaceAll("'", r"'\''")}'";
  final output = await shell('base64 -w0 -- $quoted');
  try {
    return base64Decode(output.replaceAll(RegExp(r'\s'), ''));
  } catch (_) {
    return null;
  }
};

String? _imageMime(Uint8List b) {
  if (b.length >= 8 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4e &&
      b[3] == 0x47 &&
      b[4] == 0x0d &&
      b[5] == 0x0a &&
      b[6] == 0x1a &&
      b[7] == 0x0a)
    return 'image/png';
  if (b.length >= 3 && b[0] == 0xff && b[1] == 0xd8 && b[2] == 0xff)
    return 'image/jpeg';
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50)
    return 'image/webp';
  if (b.length >= 6 &&
      b[0] == 0x47 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x38 &&
      (b[4] == 0x37 || b[4] == 0x39) &&
      b[5] == 0x61)
    return 'image/gif';
  return null;
}

Future<Uint8List> _downscaleImage(Uint8List bytes) async {
  ui.Codec? codec;
  ui.Image? image;
  ui.Codec? resizedCodec;
  ui.Image? resizedImage;
  try {
    codec = await ui.instantiateImageCodec(bytes);
    image = (await codec.getNextFrame()).image;
    final longest = image.width > image.height ? image.width : image.height;
    if (longest <= 1568) return bytes;
    final scale = 1568 / longest;
    resizedCodec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: (image.width * scale).round(),
      targetHeight: (image.height * scale).round(),
    );
    resizedImage = (await resizedCodec.getNextFrame()).image;
    final data = await resizedImage.toByteData(format: ui.ImageByteFormat.png);
    return data == null ? bytes : data.buffer.asUint8List();
  } catch (_) {
    return bytes;
  } finally {
    resizedImage?.dispose();
    resizedCodec?.dispose();
    image?.dispose();
    codec?.dispose();
  }
}

class ApiAgentSessionImpl implements ApiAgentSession {
  ApiAgentSessionImpl({
    required this.config,
    required this.shell,
    required String system,
    ApiImageReader? imageReader,
    this.onTiming,
    this.onStop,
    this.maxToolRounds = 25,
    this.outputLimit = 12000,
    this.historyBudget = 60000,
    this.keepTurns = 8,
    this.keepImages = 2,
    this.toolTimeout = const Duration(seconds: 120),
    this.retryDelays = const [
      Duration(milliseconds: 800),
      Duration(milliseconds: 2500),
    ],
    ApiProvider? provider,
  }) : imageReader = imageReader ?? _imageReaderFromShell(shell),
       provider = provider ?? ApiProvider.of(config, system) {
    this.provider.system = system;
  }

  @override
  final ApiAgentConfig config;
  final ApiShell shell;
  final ApiImageReader imageReader;
  final ApiProvider provider;

  @override
  String get system => provider.system;
  @override
  set system(String value) => provider.system = value;

  /// Called with the timing of every finished turn.
  final void Function(ApiTurnTiming timing)? onTiming;

  /// Called when [stop] cancels a running turn (kills any active shell tool).
  final void Function()? onStop;

  /// Tool rounds in one turn before it is ended with an error.
  final int maxToolRounds;

  /// Tool output kept (its end), in characters.
  final int outputLimit;

  /// The conversation (in characters of JSON) above which old turns are compacted.
  final int historyBudget;

  /// Turns kept at most; older ones are dropped.
  final int keepTurns;

  /// Images kept in what is sent; older ones become a short note.
  final int keepImages;

  /// Default wait for one bash command (the model may ask for up to 600 s).
  final Duration toolTimeout;

  /// The pause before each retry of a busy or failing server (its length is the
  /// number of retries).
  final List<Duration> retryDelays;

  /// The timing of the last finished turn.
  ApiTurnTiming? get lastTiming => _lastTiming;
  ApiTurnTiming? _lastTiming;

  final _history = <Map<String, Object?>>[];

  /// [_history] starts with the earlier-turns index (a user message that is
  /// part of no turn; providers may copy it, so this is a flag, not identity).
  bool _hasIndex = false;

  /// Where each kept turn starts in [_history] (always a user message).
  final _turns = <int>[];

  /// What the user asked in each kept turn (parallel to [_turns]), for the
  /// index line once the turn is compacted.
  final _asks = <String>[];

  /// Said to the model with the next prompt (the previous turn was cut short).
  String? _note;

  final _conn = ApiConnection();
  bool _busy = false;

  /// Bumped by [reset]: a turn from before it doesn't touch the new conversation.
  int _gen = 0;

  /// Completes when the running turn has cleaned up (a stopped turn unwinds).
  Completer<void>? _idle;
  bool _stopped = false;
  Completer<void>? _stopSignal;

  @override
  bool get busy => _busy;

  /// The conversation as it will be sent (for tests and diagnostics).
  List<Map<String, Object?>> get history => List.unmodifiable(_history);

  @override
  void stop() {
    if (!_busy) return;
    _stopped = true;
    _conn.abort();
    onStop?.call();
    if (!(_stopSignal?.isCompleted ?? true)) _stopSignal!.complete();
  }

  @override
  void reset() {
    stop();
    _gen++;
    _history.clear();
    _hasIndex = false;
    _turns.clear();
    _asks.clear();
    _historyIndex.clear();
    _note = null;
  }

  @override
  String toString() => 'ApiAgentSession($config, ${_turns.length} turns)';

  AgentEvent _event(AgentEventKind kind, String text) =>
      AgentEvent(kind, apiScrub(text, config.apiKey));

  @override
  Stream<AgentEvent> run(
    String prompt, {
    bool deltas = false,
    List<String> images = const [],
  }) async* {
    // Just stopped: wait for that turn to unwind instead of refusing.
    if (_busy && _stopped) {
      await _idle?.future.timeout(const Duration(seconds: 5), onTimeout: () {});
    }
    if (_busy) {
      yield const AgentEvent(
        AgentEventKind.error,
        'the agent is still answering; agent stop ends it',
      );
      return;
    }
    final problem = config.problem;
    if (problem.isNotEmpty) {
      yield AgentEvent(
        AgentEventKind.error,
        'API agent: $problem (set it in agent settings)',
      );
      return;
    }
    _busy = true;
    _stopped = false;
    _stopSignal = Completer<void>();
    final idle = _idle = Completer<void>();
    final gen = _gen;
    final clock = Stopwatch()..start();
    Duration? firstResponse, firstToken, firstSentence;
    var requests = 0, toolCalls = 0;
    final spoken = StringBuffer();
    void finishTiming() {
      final t = ApiTurnTiming(
        firstResponse: firstResponse,
        firstToken: firstToken,
        firstSentence:
            firstSentence ??
            (spoken.toString().trim().isNotEmpty ? clock.elapsed : null),
        total: clock.elapsed,
        requests: requests,
        toolCalls: toolCalls,
      );
      _lastTiming = t;
      onTiming?.call(t);
    }

    // Pictures sent with the prompt go with it, as view_image would show them.
    final attached = <ApiToolImage>[];
    final unreadable = <String>[];
    for (final path in images) {
      final (image, problem) = await _loadImage(path);
      if (image != null) {
        attached.add(image);
      } else {
        unreadable.add('($problem)');
      }
    }
    await _compact();
    final turnStart = _history.length;
    final asked = unreadable.isEmpty
        ? prompt
        : '$prompt\n${unreadable.join('\n')}';
    final text = _note == null ? asked : '$_note\n\n$asked';
    _note = null;
    _history.add(provider.userMessage(text, images: attached));
    _turns.add(turnStart);
    _asks.add(apiRequestSummary(prompt));
    var finished = false;

    // Ends the turn without keeping it (stopped, failed, refused): the
    // conversation only ever keeps whole turns, so it stays valid to send.
    void dropTurn({String? note}) {
      if (gen != _gen) return; // reset meanwhile: the conversation is new
      if (turnStart <= _history.length)
        _history.removeRange(turnStart, _history.length);
      final at = _turns.indexOf(turnStart);
      if (at >= 0) {
        _turns.removeAt(at);
        _asks.removeAt(at);
      }
      if (note != null) _note = note;
    }

    try {
      var rounds = 0;
      var continued = false;
      final answer = StringBuffer();
      while (true) {
        if (_stopped) throw ApiAborted();
        ApiRound? round;
        var attempt = 0;
        while (true) {
          if (_stopped) throw ApiAborted();
          var output = false;
          try {
            requests++;
            provider.limitImages(_history, keepImages);
            await for (final e in provider.reply(_conn, _history)) {
              switch (e) {
                case ApiStarted():
                  firstResponse ??= clock.elapsed;
                case ApiDelta(:final text):
                  output = true;
                  firstToken ??= clock.elapsed;
                  spoken.write(text);
                  if (firstSentence == null &&
                      _sentenceEnd.hasMatch(spoken.toString())) {
                    firstSentence = clock.elapsed;
                  }
                  if (deltas) yield _event(AgentEventKind.delta, text);
                case ApiRound():
                  round = e;
              }
            }
            break;
          } on ApiHttpError catch (e) {
            if (_stopped) throw ApiAborted();
            // Fast mode has its own rate limit: fall back to standard speed.
            if ((e.status == 429 ||
                    (e.status == 400 &&
                        e.message.toLowerCase().contains('speed'))) &&
                provider.fast &&
                !output) {
              provider.fast = false;
              continue;
            }
            if (!e.retryable || output || attempt >= retryDelays.length)
              rethrow;
            final wait =
                e.retryAfter != null &&
                    e.retryAfter! < const Duration(seconds: 10)
                ? e.retryAfter!
                : retryDelays[attempt];
            attempt++;
            await Future.any([Future<void>.delayed(wait), _stopSignal!.future]);
          } on ApiNetError {
            if (_stopped) throw ApiAborted();
            if (output || attempt >= retryDelays.length) rethrow;
            await Future.any([
              Future<void>.delayed(retryDelays[attempt]),
              _stopSignal!.future,
            ]);
            attempt++;
          }
        }
        if (_stopped) throw ApiAborted();
        final r = round;
        if (r == null) throw ApiNetError('the answer ended early');

        if (r.stop == ApiStop.refusal) {
          dropTurn();
          finished = true;
          final why = r.detail.isEmpty ? '' : ' (${r.detail})';
          yield _event(
            AgentEventKind.error,
            'the model declined to answer this$why; try asking differently',
          );
          return;
        }

        // A reply cut off at the length limit never runs its tools (their input
        // may be incomplete): the calls are answered "not run" and it goes on.
        if (r.calls.isNotEmpty &&
            r.stop == ApiStop.maxTokens &&
            r.message != null) {
          _history.add(r.message!);
          _history.addAll(
            provider.toolResults([
              for (final c in r.calls)
                ApiToolResult(
                  c,
                  'not run: your reply was cut off by the length limit; send the call again, shorter',
                  isError: true,
                ),
            ]),
          );
          rounds++;
          if (rounds > maxToolRounds)
            throw ApiNetError('the answer did not finish');
          continue;
        }
        final runTools =
            r.calls.isNotEmpty &&
            (r.stop == ApiStop.toolUse || r.stop == ApiStop.end);
        if (runTools) {
          if (r.message != null) _history.add(r.message!);
          rounds++;
          if (r.text.isNotEmpty) yield _event(AgentEventKind.text, r.text);
          if (rounds > maxToolRounds) {
            // Answer the calls and close the turn so it stays a valid conversation.
            _history.addAll(
              provider.toolResults([
                for (final c in r.calls)
                  ApiToolResult(
                    c,
                    'not run: the tool round limit was reached',
                    isError: true,
                  ),
              ]),
            );
            _history.add(_assistantNote('(stopped: too many tool rounds)'));
            finished = true;
            yield _event(
              AgentEventKind.error,
              'stopped after $maxToolRounds tool rounds without an answer; say "go on" to continue',
            );
            return;
          }
          final results = <ApiToolResult>[];
          for (final c in r.calls) {
            toolCalls++;
            yield _event(
              AgentEventKind.tool,
              c.name == 'bash'
                  ? 'bash: ${oneLine(c.command, 100)}'
                  : c.name == apiScreenActTool
                  ? 'screen: ${c.input['action']} ${c.input['label']}'
                  : c.name,
            );
            results.add(await _runTool(c));
            if (_stopped) throw ApiAborted();
          }
          _history.addAll(provider.toolResults(results));
          continue;
        }

        if (r.stop == ApiStop.pause) {
          if (r.message != null) _history.add(r.message!);
          rounds++;
          if (rounds > maxToolRounds)
            throw ApiNetError('the answer did not finish');
          continue;
        }

        if (r.stop == ApiStop.maxTokens) {
          answer.write(r.text);
          if (!continued && r.message != null) {
            // Continue once: what it wrote stays, and it is asked to go on.
            continued = true;
            _history.add(r.message!);
            _history.add(
              provider.userMessage(
                'Your answer was cut off by the length limit. Continue exactly where it stopped, briefly.',
              ),
            );
            if (answer.isNotEmpty) answer.write(' ');
            continue;
          }
          final said = answer.toString().trim();
          if (r.message != null) {
            _history.add(r.message!);
          } else {
            dropTurn();
          }
          finished = true;
          if (said.isEmpty) {
            yield _event(
              AgentEventKind.error,
              'the answer hit the length limit before it said anything',
            );
          } else {
            yield _event(AgentEventKind.text, said);
            yield _event(
              AgentEventKind.done,
              '$said … (cut short: the answer hit the length limit)',
            );
          }
          return;
        }

        // The answer.
        answer.write(r.text);
        final said = answer.toString().trim();
        if (r.message != null) {
          _history.add(r.message!);
        } else {
          // Nothing to keep: an empty assistant turn can't be sent back.
          _history.add(_assistantNote('(no answer)'));
        }
        finished = true;
        if (said.isNotEmpty) yield _event(AgentEventKind.text, said);
        yield _event(AgentEventKind.done, said);
        return;
      }
    } on ApiAborted {
      dropTurn(note: _cutNote(prompt));
      finished = true;
      yield const AgentEvent(AgentEventKind.error, 'stopped');
    } on ApiHttpError catch (e) {
      dropTurn(note: _cutNote(prompt));
      finished = true;
      yield _event(AgentEventKind.error, _httpReason(e));
    } on ApiNetError catch (e) {
      dropTurn(note: _cutNote(prompt));
      finished = true;
      yield _event(AgentEventKind.error, e.message);
    } catch (e) {
      if (!finished) {
        dropTurn(note: _cutNote(prompt));
        finished = true;
        yield _event(
          AgentEventKind.error,
          'API agent failed: ${apiOneLine('$e', 160)}',
        );
      }
    } finally {
      _busy = false;
      if (!finished) {
        // The listener went away mid-turn.
        _conn.abort();
        try {
          dropTurn(note: _cutNote(prompt));
        } catch (_) {}
      }
      if (!idle.isCompleted) idle.complete();
      finishTiming();
    }
  }

  Map<String, Object?> _assistantNote(String text) => {
    'role': 'assistant',
    'content': provider is AnthropicProvider
        ? [
            {'type': 'text', 'text': text},
          ]
        : text,
  };

  String _cutNote(String prompt) =>
      '(My previous message, "${apiRequestSummary(prompt, max: 200)}", was interrupted before you finished; '
      'check the current state before repeating anything.)';

  String _httpReason(ApiHttpError e) {
    final who = apiProviderTitles[config.provider] ?? config.provider;
    return switch (e.status) {
      401 || 403 =>
        'the API key was refused (HTTP ${e.status}); check it in agent settings',
      404 =>
        '$who: not found (HTTP 404)${e.message.isEmpty ? '' : ': ${e.message}'}; check the model and base URL',
      429 => '$who is rate limiting this key (HTTP 429); try again in a moment',
      529 => '$who is overloaded (HTTP 529); try again in a moment',
      >= 500 => '$who failed (HTTP ${e.status}); try again in a moment',
      _ =>
        '$who refused the request (HTTP ${e.status})${e.message.isEmpty ? '' : ': ${e.message}'}',
    };
  }

  Future<ApiToolResult> _runTool(ApiToolCall c) async {
    if (c.error != null)
      return ApiToolResult(c, 'error: ${c.error}', isError: true);
    if (c.name == 'view_image') return _runViewImage(c);
    var command = c.command;
    if (c.name == apiScreenLabelsTool || c.name == apiScreenActTool) {
      final (shellCommand, problem) = apiLabelCommand(c.name, c.input);
      if (shellCommand == null)
        return ApiToolResult(c, 'error: $problem', isError: true);
      command = shellCommand;
    } else if (c.name != 'bash')
      return ApiToolResult(
        c,
        'error: unknown tool ${c.name}; use bash, screen_labels, screen_act or view_image',
        isError: true,
      );
    final seconds = (c.timeout ?? toolTimeout.inSeconds).clamp(1, 600);
    try {
      final out = await Future.any<String?>([
        shell(command).timeout(Duration(seconds: seconds)),
        _stopSignal!.future.then((_) => null),
      ]);
      if (out == null)
        return ApiToolResult(c, 'stopped by the user', isError: true);
      _screenshots.addAll(apiScreenshotPaths(c.command, out));
      if (c.name == apiScreenLabelsTool && c.input['image'] == true) {
        final (image, _) = await _loadImage(apiLabelsImage);
        if (image != null)
          return ApiToolResult(
            c,
            'image $apiLabelsImage\n${out.trimRight()}',
            image: image,
          );
      }
      return ApiToolResult(
        c,
        await _toolOutput(
          c,
          out.trimRight().isEmpty ? '(no output)' : out.trimRight(),
        ),
      );
    } on TimeoutException {
      return ApiToolResult(
        c,
        'error: still running after $seconds s; it was left running',
        isError: true,
      );
    } catch (e) {
      return ApiToolResult(
        c,
        'error: could not run it: ${apiOneLine('$e', 200)}',
        isError: true,
      );
    }
  }

  Future<ApiToolResult> _runViewImage(ApiToolCall c) async {
    final path = c.input['path'];
    if (path is! String || path.trim().isEmpty || !path.startsWith('/')) {
      return ApiToolResult(
        c,
        'error: view_image needs an absolute Arch Linux path',
        isError: true,
      );
    }
    final (image, problem) = await _loadImage(path);
    if (image == null)
      return ApiToolResult(c, 'error: $problem', isError: true);
    if (apiIsPhoneScreenshot(path, _screenshots)) {
      // Positions read off a screenshot are not screen pixels: say so, and
      // what to tap with instead.
      final size = apiImageSize(base64Decode(image.base64));
      (int, int)? screen;
      try {
        screen = apiScreenSizeFrom(
          await shell('phone --json screen size')
              .timeout(const Duration(seconds: 5)),
        );
      } catch (_) {}
      return ApiToolResult(
        c,
        'image $path\n${apiScreenshotNote(size, screen)}',
        image: image,
      );
    }
    return ApiToolResult(c, 'image $path', image: image);
  }

  /// Images `phone screenshot` wrote during this session (see
  /// [apiIsPhoneScreenshot]).
  final _screenshots = <String>{};

  /// The image at [path] (an absolute Linux path) ready to send, downscaled;
  /// or null and why not.
  Future<(ApiToolImage?, String?)> _loadImage(String path) async {
    try {
      final bytes = await imageReader(path);
      if (bytes == null || bytes.isEmpty) {
        return (null, 'could not read image $path');
      }
      final mime = _imageMime(bytes);
      if (mime == null) {
        return (
          null,
          '$path is not a supported image (png, jpeg, webp, or gif)',
        );
      }
      final resized = await _downscaleImage(bytes);
      if (resized.length > 8 * 1024 * 1024) {
        return (null, 'image is larger than 8 MB after resizing');
      }
      final resultMime = _imageMime(resized) ?? mime;
      return (
        ApiToolImage(
          path: path,
          mime: resultMime,
          base64: base64Encode(resized),
        ),
        null,
      );
    } catch (e) {
      return (null, 'could not read image: ${apiOneLine('$e', 200)}');
    }
  }

  /// Persists oversized output in the userland Linux home before reducing it
  /// for the model. `/root` is that home on the phone, not app-private storage.
  Future<String> _toolOutput(ApiToolCall call, String out) async {
    if (out.length <= outputLimit) return out;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tool = call.name.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    final shownPath = '~/.agent-history/$_historySessionId/$stamp-$tool.txt';
    final target = '/root/.agent-history/$_historySessionId/$stamp-$tool.txt';
    try {
      await _writeFile('/root/.agent-history/$_historySessionId', target, out);
      return _headAndTail(out, shownPath);
    } catch (_) {
      return _headAndTail(out, null);
    }
  }

  String _headAndTail(String out, String? fullPath) {
    final lines = const LineSplitter().convert(out);
    if (lines.length <= 80 && out.length <= outputLimit) return out;
    if (lines.length <= 80) {
      final keep = (outputLimit - 300) ~/ 2;
      final omitted = out.length - keep * 2;
      final note = fullPath == null
          ? '\n... [$omitted characters omitted; full output could not be saved]\n'
          : '\n... [$omitted characters omitted; full output: $fullPath]\n';
      return '${out.substring(0, keep)}$note${out.substring(out.length - keep)}';
    }
    final omitted = lines.length - 80;
    final note = fullPath == null
        ? '... [$omitted lines omitted; full output could not be saved]'
        : '... [$omitted lines omitted; full output: $fullPath]';
    return [
      ...lines.take(40),
      note,
      ...lines.skip(lines.length - 40),
    ].join('\n');
  }

  final String _historySessionId =
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${identityHashCode(Object()).toRadixString(36)}';
  final _historyIndex = <String>[];

  /// Writes [text] to [target] in base64 chunks. One exec argument is capped
  /// at 128 KiB on Linux/Android, so each command carries at most
  /// [_writeChunk] chars (a multiple of 4, so each chunk decodes alone).
  static const _writeChunk = 60000;

  Future<void> _writeFile(String dir, String target, String text) async {
    final b64 = base64Encode(utf8.encode(text));
    final path = _shellQuote(target);
    var first = true;
    var i = 0;
    do {
      final end = i + _writeChunk < b64.length ? i + _writeChunk : b64.length;
      final chunk = _shellQuote(b64.substring(i, end));
      await shell(
        first
            ? 'mkdir -p -- ${_shellQuote(dir)} && printf %s $chunk | base64 -d > $path'
            : 'printf %s $chunk | base64 -d >> $path',
      );
      first = false;
      i = end;
    } while (i < b64.length);
  }

  String _shellQuote(String value) => "'${value.replaceAll("'", r"'\\''")}'";

  /// Spills an old complete turn before it leaves the wire history.  The shell
  /// is deliberately used here: this is the agent's Linux home, not Android
  /// app storage, so the model can recover the exact output with `cat`.
  Future<String?> _spillTurn(
    List<Map<String, Object?>> turn,
    int number,
  ) async {
    final dir = '~/.agent-history/$_historySessionId';
    final path = '$dir/turn-$number-tools.txt';
    final body = const JsonEncoder.withIndent('  ').convert(turn);
    try {
      await _writeFile(
        '/root/.agent-history/$_historySessionId',
        '/root/.agent-history/$_historySessionId/turn-$number-tools.txt',
        body,
      );
      return path;
    } catch (_) {
      return null;
    }
  }

  /// Keeps the conversation small.  Old turns are written to Linux first,
  /// then replaced by one index line each; no tool output silently disappears.
  Future<void> _compact() async {
    // Images are large and only need to be available for the tool round that
    // follows them. Before every new user turn, replace all prior images.
    if (_turns.isNotEmpty) provider.compactImages(_history);
    // The index is not part of any turn: take it out so the oldest turn
    // starts at 0 and is spilled (and summarised) without it.
    if (_hasIndex && _history.isNotEmpty) {
      _hasIndex = false;
      _history.removeAt(0);
      for (var i = 0; i < _turns.length; i++) _turns[i]--;
    }
    int size() => jsonEncode(_history).length;
    while (_turns.isNotEmpty &&
        (_turns.length >= keepTurns || size() > historyBudget)) {
      final end = _turns.length > 1 ? _turns[1] : _history.length;
      final turn = _history.sublist(_turns.first, end);
      final turnNo = _historyIndexCount + 1;
      final path = await _spillTurn(turn, turnNo);
      // Never discard a turn if the filesystem write failed.
      if (path == null) break;
      _historyIndexCount = turnNo;
      _historyIndex.add(apiIndexEntry(turnNo, _asks.first, path));
      _history.removeRange(0, end);
      _turns.removeAt(0);
      _asks.removeAt(0);
      for (var i = 0; i < _turns.length; i++) {
        _turns[i] -= end;
      }
    }
    while (_historyIndex.length > maxIndexEntries) {
      _historyIndex.removeAt(0);
    }
    if (_historyIndex.isNotEmpty) {
      // One compact message, rebuilt (never nested) on each compaction.
      final hidden = _historyIndexCount - _historyIndex.length;
      _history.insert(
        0,
        provider.userMessage(
          [
            'Earlier turns of this conversation (each full transcript, tool output included, '
                'is saved; read it with cat if needed):',
            if (hidden > 0)
              '(turns 1-$hidden: ~/.agent-history/$_historySessionId/turn-<n>-tools.txt)',
            ..._historyIndex,
          ].join('\n'),
        ),
      );
      _hasIndex = true;
      for (var i = 0; i < _turns.length; i++) _turns[i]++;
    }
  }

  /// Index lines kept at most (older turns are named by one line instead).
  static const maxIndexEntries = 40;
  int _historyIndexCount = 0;
}

/// Wrapper text the app puts around what the user said ("[Voice mode: ...]",
/// see home_agent.dart) and the session's own interruption note: neither is
/// what the user asked.
final _voiceWrapper = RegExp(r'^\s*\[Voice mode:[^\]]*\]\s*');
final _cutWrapper = RegExp(
  r'\(My previous message, ".*?", was interrupted before you finished; '
  r'check the current state before repeating anything\.\)\s*',
  dotAll: true,
);

/// What the user asked in [prompt], on one short line, without the app's
/// wrappers.
String apiRequestSummary(String prompt, {int max = 80}) {
  final text = prompt
      .replaceFirst(_voiceWrapper, '')
      .replaceAll(_cutWrapper, '');
  final line = oneLine(text.trim(), max);
  return line.isEmpty ? '(images only)' : line;
}

/// One line of the earlier-turns index: what turn [n] asked, and where its
/// whole transcript is.
String apiIndexEntry(int n, String ask, String path) =>
    'turn $n: "$ask" -> $path';

/// One tiny request with [config]: null when it works, else a short reason
/// (never the key).
Future<String?> apiTestConnectionImpl(ApiAgentConfig config) async {
  final problem = config.problem;
  if (problem.isNotEmpty) return problem;
  final conn = ApiConnection(connectTimeout: const Duration(seconds: 10));
  try {
    final why = await ApiProvider.of(
      config,
      '',
    ).test(conn).timeout(const Duration(seconds: 30));
    return why == null ? null : apiScrub(why, config.apiKey);
  } on ApiHttpError catch (e) {
    if (e.status == 401 || e.status == 403)
      return 'the API key was refused (HTTP ${e.status})';
    return apiScrub(
      'HTTP ${e.status}${e.message.isEmpty ? '' : ': ${e.message}'}',
      config.apiKey,
    );
  } on ApiNetError catch (e) {
    return apiScrub(e.message, config.apiKey);
  } on TimeoutException {
    return 'no answer in 30 s';
  } catch (e) {
    return apiScrub(apiOneLine('$e', 160), config.apiKey);
  } finally {
    conn.close();
  }
}
