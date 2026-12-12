import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:asl_flutter/asl_flutter.dart';

import 'agent_cli.dart';
import 'process_kill.dart';

/// Starts a program inside Arch; the platform describes how (proot).
typedef ArchExec = Future<AslCommand?> Function(List<String> argv);

/// Runs a started process; a seam so tests can feed recorded output.
typedef ProcessStarter = Future<Process> Function(AslCommand command);

Future<Process> startArchProcess(AslCommand c) => Process.start(
  c.executable,
  c.arguments,
  environment: c.environment,
  workingDirectory: c.workingDirectory,
  includeParentEnvironment: false,
);

/// The only per-conversation reminder. Phone and memory instructions are
/// installed as agent rules, so they also survive a resumed or compacted chat.
const agentContext =
    '[Terminal Launcher home bar: answer briefly in plain text, no tables. Other apps hide this bar: mid-task user input (choice, missing info, yes before sending/paying/posting/deleting, fingerprint/PIN/login) must use phone ask (--options/--text/--auth), then continue; never end with a question while another app is open. The question bubble = phone ask; use phone screenshot <path> to see the screen.]';

/// One conversation per agent, resumed turn after turn, run without a tab.
class AgentRunner {
  AgentRunner({
    required this.exec,
    this.start = startArchProcess,
    this.sessions = const {},
    this.onSessionsChanged,
    this.context = agentContext,
    this.liveReadyTimeout = const Duration(seconds: 30),
    this.reopenTimeout = const Duration(seconds: 60),
  });

  /// How long an agent may take to reopen a saved conversation before it says
  /// anything. One that grew too big can hang there for good (grok 1.0.106 did,
  /// at its context limit): it is stopped and a new conversation started.
  final Duration reopenTimeout;

  /// How long a kept-running agent may take to open its conversation.
  final Duration liveReadyTimeout;

  /// Told to the agent with the first prompt of a conversation (every prompt,
  /// for an agent that keeps no conversation).
  final String context;

  final ArchExec exec;
  final ProcessStarter start;

  /// Conversation id per agent name, saved by the owner of this runner.
  Map<String, String> sessions;
  final void Function(Map<String, String> sessions)? onSessionsChanged;

  Process? _process;
  bool _stopped = false;

  bool get busy => _process != null || _turn != null || _turnStarting;

  /// What the kept-running agent says between turns, by itself: a background
  /// helper finished and it reports back. Each such turn ends with done.
  Stream<AgentEvent> get later => _later.stream;
  final _later = StreamController<AgentEvent>.broadcast();

  /// Background helpers the kept-running agent has under way. While there are
  /// any, the process is not ended for the screen going off or the voice
  /// ending (that would end them too); it ends after they report back.
  int get background => _background;
  int _background = 0;
  bool _endWhenQuiet = false;
  Timer? _quietLimit;

  /// Called when [background] changes.
  void Function()? onBackgroundChanged;

  /// Helpers still at work: the end waits for them (30 minutes at most).
  bool _deferEnd() {
    if (_background == 0 || _live == null) return false;
    _endWhenQuiet = true;
    _quietLimit ??= Timer(const Duration(minutes: 30), () {
      _quietLimit = null;
      if (_endWhenQuiet && _turn == null && !_turnStarting) _endLive(gently: true);
    });
    return true;
  }

  // --- A process kept running for the conversation (agy): no cold start per message.
  _Live? _live;
  int _gen = 0; // bumped whenever the kept-running process is ended
  Future<String?>? _starting;
  StreamController<AgentEvent>? _turn;
  _Live? _turnLive;
  bool _turnStarting = false;
  bool _sleepAfterTurn = false;

  /// The kept-running process is up (for tests and status).
  bool get warm => _live != null;

  /// Starts [cli]'s kept-running process ahead of the first message (screen on),
  /// on the saved conversation; another agent ends it. Null, or why it couldn't start.
  Future<String?> wake(AgentCli cli) async {
    _sleepAfterTurn = false;
    if (cli.liveArgv() == null) {
      if (!_deferEnd()) _endLive(gently: true);
      return null;
    }
    return _ensureLive(cli);
  }

  /// Screen off: the kept-running process ends; the next message or [wake]
  /// starts it again on the same conversation. A turn under way finishes first
  /// (a task isn't cut off by locking the phone).
  void sleep() {
    if (_turn != null || _turnStarting) {
      _sleepAfterTurn = true;
      return;
    }
    if (!_deferEnd()) _endLive(gently: true);
  }

  /// The user is back during a turn: the end that [sleep] put off is called off.
  void cancelSleep() => _sleepAfterTurn = false;

