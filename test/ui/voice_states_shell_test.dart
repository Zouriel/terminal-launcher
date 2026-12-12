import 'dart:async';
import 'dart:io';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'package:terminal_launcher/core/agent_platform.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';

import '../engine/shell_test.dart' show FakePlatform;
import 'fake_shell.dart';

/// The phone as the shell sees it in voice mode on the phone's own speech:
/// Linux with claude logged in, the mic allowed, the app's listen (whose
/// speech events come on the platform's event stream) and speaking, both
/// held open by the test.
class _VoicePhone extends FakePlatform implements AgentPlatform, VoiceListenPlatform {
  _VoicePhone(this.root, this.data) {
    permissions[LauncherPermission.mic] = true;
  }
  final String root;
  final String data;
  Completer<({bool ok, String text})>? listen;
  Completer<({bool ok, String text})>? say;
  final said = <String>[];

  @override
  Future<bool> bootstrapInstalled() async => true;
  @override
  Future<String> privateDir() async => data;
  @override
  Future<AslCommand?> userlandExec(List<String> argv, {String? cwd}) async =>
      AslCommand(executable: 'proot', arguments: argv, environment: const {}, workingDirectory: root);
  @override
  Future<({bool ok, String text})> voiceListen(int seconds) => (listen = Completer()).future;
  @override
  Future<({bool ok, String text})> speech(List<String> args) {
    if (args.first == 'say') {
      said.add(args[1]);
      return (say = Completer()).future;
    }
    return Future.value((ok: false, text: 'no speech heard'));
  }

  @override
  Future<void> speechStop() async {}
  @override
  Future<bool> agyAudio(bool on) async => true;
  @override
  Future<void> agyAudioMute(bool on) async {}
  @override
  Future<void> voiceReadyTone() async {}
  @override
  Future<bool> screenInteractive() async => true;
}

void main() {
  late Directory root;
  late Directory data;
  setUp(() {
    root = Directory.systemTemp.createTempSync('tl-arch');
    data = Directory.systemTemp.createTempSync('tl-data');
    File('${root.path}/root/.local/bin/claude').createSync(recursive: true);
    File('${root.path}/root/.claude/.credentials.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
  });
  tearDown(() {
    root.deleteSync(recursive: true);
    data.deleteSync(recursive: true);
  });

  testWidgets('the rail line shows each voice state as the real listen, speech events and answer go by; no edge glow', (tester) async {
    final phone = _VoicePhone(root.path, data.path);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(shell: FakeShell(), platform: phone),
      ),
    );
    // The agent finds Linux and claude (real file checks).
    Future<void> settle([int ms = 50]) async {
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));
    }

    await settle(100);
    await settle(100);
    Finder line(String state) => find.bySemanticsLabel(RegExp('voice: $state'));

    // The prompt's mic: voice on.
    await tester.tap(find.byKey(const ValueKey('voice-button')));
    await settle();
    expect(phone.listen, isNotNull, reason: 'listening with the app\'s own listen');
    expect(find.byKey(const ValueKey('voice-rail-line')), findsOneWidget);
    expect(line('listening'), findsOneWidget);

    // The recognizer hears the user start: "you're speaking"; they stop: listening.
    phone.eventsController.add('voiceSpeech:start');
    await settle();
    expect(line("you're speaking"), findsOneWidget);
    phone.eventsController.add('voiceSpeech:end');
    await settle();
    expect(line('listening'), findsOneWidget);
    phone.eventsController.add('voiceSpeech:start');
    await settle();
    expect(line("you're speaking"), findsOneWidget);

    // The words come back: the answer is worked out, then spoken.
    phone.listen!.complete((ok: true, text: 'bg black'));
    await settle();
    expect(phone.said, isNotEmpty);
    expect(line('speaking'), findsAtLeastNWidgets(1));
    phone.say!.complete((ok: true, text: 'said it'));
    await settle();
    expect(line('listening'), findsAtLeastNWidgets(1), reason: 'listening again, not still "you\'re speaking"');

    // Mic tap: muted.
    await tester.tap(find.byKey(const ValueKey('voice-button')));
    await settle();
    expect(line('muted'), findsAtLeastNWidgets(1));
    phone.eventsController.add('voiceSpeech:start');
    await settle();
    expect(line('muted'), findsAtLeastNWidgets(1), reason: 'muted wins');

    // The old edge glow and orb are gone for good.
    expect(find.byWidgetPredicate((w) => w.runtimeType.toString().contains('Glow')), findsNothing);

    // Hold the mic 3 s: voice ends.
    final g = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('voice-button'))));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 3100));
    await g.up();
    if (phone.listen != null && !phone.listen!.isCompleted) {
      phone.listen!.complete((ok: false, text: 'no speech heard'));
    }
    await settle();
    expect(find.byKey(const ValueKey('voice-rail-line')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await settle();
  });
}
