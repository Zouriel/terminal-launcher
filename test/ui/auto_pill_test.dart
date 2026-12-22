import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/blob_content.dart';
import 'package:terminal_launcher/ui/home_agent.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';

import '../engine/shell_test.dart' show FakePlatform;
import 'fake_shell.dart';

/// The phone side: what the pill was told, and the answers brought over the
/// app in front ([outcomes]: what Android says to each, the last one repeats).
class _Phone extends FakePlatform
    implements VoiceTriggerPlatform, OverAppPillPlatform, AutoPillPlatform {
  final pills = <Map<String, Object?>>[];
  final answers = <({String text, String reply, String request, DateTime? at})>[];
  final texts = <String>[];
  var outcomes = ['shown'];

  /// Android shows the pill now if the launcher is behind another app.
  bool get wanted => pills.isNotEmpty && pills.last['auto'] == true;

  @override
  Future<bool> voicePill(Map<String, Object?> state) async {
    pills.add(state);
    return true;
  }

  @override
  Future<String> pillAnswer({
    required String title,
    required String text,
    required String reply,
    required String request,
    DateTime? at,
  }) async {
    answers.add((text: text, reply: reply, request: request, at: at));
    return outcomes.length > 1 ? outcomes.removeAt(0) : outcomes.first;
  }

  @override
  Future<void> setVoiceTrigger(bool on) async {}
  @override
  Future<void> voiceActive(bool on) async {}
  @override
  Future<bool> pillHistory(List<Map<String, Object?>> rows) async => true;
  @override
  Future<bool> pillShowCanvas(List<String> events, String title) async => true;
  @override
  Future<bool> pillHistoryRows(List<Map<String, Object?>> rows) async => true;
  @override
  Future<bool> pillUpdateText({
    required String title,
    required String text,
    bool mono = true,
    bool live = true,
  }) async => true;
  @override
  Future<bool> pillShowText({
    required String title,
    required String text,
    bool mono = true,
    bool detail = false,
    bool reply = false,
    bool live = false,
  }) async {
    texts.add(text);
    return true;
  }
}

/// Every line but `ls` is for the agent.
class _AgentShell extends FakeShell {
  @override
  Future<CommandResult> run(String line) async {
    entered.add(line);
    if (line == 'ls') return const CommandResult(lines: [LogLine('a.txt')]);
    return CommandResult(
      lines: const [],
      agent: AgentRequest(AgentRequestKind.prompt, line),
    );
  }
}

