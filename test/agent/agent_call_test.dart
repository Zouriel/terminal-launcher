import 'dart:async';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_call.dart';
import 'package:terminal_launcher/core/agent_platform.dart';

import 'speech_server_test.dart' show FakeAudio, ServerProcess;

class _Phone implements AgentCallPlatform {
  Future<void> Function(Map<Object?, Object?> event)? handler;
  final told = <String>[];
  @override
  void setAgentCallHandler(
    Future<void> Function(Map<Object?, Object?> event)? h,
  ) => handler = h;
  @override
  Future<void> agentCallEvent(String event, [String text = '']) async =>
      told.add('$event $text'.trim());
}

Future<void> _wait([int ms = 15]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  late _Phone phone;
  late FakeAudio audio;
  late List<ServerProcess> servers;
  late List<String> spoken, listens, voiceOffs;
  late List<(String, List<String>)> logged;
  late AgentCalls calls;
  var hasServer = true;

  void make({
    Duration filler = const Duration(minutes: 1),
    Duration gone = const Duration(minutes: 1),
  }) {
    phone = _Phone();
    audio = FakeAudio();
    servers = [];
    spoken = [];
    listens = [];
    voiceOffs = [];
    logged = [];
    calls = AgentCalls(
      platform: phone,
      audio: audio,
      exec: (argv) async => AslCommand(
        executable: argv.first,
        arguments: argv.sublist(1),
        environment: const {},
        workingDirectory: '/',
      ),
      start: (_) async {
        final p = ServerProcess();
        servers.add(p);
        return p;
      },
      server: () => hasServer ? (target: 'me@box', command: 'speech') : null,
      phoneSpeech: (t) async {
        spoken.add(t);
        return true;
      },
      phoneListen: () async {
        await _wait(5);
        return listens.isEmpty
            ? (ok: false, text: 'no speech')
            : (ok: true, text: listens.removeAt(0));
      },
      voiceOff: () async => voiceOffs.add('off'),
      log: (from, lines) => logged.add((from, lines)),
      fillerAfter: filler,
      agentGoneAfter: gone,
    );
    addTearDown(calls.dispose);
  }

  setUp(() => hasServer = true);
  Future<void> event(String e, [String text = '']) =>
      phone.handler!({'event': e, 'from': text, 'text': text, 'on': text == 'on'});
  List<Object?> says() => [
    for (final m in servers.last.messages)
      if (m['type'] == 'say') m['text'],
  ];

  test('connects while it rings, but the mic opens only once picked up; the agent speaks first', () async {
    make();
    await event('ringing', 'workhost');
    await _wait();
    expect(servers.single.messages.first, containsPair('greet', 'wait'));
    servers.single.json({'type': 'ready'});
    await _wait();
    expect(audio.started, 0);
    expect(calls.talking, isFalse);
    expect(phone.told, isEmpty);

    await event('answered');
    await event('say', 'The build is done.');
    await _wait();
    expect(voiceOffs, ['off']);
    expect(audio.started, 1);
    expect(calls.talking, isTrue);
    expect(phone.told, ['up']);
    expect(says(), ['The build is done.']);
    expect(servers.single.types, isNot(contains('greet')));

    servers.single.json({'type': 'transcript', 'text': 'great, ship it'});
    await _wait();
    expect(phone.told.last, 'heard great, ship it');
    await event('say', 'Shipping.');
    await _wait();
    expect(says().last, 'Shipping.');
    await event('mute', 'on');
    expect(servers.single.messages.last, {'type': 'mute', 'on': true});

    // Hung up on the phone.
    await event('stopped');
    await _wait(60);
    expect(servers.single.inputClosed, isTrue);
    expect(audio.stopped, 1);
    expect(calls.talking, isFalse);
    expect(logged.single.$1, 'workhost');
    expect(logged.single.$2, ['workhost: The build is done.', 'You: great, ship it', 'workhost: Shipping.']);
  });

  test('tells the phone while the user speaks, and that it ended only after the words', () async {
    make();
    await event('ringing', 'pc');
    await event('answered');
    await _wait();
    servers.single.json({'type': 'ready'});
    await _wait();
    servers.single.json({'type': 'speech'});
    await _wait();
    servers.single.json({'type': 'transcript', 'text': 'wait'});
    await _wait();
    servers.single.json({'type': 'speech'});
    await _wait();
    servers.single.json({'type': 'ignored'});
    await _wait();
    expect(phone.told, ['up', 'speaking on', 'heard wait', 'speaking off', 'speaking on', 'speaking off']);
  });

  test('said before the server is ready: spoken once it is', () async {
    make();
    await event('ringing', 'pc');
    await event('answered');
    await event('say', 'Hello.');
    await _wait();
    expect(says(), isEmpty);
    servers.single.json({'type': 'ready'});
    await _wait();
    expect(says(), ['Hello.']);
  });

  test('declined or not picked up: the server goes, no mic, nothing logged', () async {
    make();
    await event('ringing', 'pc');
    await _wait();
    servers.single.json({'type': 'ready'});
    await event('stopped');
    await _wait(60);
    expect(servers.single.inputClosed, isTrue);
    expect(audio.started, 0);
    expect(logged, isEmpty);
    expect(phone.told, isEmpty);
  });

  test('"bye" hangs up; the agent\'s last words are heard before it ends', () async {
    make();
    await event('ringing', 'pc');
    await event('answered');
    await _wait();
    servers.single.json({'type': 'ready'});
    await _wait();
    servers.single.json({'type': 'transcript', 'text': 'Bye.'});
    await _wait(60);
    expect(phone.told, ['up', 'heard Bye.', 'hungUp']);

    await event('ringing', 'pc');
    await event('answered');
    await _wait();
    servers.last.json({'type': 'ready'});
    await _wait();
    final ending = event('end', 'Talk later.');
    await _wait();
    expect(says(), ['Talk later.']);
    audio.events.add(true);
    await _wait(150);
    expect(servers.last.inputClosed, isFalse, reason: 'still speaking');
    audio.events.add(false);
    await ending;
    expect(phone.told.last, 'ended');
    await _wait(60);
    expect(servers.last.inputClosed, isTrue);
  });

  test('no server, or one that fails: the phone\'s own voice takes the call', () async {
    hasServer = false;
    make();
    await event('ringing', 'pc');
    await _wait();
    expect(phone.told, isEmpty, reason: 'it still rings');
    listens.add('who is it');
    await event('answered');
    await event('say', 'Hi, it is me.');
    await _wait(60);
    expect(spoken, ['Hi, it is me.']);
    expect(phone.told, ['up the phone\'s own voice (no voice server set up)', 'heard who is it']);
    listens.add('goodbye');
    await _wait(60);
    expect(phone.told, hasLength(2), reason: 'it does not listen while the agent thinks');
    await event('say', 'Your agent.');
    await _wait(400);
    expect(phone.told.last, 'hungUp');

    hasServer = true;
    make();
    await event('ringing', 'pc');
    await _wait();
    servers.single.err('connect timed out');
    servers.single.exit(255);
    await _wait(30);
    expect(phone.told, isEmpty);
    await event('answered');
    await event('say', 'Hello.');
    await _wait(60);
    expect(phone.told.first, contains('connect timed out'));
    expect(spoken, ['Hello.']);
  });

  test('the server dies in the middle: the phone\'s voice goes on', () async {
    make();
    await event('ringing', 'pc');
    await event('answered');
    await _wait();
    servers.single.json({'type': 'ready'});
    await _wait();
    servers.single.err('Connection reset');
    servers.single.exit(255);
    await _wait(60);
    expect(calls.talking, isTrue);
    await event('say', 'Still here.');
    await _wait(30);
    expect(spoken, ['Still here.']);
  });

  test('a silent agent: one short word, then the call ends', () async {
    make(filler: const Duration(milliseconds: 40), gone: const Duration(milliseconds: 80));
    await event('ringing', 'pc');
    await event('answered');
    await _wait();
    servers.single.json({'type': 'ready'});
    await _wait();
    servers.single.json({'type': 'transcript', 'text': 'and?'});
    await _wait(80);
    expect(says(), ['One moment.']);
    await _wait(80);
    expect(says(), hasLength(2));
    audio.events.add(true);
    await _wait(10);
    audio.events.add(false);
    await _wait(250);
    expect(phone.told.last, 'ended the agent stopped answering');
  });
}
