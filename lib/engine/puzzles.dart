import 'dart:math' as math;

/// One random puzzle shown before reels blocking can be turned off.
class Puzzle {
  const Puzzle({required this.question, required this.answer, this.numeric = true});

  /// What is shown, e.g. "47 × 86 = ?".
  final String question;

  /// The expected answer as typed (digits, or letters for [numeric] false).
  final String answer;

  /// Number keyboard when true, letters when false.
  final bool numeric;

  /// Spaces and letter case are ignored; a leading "+" or "x =" is not needed.
  bool check(String input) =>
      _normalise(input) == _normalise(answer);

  static String _normalise(String s) =>
      s.replaceAll(RegExp(r'\s+'), '').toUpperCase();
}

/// Makes random puzzles. Each one needs a little real thought (no copying the
/// question): mental or phone-calculator arithmetic, a number pattern, or a
/// random code typed backwards. Pass a seeded [math.Random] in tests.
class PuzzleGenerator {
  PuzzleGenerator([math.Random? random]) : _r = random ?? math.Random.secure();
  final math.Random _r;

  // No 0/O, 1/I: the code must be readable on a phone in any font.
  static const _codeLetters = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  int _between(int lo, int hi) => lo + _r.nextInt(hi - lo + 1);

  Puzzle next() => switch (_r.nextInt(5)) {
    0 => _multiply(),
    1 => _chain(),
    2 => _equation(),
    3 => _sequence(),
    _ => _backwards(),
  };

  Puzzle _multiply() {
    final a = _between(23, 98), b = _between(23, 98);
    return Puzzle(question: '$a × $b = ?', answer: '${a * b}');
  }

  Puzzle _chain() {
    final a = _between(12, 39), b = _between(6, 19), c = _between(101, 399), d = _between(11, 89);
    return Puzzle(question: '$a × $b − $c + $d = ?', answer: '${a * b - c + d}');
  }

  Puzzle _equation() {
    final a = _between(3, 13), x = _between(4, 29), b = _between(11, 99);
    return Puzzle(question: '${a}x + $b = ${a * x + b}\nx = ?', answer: '$x');
  }

  Puzzle _sequence() {
    // Differences that grow by a fixed step: 4, 7, 13, 22, 34, ? (+3, +6, +9, +12, +15).
    final start = _between(2, 30), first = _between(1, 9), step = _between(2, 7);
    final terms = <int>[start];
    for (var i = 0; i < 5; i++) {
      terms.add(terms.last + first + step * i);
    }
    final shown = terms.take(5).join(', ');
    return Puzzle(question: 'Next number?\n$shown, ?', answer: '${terms[5]}');
  }

  Puzzle _backwards() {
    final code = String.fromCharCodes([
      for (var i = 0; i < 10; i++) _codeLetters.codeUnitAt(_r.nextInt(_codeLetters.length)),
    ]);
    final shown = '${code.substring(0, 5)} ${code.substring(5)}';
    return Puzzle(
      question: 'Type this backwards\n$shown',
      answer: code.split('').reversed.join(),
      numeric: false,
    );
  }
}
