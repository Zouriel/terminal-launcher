import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/ui/terminal_links.dart';

void main() {
  test('the link under the tapped column, without trailing punctuation', () {
    final rows = ['see https://example.com/a?b=1. ok'];
    expect(linkAt(rows, [false], 0, 4), 'https://example.com/a?b=1');
    expect(linkAt(rows, [false], 0, 28), 'https://example.com/a?b=1');
    expect(linkAt(rows, [false], 0, 29), isNull, reason: 'the full stop after it');
    expect(linkAt(rows, [false], 0, 2), isNull);
  });

  test('a link the terminal wrapped over two rows opens whole from either row', () {
    // A 20-column screen: the second row continues the first.
    final rows = ['open https://exampl', 'e.com/login now    '];
    final wrapped = [false, true];
    expect(linkAt(rows, wrapped, 0, 10), 'https://example.com/login');
    expect(linkAt(rows, wrapped, 1, 3), 'https://example.com/login');
    // Without the wrap flag it still continues (a program broke the line at
    // the edge), but not when the next row is far indented, i.e. separate text.
    expect(linkAt(rows, [false, false], 1, 3), 'https://example.com/login');
    expect(linkAt([rows[0], '          e.com now'], [false, false], 0, 8), 'https://exampl');
  });

  test('brackets: a closing one is kept only when the link opened it', () {
    expect(trimLink('https://x.org/a_(b))'), 'https://x.org/a_(b)');
    expect(trimLink('https://x.org/a)'), 'https://x.org/a');
    expect(trimLink('https://x.org/a".'), 'https://x.org/a');
    expect(linkAt(['(www.example.com)'], [false], 0, 3), 'https://www.example.com');
  });

  // Rows as the terminal holds them: every row padded to the screen width.
  List<String> screen(int width, List<String> rows) => [for (final r in rows) r.padRight(width)];

  const reported = 'https://me.invites.blog/r/design/H5lsOZn_Ju1UJ5eIheBzgyRuY_u-KJq7D_n_2r5qaKw';

  test('the reported link: underscores and hyphens are part of it', () {
    final rows = screen(100, ['Open it: $reported']);
    expect(linkAt(rows, [false], 0, 12), reported);
    // Tapping after an underscore, near the end, gives the same whole link.
    expect(linkAt(rows, [false], 0, 9 + reported.length - 2), reported);
  });

  test('every RFC 3986 character stays in; sentence punctuation after it does not', () {
    const url = "https://ex.com/a-b_c.d~e/f;g=h,i?q=1&r=%20x+y&s=(t)&u=a:b@c!d\$e*f'g#frag";
    expect(linkAt(screen(120, ['see $url.']), [false], 0, 6), url);
    expect(linkAt(screen(120, ['($url)']), [false], 0, 3), url);
    expect(linkAt(screen(120, ['"$url",']), [false], 0, 3), url);
    expect(linkAt(screen(120, ['**$url**']), [false], 0, 4), url);
    // IPv6 hosts keep their brackets.
    expect(linkAt(screen(60, ['go http://[::1]:8080/x_y now']), [false], 0, 5), 'http://[::1]:8080/x_y');
  });

  test('a long link the terminal wrapped is whole from every row', () {
    // 30 columns: the link runs over three rows, each marked as wrapped.
    final line = 'link: $reported done';
    final rows = <String>[];
    for (var i = 0; i < line.length; i += 30) {
      rows.add(line.substring(i, i + 30 > line.length ? line.length : i + 30));
    }
    final padded = screen(30, rows);
    final wrapped = [false, for (var i = 1; i < padded.length; i++) true];
    for (var y = 0; y < padded.length; y++) {
      final x = y == 0 ? 10 : 2;
      expect(linkAt(padded, wrapped, y, x), reported, reason: 'row $y');
    }
  });

  test('a program that breaks the line itself (Claude Code): the link continues on the next row', () {
    // 61 columns, the reported case: the first row ends at the screen edge,
    // the rest comes on the next rows after a two-space indent, with no wrap flag.
    const lead = '⏺ Done. Open it at: ';
    final first = lead + reported.substring(0, 61 - lead.length);
    final rest = reported.substring(61 - lead.length);
    final rows = screen(61, [first, '  $rest', '', '  Anything else?']);
    final wrapped = [false, false, false, false];
    expect(first.length, 61);
    expect(linkAt(rows, wrapped, 0, lead.length + 3), reported);
    expect(linkAt(rows, wrapped, 1, 4), reported, reason: 'tapped on the second row');
    expect(linkAt(rows, wrapped, 1, 0), isNull, reason: 'the indent is not the link');
    expect(linkAt(rows, wrapped, 3, 4), isNull);
  });

  test('a link that ends before the edge is never joined to the next row', () {
    final rows = screen(40, ['see https://example.com/a_b', 'next_line_of_text']);
    expect(linkAt(rows, [false, false], 0, 6), 'https://example.com/a_b');
    expect(linkAt(rows, [false, false], 1, 2), isNull);
    // Ending at the edge but followed by a blank row or prose after a wide gap.
    final edge = screen(24, ['x https://example.com/abc', '', 'more']);
    expect(edge[0].length, 25);
    expect(linkAt(edge, [false, false, false], 0, 4), 'https://example.com/abc');
    final gap = screen(25, ['x https://example.com/abc', '            words']);
    expect(linkAt(gap, [false, false], 0, 4), 'https://example.com/abc');
  });
}
