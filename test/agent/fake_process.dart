import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A finished process whose output is given up front.
class FakeProcess implements Process {
  FakeProcess({List<String> stdoutLines = const [], List<String> stderrLines = const [], int exit = 0})
      : stdout = Stream.value(utf8.encode(stdoutLines.map((l) => '$l\n').join())),
        stderr = Stream.value(utf8.encode(stderrLines.map((l) => '$l\n').join())),
        exitCode = Future.value(exit);

  @override
  final Stream<List<int>> stdout;
  @override
  final Stream<List<int>> stderr;
  @override
  final Future<int> exitCode;
  @override
  final IOSink stdin = IOSink(StreamController<List<int>>().sink);
  @override
  int get pid => 1;
  final killed = <ProcessSignal>[];
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed.add(signal);
    return true;
  }
}

/// A process that runs until told to exit: output is fed in with [out], what is
/// written to its input collects in [typed].
class LiveFakeProcess implements Process {
  LiveFakeProcess() {
    _input.stream.listen((b) => _typed.write(latin1.decode(b)));
  }

  final _out = StreamController<List<int>>();
  final _err = StreamController<List<int>>();
  final _input = StreamController<List<int>>();
  final _exit = Completer<int>();
  final _typed = StringBuffer();

  String get typed => _typed.toString();

  void out(String s) => _out.add(utf8.encode(s));

  /// Writes [s] to its stderr.
  void err(String s) => _err.add(utf8.encode(s));

  void exit(int code) {
    if (_exit.isCompleted) return;
    _out.close();
    _err.close();
    _exit.complete(code);
  }

  @override
  Stream<List<int>> get stdout => _out.stream;
  @override
  Stream<List<int>> get stderr => _err.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  late final IOSink stdin = IOSink(_input);
  @override
  int get pid => 2;
  final killed = <ProcessSignal>[];
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed.add(signal);
    return true;
  }
}

/// A kept-running agent (agy --input-format stream-json), behaving as agy 1.5.20
/// does: a new conversation's id is announced at start ([conversation]), every
/// line written to its input is answered with [replies] (after [replyDelay]),
/// it quits when its input closes, and a SIGTERM makes it print a "cancelled"
/// result with its conversation id before it exits.
class ReplyingProcess implements Process {
  ReplyingProcess(this.replies, {this.errors = const [], this.conversation, this.replyDelay = Duration.zero}) {
    if (conversation != null) {
      Future<void>.delayed(const Duration(milliseconds: 5), () => _say('{"event":"init","conversation_id":"$conversation"}'));
    }
    _input.stream.transform(utf8.decoder).transform(const LineSplitter()).listen((line) async {
      received.add(line);
      if (replyDelay > Duration.zero) await Future<void>.delayed(replyDelay);
      for (final r in replies) {
        _say(r);
      }
    }, onDone: () => _end(0));
  }

  final List<String> replies;
  final List<String> errors;
  final String? conversation;
  final Duration replyDelay;

  void _say(String line) {
    if (!_out.isClosed) _out.add(utf8.encode('$line\n'));
  }
  final received = <String>[];
  final _out = StreamController<List<int>>();
  final _err = StreamController<List<int>>();
  final _input = StreamController<List<int>>();
  final _exit = Completer<int>();

  bool get exited => _exit.isCompleted;

  /// The process quits by itself (a crash), with [errors] on stderr.
  void die(int code) {
    for (final e in errors) {
      _err.add(utf8.encode('$e\n'));
    }
    _end(code);
  }

  void _end(int code) {
    if (_exit.isCompleted) return;
    _out.close();
    _err.close();
    _exit.complete(code);
  }

  @override
  Stream<List<int>> get stdout => _out.stream;
  @override
  Stream<List<int>> get stderr => _err.stream;
  @override
  Future<int> get exitCode => _exit.future;
  @override
  late final IOSink stdin = IOSink(_input);
  @override
  int get pid => 3;
  final killed = <ProcessSignal>[];
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (_exit.isCompleted) return false;
    killed.add(signal);
    _say('{"event":"result","result":{"conversation_id":"${conversation ?? 'old-conversation'}","status":"ERROR","error":"stream input cancelled: context canceled"}}');
    Future<void>.delayed(const Duration(milliseconds: 5), () => _end(-15));
    return true;
  }
}

extension Also<T> on T {
  /// Hands this to [f] and returns it (for recording a fake as it is made).
  T also(void Function(T it) f) {
    f(this);
    return this;
  }
}
