import 'dart:async';

import 'agent_cli.dart';

/// When a turn of the home agent is a long task, and goes on as a helper.
class HandOffLimits {
  const HandOffLimits({
    this.work = const Duration(seconds: 5),
    this.silence = const Duration(seconds: 12),
    this.speaking = const Duration(milliseconds: 1500),
    this.check = const Duration(milliseconds: 250),
  });

  /// Working (since its first tool) this long is a long task.
  final Duration work;

  /// Nothing at all for this long, not even a tool: also one. Longer than
  /// [work], because a cold agent takes seconds to start on the phone.
  final Duration silence;

  /// It said something this recently: it is answering, which isn't cut off.
  final Duration speaking;
  final Duration check;
}

/// How a handed-over turn ended.
typedef HelperResult = ({String text, String? error});

/// Tools that wait for the owner: a turn doesn't become a helper while the
/// owner is looking at its question.
final _waitsForOwner = RegExp(
  r'\bphone\s+(--json\s+)?(ask|unlock|pick-photo|permission\s+request)\b',
);

/// Passes [turn]'s events on. Once it is a long task ([limits]) and [may]
/// allows it, the listener gets a done with what [onHandOff] returns, and the
/// turn goes on by itself; the future given to [onHandOff] completes with its
/// answer. Before that, a listener that stops listening ends the turn.
Stream<AgentEvent> handOffWhenLong(
  Stream<AgentEvent> turn, {
  required String Function(Future<HelperResult> result) onHandOff,
  bool Function()? may,
  bool deltas = false,
  HandOffLimits limits = const HandOffLimits(),
}) {
  late final StreamController<AgentEvent> out;
  StreamSubscription<AgentEvent>? sub;
  Timer? timer;
  final clock = Stopwatch();
  Duration? working;
  Duration? spoke;
  var waiting = false;
  final result = Completer<HelperResult>();
  var handedOver = false;
  var last = '';
  final streamed = StringBuffer();

  void finish(String text, String? error) {
    if (!result.isCompleted) result.complete((text: text, error: error));
  }

  void check() {
    if (handedOver || waiting) return;
    final now = clock.elapsed;
    final said = spoke;
    if (said != null && now - said < limits.speaking) return;
    final since = working;
    final long = since != null
        ? now - since >= limits.work
        : said == null && now >= limits.silence;
    if (!long || !(may?.call() ?? true)) return;
    handedOver = true;
    timer?.cancel();
    final line = onHandOff(result.future);
    // Streamed as well, so voice says it even after an earlier "one moment".
    if (deltas) out.add(AgentEvent(AgentEventKind.delta, ' $line'));
    out.add(AgentEvent(AgentEventKind.done, line));
    unawaited(out.close());
    // A listener busy with the last event had it paused: nobody resumes it now.
    while (sub?.isPaused ?? false) {
      sub!.resume();
    }
  }

  void onEvent(AgentEvent e) {
    switch (e.kind) {
      case AgentEventKind.tool:
        working ??= clock.elapsed;
        waiting = _waitsForOwner.hasMatch(e.text);
        streamed.clear();
      case AgentEventKind.delta:
        spoke = clock.elapsed;
        waiting = false;
        streamed.write(e.text);
      case AgentEventKind.text:
        spoke = clock.elapsed;
        waiting = false;
        last = e.text;
        streamed.clear();
      case AgentEventKind.done:
        final rest = streamed.toString().trim();
        finish(
          e.text.trim().isNotEmpty
              ? e.text.trim()
              : (rest.isNotEmpty ? rest : last),
          null,
        );
      case AgentEventKind.error:
        finish(last, e.text);
      case AgentEventKind.session || AgentEventKind.background:
        break;
    }
    if (!handedOver && (deltas || e.kind != AgentEventKind.delta)) out.add(e);
  }

  out = StreamController<AgentEvent>(
    onListen: () {
      clock.start();
      timer = Timer.periodic(limits.check, (_) => check());
      sub = turn.listen(
        onEvent,
        onError: (Object e, StackTrace s) {
          finish(last, '$e');
          if (!handedOver) out.addError(e, s);
        },
        onDone: () {
          sub = null;
          timer?.cancel();
          finish(last, null);
          if (!handedOver) unawaited(out.close());
        },
      );
    },
    onPause: () {
      if (!handedOver) sub?.pause();
    },
    onResume: () {
      if (sub?.isPaused ?? false) sub!.resume();
    },
    onCancel: () {
      timer?.cancel();
      return handedOver ? null : sub?.cancel();
    },
  );
  return out.stream;
}
