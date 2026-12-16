import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/over_ending.dart';

void main() {
  group('OverEnding.parse', () {
    void ends(String said, String request) {
      final r = OverEnding.parse(said);
      expect(r.over, isTrue, reason: '"$said" ends with over');
      expect(r.text, request, reason: '"$said" without its over');
    }

    void stays(String said) {
      final r = OverEnding.parse(said);
      expect(r.over, isFalse, reason: '"$said" is not an ending');
      expect(r.text, said.trim());
    }

    test('a final standalone "over" is taken off', () {
      ends("message mom I'm on my way, over", "message mom I'm on my way");
      ends('Message mom I\'m on my way, over.', "Message mom I'm on my way");
      ends('turn on the torch. Over!', 'turn on the torch');
      ends('set a timer for ten minutes OVER', 'set a timer for ten minutes');
      ends('call the office, Over,', 'call the office');
      ends('what is the weather? over', 'what is the weather?');
      ends('play some jazz - over', 'play some jazz');
      ends('  send it now; over  ', 'send it now');
      // Without punctuation (speech recognizers often give none).
      ends("message mom I'm on my way over", "message mom I'm on my way");
      ends('check my battery over', 'check my battery');
    });

    test('"over and out" is the same', () {
      ends('text Sam I am late, over and out', 'text Sam I am late');
      ends('lights off over and out.', 'lights off');
      ends('turn it over and out', 'turn it');
      ends('Over and out', '');
    });

    test('"over" alone is an ending with nothing to send', () {
      ends('over', '');
      ends('Over.', '');
    });

    test('a question is not an ending', () {
      stays('over?');
      stays('is the game over?');
      stays('message mom I am on my way, over?');
      stays('game over is a good song?');
      stays('over and out?');
    });

    test('"over" inside the request, or going with the word before it, is not an ending', () {
      stays('turn it over please');
      stays('game over is a good song');
      stays('turn it over');
      stays('play game over');
      stays('the meeting is over');
      stays('come over');
      stays('start over.');
      stays('hand it over!');
      stays('is it over');
      stays('overview of my day');
      stays('take me to Dover');
      stays('hangover cures');
      stays('');
    });

    test('with punctuation before it, even those words end', () {
      ends('turn it over, over', 'turn it over');
      ends('play game over. Over.', 'play game over');
    });
  });

  group('OverEnding turns', () {
    test('an "over" turn ends voice when nothing new was heard', () {
      final o = OverEnding()..heard();
      o.beginTurn(over: true);
      expect(o.pending, isTrue);
      expect(o.endTurn(), isTrue);
      expect(o.endTurn(), isFalse, reason: 'once');
    });

    test('the user speaks again before the turn is done: voice stays on', () {
      final o = OverEnding()..heard();
      o.beginTurn(over: true);
      o.heard(); // a new utterance while the agent works
      expect(o.pending, isFalse);
      expect(o.endTurn(), isFalse);
      // That new utterance's own turn (not an "over" one) keeps voice on too.
      o.beginTurn(over: false);
      expect(o.endTurn(), isFalse);
    });

    test('the next utterance is itself an "over": only its own turn ends voice', () {
      final o = OverEnding()..heard();
      o.beginTurn(over: true);
      o.heard(); // "thanks, over", queued behind the first turn
      expect(o.endTurn(), isFalse, reason: 'the first turn: something new came');
      o.beginTurn(over: true);
      expect(o.endTurn(), isTrue);
    });

    test('a plain turn never ends voice; reset drops a pending ending', () {
      final o = OverEnding()..heard();
      o.beginTurn(over: false);
      expect(o.endTurn(), isFalse);
      o.beginTurn(over: true);
      o.reset();
      expect(o.endTurn(), isFalse);
    });
  });
}