  /// Ends the kept-running process. Nothing it says afterwards counts (agy says
  /// goodbye with its conversation id and a "cancelled" result). [gently]: its
  /// input is closed and agy quits by itself, which needs no signal to get
  /// through proot; signals follow only if it lingers.
  void _endLive({bool gently = false}) {
    _gen++;
    _endWhenQuiet = false;
    _quietLimit?.cancel();
    _quietLimit = null;
    if (_background != 0) {
      _background = 0;
      onBackgroundChanged?.call();
    }
    final l = _live;
    _live = null;
    if (l == null) return;
    l.ended = true;
    final p = l.process;
    if (gently) {
      unawaited(p.stdin.close().catchError((_) {}));
      Timer(const Duration(seconds: 3), () => unawaited(killProcessTree(p)));
    } else {
      unawaited(killProcessTree(p));
    }
  }

  Future<String?> _ensureLive(AgentCli cli) async {
    final key = '${cli.name}/${cli.model}';
    final gen = _gen;
    while (true) {
      if (_live != null && _live!.key == key) {
        _endWhenQuiet = false; // wanted again
        return null;
      }
      final pending = _starting;
      if (pending == null) break;
      await pending; // another start is under way (maybe another model): then look again
      // It was ended meanwhile (agent stop, /clear): don't start another one.
      if (_gen != gen && _live == null) return 'stopped';
    }
    final f = _startLive(cli, key);
    _starting = f;
    try {
      return await f;
    } finally {
      if (identical(_starting, f)) _starting = null;
    }
  }

