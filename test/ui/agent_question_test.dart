import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/agent_question.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'fake_shell.dart';

/// Records what the inline question sends back to Android.
class _Asks implements InlineAskPlatform {
  final calls = <String>[];
  @override
  Future<void> answerInlineAsk(String token, String answer) async => calls.add('answer $token $answer');
  @override
  Future<void> pickInlineAskImage(String token, int index) async => calls.add('image $token $index');
  @override
  Future<void> dismissInlineAsk(String token) async => calls.add('dismiss $token');
  @override
  Future<void> browseInlineAskPhotos(String token) async => calls.add('browse $token');
  @override
  Future<void> touchInlineAsk(String token) async => calls.add('touch $token');
  @override
  Future<Uint8List?> inlineAskImage(String token, int index, {int size = 480}) async => null;
}

/// A launcher platform with events, that also answers inline questions.
class _Platform extends _Asks implements PlatformServices {
  @override
  Future<void> setOverlayTheme(String theme) async {}
  final eventsController = StreamController<String>.broadcast();
  final musicEventsController = StreamController<MusicState?>.broadcast();

  void dispose() {
    eventsController.close();
    musicEventsController.close();
  }

  @override
  Stream<String> get events => eventsController.stream;
  @override
  Stream<MusicState?> get musicEvents => musicEventsController.stream;
  @override
  Future<MusicState?> currentMusicState() async => null;
  @override
  Future<Uint8List?> systemWallpaper(int maxWidth) async => null;
  @override
  Future<void> setShowSystemWallpaper(bool show) async {}
  @override
  Future<SystemUsage?> systemUsage() async => null;
  @override
  Future<List<AppInfo>> listApps() async => const [];
  @override
  Future<bool> hasPermission(LauncherPermission p) async => false;
  @override
  Future<void> setTerminalSessions(int count) async {}
  @override
  Future<AslCommand?> userlandShell(String? cwd) async => null;
  @override
  Future<bool> bootstrapInstalled() async => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _event(Map<String, Object?> json) => '${InlineAsk.showPrefix}${jsonEncode(json)}';

final _card = find.byKey(const ValueKey('ask-card'));

Future<void> _pumpCard(WidgetTester tester, InlineAsk ask, _Asks asks, {String description = '', List<bool>? answered}) async {
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    UiApp(
      theme: UiThemeName.dark,
      home: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: 340,
          child: AgentQuestionCard(
            ask: ask,
            platform: asks,
            description: () => description,
            onAnswered: () => answered?.add(true),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('InlineAsk events', () {
    test('parses each mode', () {
      final options = InlineAsk.parse(_event({'token': '7', 'question': 'Which?', 'kind': 'options', 'options': ['A', 'B'], 'images': 0}))!;
      expect(options.token, '7');
      expect(options.kind, InlineAskKind.options);
      expect(options.options, ['A', 'B']);
      expect(options.pictures, isFalse);

      final text = InlineAsk.parse(_event({'token': '8', 'question': 'Name?', 'kind': 'text'}))!;
      expect(text.kind, InlineAskKind.text);
      expect(text.wantsTyping, isTrue);

      final auth = InlineAsk.parse(_event({'token': '9', 'question': 'Log in', 'kind': 'auth', 'dismissAuth': true}))!;
      expect(auth.kind, InlineAskKind.auth);
      expect(auth.dismissAuth, isTrue);

      final one = InlineAsk.parse(_event({'token': '1', 'question': 'This?', 'kind': 'text', 'images': 1, 'confirm': true}))!;
      expect(one.pictures, isTrue);
      expect(one.confirm, isTrue);

      final many = InlineAsk.parse(_event({'token': '2', 'question': 'Which photo?', 'kind': 'text', 'images': 3}))!;
      expect(many.images, 3);
      expect(many.confirm, isFalse);
    });

    test('ignores other events and broken ones', () {
      expect(InlineAsk.parse('homePressed'), isNull);
      expect(InlineAsk.parse('${InlineAsk.showPrefix}{oops'), isNull);
      expect(InlineAsk.parse(_event({'token': '', 'question': 'x'})), isNull);
    });

    test('end names its token', () {
      expect(InlineAsk.endToken('phoneAskEnd:123'), '123');
      expect(InlineAsk.endToken('phoneAsk:{}'), isNull);
    });
  });

  group('a line typed in the prompt', () {
    test('answers a text question as typed', () {
      const ask = InlineAsk(token: 't', question: 'Name?');
      expect(ask.typedAnswer('  Sam\n'), 'Sam');
      expect(ask.typedAnswer('   '), isNull);
    });

    test('answers options by name or number, else not', () {
      const ask = InlineAsk(token: 't', question: '?', kind: InlineAskKind.options, options: ['Red', 'Blue']);
      expect(ask.typedAnswer('blue'), 'Blue');
      expect(ask.typedAnswer('1'), 'Red');
      expect(ask.typedAnswer('green'), isNull);
      expect(ask.typedAnswer('3'), isNull);
    });

    test('answers auth with done', () {
      const ask = InlineAsk(token: 't', question: '?', kind: InlineAskKind.auth);
      expect(ask.typedAnswer('done'), 'done');
      expect(ask.typedAnswer('OK'), 'done');
      expect(ask.typedAnswer('what?'), isNull);
    });

    test('answers a picture: yes, no, or what was meant', () {
      const one = InlineAsk(token: 't', question: '?', images: 1, confirm: true);
      expect(one.typedAnswer('yes'), 'yes');
      expect(one.typedAnswer('no'), 'no');
      expect(one.typedAnswer('no, the red one'), 'no: the red one');
      expect(one.typedAnswer('the red one'), 'no: the red one');
      const many = InlineAsk(token: 't', question: '?', images: 3);
      expect(many.typedAnswer('none of these'), 'no');
      expect(many.typedAnswer('yes'), 'no: yes');
    });
  });

  group('the question card', () {
    testWidgets('options: chips answer with the option', (tester) async {
      final asks = _Asks();
      final answered = <bool>[];
      await _pumpCard(tester, const InlineAsk(token: 'q1', question: 'Which colour?', kind: InlineAskKind.options, options: ['Red', 'Blue']), asks, answered: answered);
      expect(find.text('Which colour?'), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-option-0')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ask-option-1')));
      await tester.pump();
      expect(asks.calls, ['touch q1', 'answer q1 Blue']);
      expect(answered, [true]);
      // Only once, however many taps.
      await tester.tap(find.byKey(const ValueKey('ask-option-0')));
      await tester.pump();
      expect(asks.calls.where((c) => c.startsWith('answer')), hasLength(1));
    });

    testWidgets('text: points at the prompt', (tester) async {
      final asks = _Asks();
      await _pumpCard(tester, const InlineAsk(token: 'q2', question: 'Your name?'), asks);
      expect(find.byKey(const ValueKey('ask-type-hint')), findsOneWidget);
      expect(find.textContaining('Type your answer'), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-option-0')), findsNothing);
    });

    testWidgets('auth: Done answers done', (tester) async {
      final asks = _Asks();
      await _pumpCard(tester, const InlineAsk(token: 'q3', question: 'Log in, then tap Done', kind: InlineAskKind.auth), asks);
      await tester.tap(find.byKey(const ValueKey('ask-done')));
      await tester.pump();
      expect(asks.calls.last, 'answer q3 done');
    });

    testWidgets('the cross dismisses', (tester) async {
      final asks = _Asks();
      await _pumpCard(tester, const InlineAsk(token: 'q4', question: 'Sure?', kind: InlineAskKind.options, options: ['Yes', 'No']), asks);
      await tester.tap(find.byKey(const ValueKey('ask-dismiss')));
      await tester.pump();
      expect(asks.calls.last, 'dismiss q4');
    });

    testWidgets('one picture: Use this is yes, Not this sends the description', (tester) async {
      final asks = _Asks();
      await _pumpCard(tester, const InlineAsk(token: 'q5', question: 'This receipt?', images: 1, confirm: true), asks, description: 'the one from Monday');
      expect(find.byKey(const ValueKey('ask-thumb-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('ask-yes')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ask-no')));
      await tester.pump();
      expect(asks.calls.last, 'answer q5 no: the one from Monday');

      final yes = _Asks();
      await _pumpCard(tester, const InlineAsk(token: 'q6', question: 'This receipt?', images: 1, confirm: true), yes);
      await tester.tap(find.byKey(const ValueKey('ask-yes')));
      await tester.pump();
      expect(yes.calls.last, 'answer q6 yes');
    });

    testWidgets('several pictures: pick a thumbnail, Use this; browse; none', (tester) async {
      final asks = _Asks();
      await _pumpCard(tester, const InlineAsk(token: 'q7', question: 'Which photo?', images: 3), asks);
      expect(find.byKey(const ValueKey('ask-thumb-2')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ask-browse')));
      await tester.pump();
      expect(asks.calls.last, 'browse q7');
      await tester.tap(find.byKey(const ValueKey('ask-thumb-1')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('ask-use')));
      await tester.pump();
      expect(asks.calls.last, 'image q7 1');

      final none = _Asks();
      await _pumpCard(tester, const InlineAsk(token: 'q8', question: 'Which photo?', images: 2), none);
      await tester.tap(find.byKey(const ValueKey('ask-none')));
      await tester.pump();
      expect(none.calls.last, 'answer q8 no');
    });
  });

  group('in the launcher', () {
    Future<_Platform> pumpShell(WidgetTester tester) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1170, 2532);
      addTearDown(tester.view.reset);
      final platform = _Platform();
      addTearDown(platform.dispose);
      await tester.pumpWidget(
        UiApp(
          theme: UiThemeName.dark,
          home: TerminalShell(shell: FakeShell(), platform: platform, clock: () => DateTime(2026, 1, 2, 9, 41)),
        ),
      );
      await tester.pump();
      await tester.pump();
      return platform;
    }

    Future<void> send(WidgetTester tester, _Platform platform, String event) async {
      platform.eventsController.add(event);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
    }

    Future<void> cleanup(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    }

    testWidgets('the question shows in the agent blob; the prompt answers it', (tester) async {
      final platform = await pumpShell(tester);
      await send(tester, platform, _event({'token': '42', 'question': 'What should I call the file?', 'kind': 'text', 'images': 0}));
      expect(_card, findsOneWidget);
      expect(find.ancestor(of: _card, matching: find.byKey(const ValueKey('rail-blob'))), findsOneWidget);
      expect(find.text('What should I call the file?'), findsOneWidget);

      await tester.enterText(find.byType(EditableText).first, 'notes.md');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(platform.calls, contains('answer 42 notes.md'));
      expect(_card, findsNothing);
      // The line went to the question, not to the shell.
      expect(tester.widget<EditableText>(find.byType(EditableText).first).controller.text, isEmpty);
      await cleanup(tester);
    });

    testWidgets('an option tapped in the blob answers; the end event clears a question answered elsewhere', (tester) async {
      final platform = await pumpShell(tester);
      await send(tester, platform, _event({'token': '5', 'question': 'Proceed?', 'kind': 'options', 'options': ['Yes', 'No'], 'images': 0}));
      await tester.tap(find.byKey(const ValueKey('ask-option-0')));
      await tester.pump(const Duration(milliseconds: 600));
      expect(platform.calls, contains('answer 5 Yes'));
      expect(_card, findsNothing);

      // Answered in the pill, by voice or timed out: Android ends it.
      await send(tester, platform, _event({'token': '6', 'question': 'Again?', 'kind': 'auth', 'images': 0}));
      expect(_card, findsOneWidget);
      await send(tester, platform, '${InlineAsk.endPrefix}6');
      expect(_card, findsNothing);
      await cleanup(tester);
    });

    testWidgets('an end for another question leaves this one', (tester) async {
      final platform = await pumpShell(tester);
      await send(tester, platform, _event({'token': '10', 'question': 'Ready?', 'kind': 'auth', 'images': 0}));
      await send(tester, platform, '${InlineAsk.endPrefix}9');
      expect(_card, findsOneWidget);
      await cleanup(tester);
    });

    testWidgets('an option typed by name in the prompt answers', (tester) async {
      final platform = await pumpShell(tester);
      await send(tester, platform, _event({'token': '11', 'question': 'Red or blue?', 'kind': 'options', 'options': ['Red', 'Blue'], 'images': 0}));
      await tester.enterText(find.byType(EditableText).first, 'blue');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 600));
      expect(platform.calls, contains('answer 11 Blue'));
      await cleanup(tester);
    });
  });
}