void main() {
  late _Phone phone;
  late HomeAgent agent;
  late Completer<void> turn;

  /// How the next turn ends.
  late AgentActivity ending;

  Future<void> start(WidgetTester tester) async {
    final shell = _AgentShell();
    phone = _Phone();
    ending = const AgentActivity(ActivityState.done, title: 'done');
    addTearDown(shell.dispose);
    addTearDown(phone.eventsController.close);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: shell, platform: phone),
      ),
    );
    await tester.pump();
    agent = homeAgentOf(
      tester.state<State<TerminalShell>>(find.byType(TerminalShell)),
    );
    agent.debugPrompt = (text) async {
      turn = Completer<void>();
      agent.debugBusy = true;
      agent.activity.value = const AgentActivity(
        ActivityState.thinking,
        title: 'thinking',
      );
      await turn.future;
      if (ending.title != 'stopped') agent.log([LogLine('answer to $text')]);
      agent.debugBusy = false;
      agent.activity.value = ending;
      return 'answer to $text';
    };
  }

  Future<void> type(WidgetTester tester, String line) async {
    await tester.enterText(find.byType(EditableText).first, line);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump();
  }

  Future<void> leave(WidgetTester tester) async {
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
  }

  Future<void> comeBack(WidgetTester tester) async {
    for (final s in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> finish(WidgetTester tester) async {
    turn.complete();
    await tester.pump();
    await tester.pump();
  }

  Future<void> event(WidgetTester tester, String name) async {
    phone.eventsController.add(name);
    await tester.pump();
    await tester.pump();
  }

  testWidgets('a request still running as another app takes the front: the '
      'pill follows its steps, its answer opens there, and closed it goes', (
    tester,
  ) async {
    await start(tester);
    await type(tester, 'open the clock');
    await leave(tester);
    expect(phone.wanted, isTrue);
    expect(phone.pills.last['on'], isFalse);
    expect(phone.pills.last['ready'], isFalse);
    expect(phone.pills.last['working'], isTrue);
    agent.activity.value = const AgentActivity(
      ActivityState.running,
      title: r'$ phone launch clock',
      detail: 'bash',
    );
    await tester.pump();
    expect(phone.pills.last['activityTitle'], r'$ phone launch clock');

    await finish(tester);
    expect(phone.answers.single.text, contains('answer to open the clock'));
    expect(phone.answers.single.request, 'open the clock');
    expect(phone.answers.single.at, isNotNull);
    expect(phone.wanted, isTrue, reason: 'up while its answer is open');
    expect(phone.pills.last['working'], isFalse);

    await event(tester, 'voicePill:cardClosed');
    expect(phone.wanted, isFalse);
  });

  testWidgets('a request that ends on home brings nothing', (tester) async {
    await start(tester);
    await type(tester, 'what time is it');
    await finish(tester);
    expect(phone.answers, isEmpty);
    expect(phone.wanted, isFalse);
    await leave(tester);
    expect(phone.wanted, isFalse);
    expect(phone.answers, isEmpty);
    // Nor does a plain command.
    await comeBack(tester);
    final before = phone.pills.length;
    await type(tester, 'ls');
    expect(phone.pills.skip(before).any((p) => p['auto'] == true), isFalse);
  });

  testWidgets('put away mid-run it stays away for that request; the answer is '
      'on home; the next request brings it again', (tester) async {
    await start(tester);
    await type(tester, 'first');
    await leave(tester);
    await event(tester, 'voicePill:dismiss');
    expect(phone.wanted, isFalse);
    agent.activity.value = const AgentActivity(
      ActivityState.running,
      title: 'step 2',
    );
    await tester.pump();
    expect(phone.wanted, isFalse);
    // Home and away again: still that request.
    await comeBack(tester);
    await leave(tester);
    expect(phone.wanted, isFalse);
    await finish(tester);
    expect(phone.answers, isEmpty);
    await comeBack(tester);
    expect(find.byKey(const ValueKey('blob-full-agent')), findsOneWidget);

    await type(tester, 'second');
    await leave(tester);
    expect(phone.wanted, isTrue);
    await finish(tester);
  });

  testWidgets('home again mid-run: the answer is home\'s alone', (tester) async {
    await start(tester);
    await type(tester, 'look around');
    await leave(tester);
    await comeBack(tester);
    await finish(tester);
    expect(phone.answers, isEmpty);
    expect(phone.wanted, isFalse);
  });

  testWidgets('without the right to draw it is a notification, and a tap opens '
      'its history entry', (tester) async {
    await start(tester);
    phone.outcomes = ['notified'];
    await type(tester, 'open the clock');
    await leave(tester);
    await finish(tester);
    expect(phone.answers.single.reply, 'answer to open the clock');
    expect(phone.wanted, isFalse);
    final at = phone.answers.single.at!;
    // Another request since: the notification still names its own.
    await comeBack(tester);
    await type(tester, 'something else');
    await finish(tester);
    await event(tester, 'voicePill:historyAt:${at.microsecondsSinceEpoch}');
    await tester.pump(const Duration(seconds: 1));
    final history = tester.state<HistoryBlobNavigatorState>(
      find.byType(HistoryBlobNavigator),
    );
    expect(history.mounted, isTrue);
    expect(find.textContaining('answer to open the clock'), findsWidgets);
  });

  testWidgets('behind an open canvas the answer waits for it to close', (
    tester,
  ) async {
    await start(tester);
    phone.outcomes = ['busy', 'shown'];
    await type(tester, 'draw it');
    await leave(tester);
    await finish(tester);
    expect(phone.answers, hasLength(1));
    expect(phone.wanted, isTrue);
    await event(tester, 'voicePill:cardClosed');
    expect(phone.answers, hasLength(2));
    expect(phone.wanted, isTrue);
    await event(tester, 'voicePill:cardClosed');
    expect(phone.wanted, isFalse);
    expect(phone.answers, hasLength(2));
  });

  testWidgets('answered with the phone locked: over the app once unlocked, or '
      'on home', (tester) async {
    await start(tester);
    phone.outcomes = ['waits', 'waits', 'shown'];
    await type(tester, 'long job');
    await leave(tester);
    await finish(tester);
    expect(phone.answers, hasLength(1));
    await event(tester, 'screenOn');
    await tester.pump(const Duration(seconds: 1));
    expect(phone.answers, hasLength(2));
    await event(tester, 'screenOn');
    await comeBack(tester);
    expect(phone.answers, hasLength(2), reason: 'home shows it');
    expect(phone.wanted, isFalse);
    expect(find.byKey(const ValueKey('blob-full-agent')), findsOneWidget);
  });

  testWidgets('stopped: the pill goes, nothing opens', (tester) async {
    await start(tester);
    ending = const AgentActivity(ActivityState.done, title: 'stopped');
    await type(tester, 'long job');
    await leave(tester);
    await finish(tester);
    expect(phone.answers, isEmpty);
    expect(phone.wanted, isFalse);
  });

  testWidgets('failed: the error opens like an answer', (tester) async {
    await start(tester);
    ending = const AgentActivity(ActivityState.failed, title: 'failed');
    await type(tester, 'long job');
    await leave(tester);
    await finish(tester);
    expect(phone.answers, hasLength(1));
  });

  testWidgets('a second line while one runs does not end its pill', (
    tester,
  ) async {
    await start(tester);
    await type(tester, 'first');
    final first = turn;
    agent.debugPrompt = (_) async => null; // "still answering"
    await type(tester, 'second');
    await leave(tester);
    expect(phone.wanted, isTrue);
    first.complete();
    await tester.pump();
    await tester.pump();
    expect(phone.answers, hasLength(1));
  });

  testWidgets('summoned with the side button mid-run it is the ready pill, as '
      'before', (tester) async {
    await start(tester);
    await type(tester, 'long job');
    await leave(tester);
    await event(tester, 'assistReady');
    expect(phone.pills.last['ready'], isTrue);
    expect(phone.pills.last['auto'], isFalse);
    await finish(tester);
    expect(phone.answers, isEmpty);
    expect(phone.texts.single, contains('answer to long job'));
    expect(phone.pills.last['ready'], isTrue, reason: 'still up');
  });
}