  Future<String?> _startLive(AgentCli cli, String key) async {
    _endLive(gently: true); // another model's process, if any
    final gen = _gen;
    final session = sessions[cli.name];
    AslCommand? command;
    try {
      command = await exec(cli.liveArgv(session: session)!);
    } catch (e) {
      return 'could not start ${cli.name}: $e';
    }
    if (command == null) {
      return 'Linux is not installed yet: open a terminal tab (+) once';
    }
    final Process p;
    try {
      p = await start(command);
    } catch (e) {
      return 'could not start ${cli.name}: $e';
    }
    if (gen != _gen) {
      // Ended while it was starting (screen off, stop, /clear): don't leave it running.
      unawaited(p.stdin.close().catchError((_) {}));
      unawaited(killProcessTree(p));
      return 'stopped';
    }
    // A new conversation gets the launcher's context with its first message.
    final l = _Live(p, key, fresh: session == null || session.isEmpty);
    _live = l;
    final errors = <String>[];
    unawaited(p.stdin.done.catchError((_) {}));
    final errDone = p.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (line.trim().isEmpty) return;
          errors.add(line);
          if (errors.length > 20) errors.removeAt(0);
        })
        .asFuture<void>()
        .catchError((_) {});
    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((
      line,
    ) {
      if (l.ended) return;
      for (final e in cli.parse(line)) {
        if (e.kind == AgentEventKind.session) {
          if (sessions[cli.name] != e.text) {
            sessions = {...sessions, cli.name: e.text};
            onSessionsChanged?.call(sessions);
          }
          if (!l.ready.isCompleted) l.ready.complete(null);
          continue;
        }
        if (!l.ready.isCompleted) {
          // Still opening the conversation: an error ends it; anything else
          // (a resumed conversation's history) isn't part of a turn.
          if (e.kind == AgentEventKind.error) l.ready.complete(e.text);
          continue;
        }
        // A background helper's own conversation: not what the agent says.
        if (e.from != null && e.from != sessions[cli.name]) continue;
        if (e.kind == AgentEventKind.background) {
          _background = e.text == '+' ? _background + 1 : (_background > 0 ? _background - 1 : 0);
          onBackgroundChanged?.call();
          continue;
        }
        final turn = _turn;
        if (identical(_turnLive, l) && turn != null) {
          // The request's own answer ends a turn we asked for (its error comes with it).
          if (e.kind == AgentEventKind.done && e.from != null) continue;
          turn.add(e);
        } else if (identical(_live, l)) {
          _later.add(e);
          if (e.kind == AgentEventKind.done && e.from != null && _endWhenQuiet && _background == 0) {
            _endLive(gently: true);
          }
        }
      }
    }, onError: (_) {});
    unawaited(
      p.exitCode.then((code) async {
        // Its last words on stderr can come just after the exit: they say why.
        await errDone.timeout(const Duration(seconds: 1), onTimeout: () {});
        if (!l.ready.isCompleted) {
          l.ready.complete('${cli.name} stopped: ${errors.isEmpty ? 'exit code $code' : oneLine(errors.last, 200)}');
        }
        if (identical(_live, l)) _live = null;
        final t = _turn;
        if (t != null && identical(_turnLive, l) && !t.isClosed) {
          t.add(
            AgentEvent(
              AgentEventKind.error,
              _stopped || l.ended
                  ? 'stopped'
                  : '${cli.name} stopped: ${errors.isEmpty ? 'exit code $code' : oneLine(errors.last, 200)}',
            ),
          );
        }
      }),
    );
    final hello = cli.liveHello(session: session);
    if (hello.isEmpty) {
      l.ready.complete(null);
      return null;
    }
    try {
      for (final h in hello) {
        p.stdin.writeln(h);
      }
      await p.stdin.flush();
    } catch (_) {
      // It quit: its exit says why.
    }
    final failed = await l.ready.future.timeout(
      liveReadyTimeout,
      // A saved one it cannot reopen: words home_agent knows, so it starts afresh.
      onTimeout: () => l.fresh
          ? '${cli.name} did not open the conversation'
          : '${cli.name} could not reopen the conversation (no session after ${liveReadyTimeout.inSeconds} s)',
    );
    if (failed != null) {
      if (gen != _gen) return 'stopped'; // ended meanwhile (stop, /clear, screen off)
      if (identical(_live, l)) _endLive();
      return failed;
    }
    return null;
  }

  /// One turn on the kept-running process.
  Stream<AgentEvent> _runLive(AgentCli cli, String prompt, {bool deltas = false}) async* {
    _turnStarting = true;
    _stopped = false;
    String? failed;
    try {
      failed = await _ensureLive(cli);
    } finally {
      _turnStarting = false;
    }
    final l = _live;
    if (_stopped || failed != null || l == null) {
      yield AgentEvent(
        AgentEventKind.error,
        _stopped ? 'stopped' : failed ?? '${cli.name} did not start',
      );
      _afterTurn();
      return;
    }
    final text = '$context\n\n$prompt';
    l.fresh = false;
    final turn = StreamController<AgentEvent>();
    _turn = turn;
    _turnLive = l;
    try {
      l.process.stdin.writeln(cli.liveMessage(text, session: sessions[cli.name]));
      await l.process.stdin.flush();
    } catch (_) {
      // It quit: its exit ends the turn with the reason.
    }
    final said = StringBuffer();
    try {
      await for (final e in turn.stream) {
        if (e.kind == AgentEventKind.delta) {
          said.write(e.text);
          if (deltas) yield e;
          continue;
        }
        final t = said.toString().trim();
        said.clear();
        if (t.isNotEmpty) yield AgentEvent(AgentEventKind.text, t);
        yield e;
        if (e.kind == AgentEventKind.done || e.kind == AgentEventKind.error) {
          break;
        }
      }
    } finally {
      _turn = null;
      _turnLive = null;
      unawaited(turn.close());
      _afterTurn();
    }
  }

  /// The screen went off during the turn: end the process now that it's done.
  void _afterTurn() {
    if (!_sleepAfterTurn) return;
    _sleepAfterTurn = false;
    if (!_deferEnd()) _endLive(gently: true);
  }

  /// Forgets [agent]'s conversation: the next prompt starts a new one.
  void reset(String agent) {
    if ((_live?.key.startsWith('$agent/') ?? false) || _starting != null) {
      _endLive();
    }
    sessions = {...sessions}..remove(agent);
    onSessionsChanged?.call(sessions);
  }

  /// Ends the running turn, and any background helpers with it.
  void stop() {
    if (_turn != null || _turnStarting || _background > 0) {
      // A kept-running process: end it; the next message starts it again.
      _stopped = true;
      _endLive();
      return;
    }
    final p = _process;
    if (p == null) return;
    _stopped = true;
    unawaited(killProcessTree(p));
  }

  /// One turn: events as they arrive, ending with exactly one done or error. With
  /// [deltas], the pieces of what it says come as well, as they arrive (voice speaks them).
  Stream<AgentEvent> run(AgentCli cli, String prompt, {bool deltas = false}) async* {
    if (busy) {
      yield const AgentEvent(
        AgentEventKind.error,
        'the agent is still answering; agent stop ends it',
      );
      return;
    }
    if (cli.liveArgv() != null) {
      yield* _runLive(cli, prompt, deltas: deltas);
      return;
    }
    _endLive(gently: true); // another agent was chosen
    final session = sessions[cli.name];
    final text = '$context\n\n$prompt';
    AslCommand? command;
    try {
      command = await exec(cli.argv(text, session: session));
    } catch (e) {
      yield AgentEvent(AgentEventKind.error, 'could not start ${cli.name}: $e');
      return;
    }
    if (command == null) {
      yield const AgentEvent(
        AgentEventKind.error,
        'Linux is not installed yet: open a terminal tab (+) once',
      );
      return;
    }
    Process process;
    try {
      process = await start(command);
    } catch (e) {
      yield AgentEvent(AgentEventKind.error, 'could not start ${cli.name}: $e');
      return;
    }
    _process = process;
    _stopped = false;
    var stuck = false;
    final reopening = session != null && session.isNotEmpty && !cli.plainOutput
        ? Timer(reopenTimeout, () {
            stuck = true;
            process.kill();
          })
        : null;
    final input = cli.stdinFor(text);
    unawaited(() async {
      try {
        if (input != null) {
          process.stdin.add(utf8.encode(input));
          await process.stdin.flush();
        }
      } catch (_) {
        // It didn't read its input: its exit says what happened.
      }
      await process.stdin.close().catchError((_) {});
    }());
    if (cli.plainOutput) {
      try {
        yield* _plain(cli, process);
      } finally {
        _process = null;
      }
      return;
    }
    final errors = <String>[];
    final errDone = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((l) {
          if (l.trim().isEmpty) return;
          errors.add(l);
          if (errors.length > 20) errors.removeAt(0);
        })
        .asFuture<void>()
        .catchError((_) {});
    var finished = false;
    // Pieces of what the agent is saying, shown as one text once it moves on.
    final said = StringBuffer();
    AgentEvent? flush() {
      final t = said.toString().trim();
      said.clear();
      return t.isEmpty || finished ? null : AgentEvent(AgentEventKind.text, t);
    }

    try {
      await for (final line
          in process.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        reopening?.cancel();
        for (final event in cli.parse(line)) {
          if (event.kind == AgentEventKind.delta) {
            said.write(event.text);
            if (deltas) yield event;
            continue;
          }
          if (event.kind != AgentEventKind.session) {
            final text = flush();
            if (text != null) yield text;
          }
          if (event.kind == AgentEventKind.session) {
            if (sessions[cli.name] != event.text) {
              sessions = {...sessions, cli.name: event.text};
              onSessionsChanged?.call(sessions);
            }
            continue;
          }
          if (finished) continue;
          if (event.kind == AgentEventKind.done ||
              event.kind == AgentEventKind.error) {
            finished = true;
          }
          yield event;
        }
      }
      final rest = flush();
      if (rest != null) yield rest;
      final code = await process.exitCode;
      await errDone;
      if (!finished) {
        if (_stopped) {
          yield const AgentEvent(AgentEventKind.error, 'stopped');
        } else if (stuck) {
          // Words home_agent knows: the conversation is started afresh.
          yield AgentEvent(
            AgentEventKind.error,
            '${cli.name} could not reopen the conversation (no session after ${reopenTimeout.inSeconds} s)',
          );
        } else if (code == 127 ||
            errors.any(
              (e) => e.contains('No such file') && e.contains(cli.name),
            )) {
          yield AgentEvent(
            AgentEventKind.error,
            '${cli.name} is not installed in Linux. run: agent install',
          );
        } else {
          final why = errors.isEmpty
              ? 'exit code $code'
              : oneLine(errors.last, 200);
          yield AgentEvent(AgentEventKind.error, '${cli.name} failed: $why');
        }
      }
    } finally {
      reopening?.cancel();
      _process = null;
    }
  }
}

