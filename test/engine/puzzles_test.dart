import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/engine/puzzles.dart';

/// Works the answer out from the question text alone, so a wrong `answer`
/// in the generator can't pass by agreeing with itself.
String solve(Puzzle p) {
  final q = p.question;
  final nums = [for (final m in RegExp(r'-?\d+').allMatches(q)) int.parse(m[0]!)];
  if (q.startsWith('Type this backwards')) {
    return q.split('\n')[1].replaceAll(' ', '').split('').reversed.join();
  }
  if (q.startsWith('Next number')) {
    final d = [for (var i = 1; i < nums.length; i++) nums[i] - nums[i - 1]];
    final step = d[1] - d[0];
    for (var i = 2; i < d.length; i++) {
      expect(d[i] - d[i - 1], step, reason: q);
    }
    return '${nums.last + d.last + step}';
  }
  if (q.contains('x =')) {
    // "ax + b = c": nums are a, b, c.
    final x = (nums[2] - nums[1]) / nums[0];
    expect(x, x.roundToDouble(), reason: q);
    return '${x.round()}';
  }
  if (q.contains('−')) return '${nums[0] * nums[1] - nums[2] + nums[3]}';
  return '${nums[0] * nums[1]}';
}

void main() {
  test('every kind of puzzle comes up, and each answer is right', () {
    final g = PuzzleGenerator(math.Random(7));
    final kinds = <String>{};
    for (var i = 0; i < 500; i++) {
      final p = g.next();
      final q = p.question;
      kinds.add(q.startsWith('Type') ? 'backwards' : q.startsWith('Next') ? 'sequence' : q.contains('x =') ? 'equation' : q.contains('−') ? 'chain' : 'multiply');
      expect(p.answer, solve(p), reason: p.question);
      expect(p.check(p.answer), isTrue);
      expect(p.check('${p.answer}9'), isFalse);
      expect(p.numeric, !p.question.startsWith('Type this backwards'));
    }
    expect(kinds.length, 5, reason: '$kinds');
  });

  test('answers ignore spaces and letter case, not the order', () {
    const p = Puzzle(question: 'Type this backwards\nABCDE FGHJK', answer: 'KJHGFEDCBA', numeric: false);
    expect(p.check(' kjhgf edcba '), isTrue);
    expect(p.check('ABCDEFGHJK'), isFalse);
    expect(p.check(''), isFalse);
  });

  test('backwards codes avoid look-alike characters', () {
    final g = PuzzleGenerator(math.Random(3));
    for (var i = 0; i < 300; i++) {
      final p = g.next();
      if (!p.numeric) expect(p.answer, isNot(matches(RegExp('[01OI]'))));
    }
  });

  test('two generators without a seed give different puzzles', () {
    final a = [for (final _ in List.filled(8, 0)) PuzzleGenerator().next().question];
    final b = [for (final _ in List.filled(8, 0)) PuzzleGenerator().next().question];
    expect(a, isNot(b));
  });
}