extension on AgentRunner {
  /// A user's own agent: everything it prints is the reply, given once it exits.
  Stream<AgentEvent> _plain(AgentCli cli, Process process) async* {
    final errors = <String>[];
    final errDone = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((l) {
      if (l.trim().isEmpty) return;
      errors.add(l);
      if (errors.length > 20) errors.removeAt(0);
    }).asFuture<void>().catchError((_) {});
    final out = StringBuffer();
    final outDone = process.stdout.transform(utf8.decoder).listen(out.write).asFuture<void>().catchError((_) {});
    final code = await process.exitCode;
    // A child it left behind (stopped mid-way) can keep the output open: what came
    // by now is the reply.
    await outDone.timeout(const Duration(seconds: 1), onTimeout: () {});
    await errDone.timeout(const Duration(seconds: 1), onTimeout: () {});
    final reply = out.toString().trim();
    if (_stopped) {
      yield const AgentEvent(AgentEventKind.error, 'stopped');
    } else if (code == 0) {
      yield AgentEvent(AgentEventKind.done, reply);
    } else if (code == 127) {
      yield AgentEvent(
        AgentEventKind.error,
        '${cli.name}: command not found${errors.isEmpty ? '' : ' (${oneLine(errors.last, 160)})'}',
      );
    } else {
      final why = errors.isEmpty ? 'exit code $code' : oneLine(errors.last, 200);
      yield AgentEvent(AgentEventKind.error, '${cli.name} failed: $why');
    }
  }
}

/// A process kept running for one agent and model.
class _Live {
  _Live(this.process, this.key, {required this.fresh});
  final Process process;
  final String key;

  /// No message yet in a new conversation: the first one carries the launcher's context.
  bool fresh;

  /// Ended by the launcher: what it says from now on doesn't count.
  bool ended = false;

  /// After a handshake ([AgentCli.liveHello]): null once the conversation is
  /// open, else why it couldn't be.
  final ready = Completer<String?>();
}
