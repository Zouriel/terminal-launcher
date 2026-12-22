import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/core.dart';

void main() {
  late Terminal t;
  late StringBuffer replies;

  void open([int cols = 10, int rows = 5, int maxLines = 100]) {
    t = Terminal(maxLines: maxLines)..resize(cols, rows);
    replies = StringBuffer();
    t.onOutput = replies.write;
  }

  setUp(open);

  /// The rows on the screen, without the scrollback.
  List<String> screen() => [
    for (var i = t.buffer.scrollBack; i < t.buffer.height; i++)
      t.buffer.lines[i].getText().trimRight(),
  ];
  List<String> all() => [
    for (var i = 0; i < t.buffer.height; i++)
      t.buffer.lines[i].getText().trimRight(),
  ];
  List<int> cursor() => [t.buffer.cursorX, t.buffer.cursorY];
  BufferLine row(int y) => t.buffer.lines[t.buffer.scrollBack + y];

  group('CSI parameters', () {
    test('CSI row H goes to column 1 of that row', () {
      t.write('top\x1b[3Hx');
      expect(screen(), ['top', '', 'x', '', '']);
    });

    test('an omitted parameter keeps its place', () {
      t.write('\x1b[3;3H\x1b[;5Ha');
      expect(screen()[0], '    a');
      t.write('\x1b[3;Hb\x1b[0;0Hc');
      expect(screen(), ['c   a', '', 'b', '', '']);
    });

    test('a count of 0 is 1', () {
      t.write('abc\r\x1b[0P');
      expect(screen()[0], 'bc');
    });

    test('CSI > 4 ; 2 m (modifyOtherKeys) is not a style', () {
      t.write('\x1b[>4;2mx');
      expect(row(0).getAttributes(0), 0);
    });

    test('CSI > 1 u and CSI ? u (kitty keyboard) do not move the cursor', () {
      t.write('ab\x1b[>1u\x1b[?u\x1b[<ucd');
      expect(screen()[0], 'abcd');
      expect(replies.toString(), '');
    });

    test('a sequence cut off by another one does not swallow it', () {
      t.write('\x1b[3\x1b[2Hx');
      expect(screen()[1], 'x');
    });
  });

  group('SGR', () {
    test('22 ends bold and faint', () {
      t.write('\x1b[1;2m\x1b[22mx');
      expect(row(0).getAttributes(0), 0);
    });

    test('subparameters: 4:3 is an underline, 4:0 is none', () {
      t.write('\x1b[4:3ma\x1b[4:0mb');
      expect(row(0).getAttributes(0), CellAttr.underline);
      expect(row(0).getAttributes(1), 0);
      expect(row(0).getBackground(0), 0);
    });

    test('colors with colons', () {
      t.write('\x1b[38:2::1:2:3ma\x1b[38:2:1:2:3mb\x1b[48:5:9mc');
      expect(row(0).getForeground(0), 0x010203 | CellColor.rgb);
      expect(row(0).getForeground(1), 0x010203 | CellColor.rgb);
      expect(row(0).getBackground(2), 9 | CellColor.palette);
    });

    test('the underline color is skipped, a cut-off color is ignored', () {
      t.write('\x1b[58;5;4ma\x1b[38mb\x1b[38;2;1mc');
      expect(row(0).getAttributes(0), 0);
      expect(screen()[0], 'abc');
    });
  });

  group('reports', () {
    test('the cursor position counts from 1', () {
      t.write('\x1b[6n\x1b[3;4H\x1b[6n\x1b[?6n');
      expect(replies.toString(), '\x1b[1;1R\x1b[3;4R\x1b[?3;4R');
    });

    test('DECRQM: set, reset, and not supported', () {
      t.write('\x1b[?25\$p\x1b[?2004\$p\x1b[?2026\$p\x1b[4\$p');
      expect(
        replies.toString(),
        '\x1b[?25;1\$y\x1b[?2004;2\$y\x1b[?2026;0\$y\x1b[4;2\$y',
      );
    });
  });

  test('DCS, APC and PM strings are not shown', () {
    t.write('a\x1bP+q544e\x1b\\b\x1b_Gi=1;x\x1b\\c\x1b^pm\x1b\\d\x1b#8e');
    expect(screen()[0], 'abcde');
  });

  test('CSI s and CSI u save and restore the cursor', () {
    t.write('ab\x1b[s\x1b[4;4H\x1b[uc');
    expect(screen()[0], 'abc');
  });

  test('tab stops: HTS sets one, CBT goes back', () {
    t.write('\x1b[4G\x1bH\r\tx\x1b[Zy');
    expect(screen()[0], '   y');
  });

  group('last column', () {
    test('the wrap waits, and moving left counts from the last column', () {
      t.write('0123456789\x1b[Dx');
      expect(screen()[0], '01234567x9');
      open();
      t.write('0123456789\bx');
      expect(screen()[0], '01234567x9');
    });

    test('a line feed ends the wait', () {
      t.write('0123456789\nx');
      expect(screen().take(3), ['0123456789', '         x', '']);
    });

    test('without autowrap text stays in the last column', () {
      t.write('\x1b[?7l0123456789ab');
      expect(screen().take(2), ['012345678b', '']);
    });

    test('a wide character that does not fit goes to the next row', () {
      t.write('012345678✅x');
      expect(screen().take(2), ['012345678', '✅x']);
      expect(row(1).isWrapped, isTrue);
    });
  });

  group('character width', () {
    test('zero-width characters take no cell and are kept', () {
      t.write('e\u0301x\u2764\ufe0fy');
      expect(cursor(), [4, 0]);
      expect(t.buffer.getText().trimRight(), 'e\u0301x\u2764\ufe0fy');
      expect(row(0).getWidth(0), 1);
    });

    test('Thaana vowel signs stay with their letters', () {
      const word = '\u078b\u07a8\u0788\u07ac\u0780\u07a8';
      t.write(word);
      expect(cursor(), [3, 0]);
      expect(screen()[0], word);
    });

    test('a mark in the last column belongs to that column', () {
      t.write('012345678e\u0301');
      expect(screen().take(2), ['012345678e\u0301', '']);
    });

    test('a mark after a wide character', () {
      t.write('✅\ufe0fx');
      expect(cursor(), [3, 0]);
      expect(screen()[0], '✅\ufe0fx');
    });

    test('overwriting half of a wide character removes it', () {
      t.write('✅\x1b[2Gx');
      expect(screen()[0], ' x');
    });

    test('skipped cells are blanks in the copied text', () {
      t.write('a\x1b[4Gb');
      expect(t.buffer.getText().trimRight(), 'a  b');
    });
  });

  group('erasing', () {
    test('EL 1 and ED 1 include the cursor', () {
      t.write('abcd\x1b[2G\x1b[1K');
      expect(screen()[0], '  cd');
      t.write('\x1b[2;1Habcd\x1b[2G\x1b[1J');
      expect(screen().take(2), ['', '  cd']);
    });

    test('erased cells keep the background only', () {
      t.write('\x1b[4;7;31;42m\x1b[K');
      expect(row(0).getAttributes(3), 0);
      expect(row(0).getForeground(3), 0);
      expect(row(0).getBackground(3), NamedColor.green | CellColor.named);
    });

    test('REP repeats the last character', () {
      t.write('─\x1b[4bx');
      expect(screen()[0], '─────x');
    });

    test('insert mode', () {
      t.write('abc\r\x1b[4hx\x1b[4ly');
      expect(screen()[0], 'xybc');
    });
  });

  group('scroll region', () {
    void fill() => t.write('1\r\n2\r\n3\r\n4\r\n5');

    test('setting it moves the cursor home', () {
      t.write('\x1b[3;3H\x1b[2;4r');
      expect(cursor(), [0, 0]);
    });

    test('a region without height is ignored', () {
      fill();
      t.write('\x1b[3;3r');
      expect(cursor(), [1, 4]);
      expect(t.buffer.marginBottom, 4);
    });

    test('a line feed below it does not scroll', () {
      fill();
      t.write('\x1b[1;3r\x1b[5H\nx');
      expect(all(), ['1', '2', '3', '4', 'x']);
    });

    test('a line feed at its bottom scrolls it only', () {
      fill();
      t.write('\x1b[1;3r\x1b[3H\nx');
      expect(all(), ['1', '2', '3', 'x', '4', '5']);
      open();
      fill();
      t.write('\x1b[2;4r\x1b[4H\nx');
      expect(all(), ['1', '3', '4', 'x', '5']);
    });

    test('SU and SD', () {
      fill();
      t.write('\x1b[2;4r\x1b[S');
      expect(screen(), ['1', '3', '4', '', '5']);
      t.write('\x1b[2T');
      expect(screen(), ['1', '', '', '3', '5']);
    });

    test('IL and DL', () {
      fill();
      t.write('\x1b[1;4r\x1b[2H\x1b[L');
      expect(screen(), ['1', '', '2', '3', '5']);
      t.write('\x1b[2M');
      expect(screen(), ['1', '3', '', '', '5']);
    });

    test('cursor up and down stop at its edges', () {
      t.write('\x1b[2;4r\x1b[3H\x1b[9A');
      expect(cursor(), [0, 1]);
      t.write('\x1b[9B');
      expect(cursor(), [0, 3]);
      t.write('\x1b[5H\x1b[9A');
      expect(cursor(), [0, 1]);
    });

    test('scrolled lines still know their row', () {
      fill();
      final anchor = t.buffer.createAnchor(0, 3);
      t.write('\x1b[2;5r\x1b[S');
      expect(anchor.attached, isTrue);
      expect(anchor.y, 2);
    });
  });

  test('the alternate screen starts at the same cursor position', () {
    t.write('\x1b[3;4H\x1b[?1049h');
    expect(cursor(), [3, 2]);
  });

  group('resize', () {
    test('rows with text below the cursor stay on the screen', () {
      t.write('1\r\n2\r\n3\r\n4\r\nfooter\x1b[2A');
      t.resize(10, 3);
      expect(all(), ['1', '2', '3', '4', 'footer']);
      expect(screen(), ['3', '4', 'footer']);
      expect(cursor(), [6, 0]);
      t.resize(10, 5);
      expect(screen(), ['1', '2', '3', '4', 'footer']);
      expect(cursor(), [6, 2]);
    });

    test('empty rows below the cursor go first', () {
      t.write('1\r\n2');
      t.resize(10, 3);
      expect(all(), ['1', '2', '']);
    });

    test('a new width after clearing the scrollback keeps the text', () {
      t.write('1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n7\x1b[3J');
      t.resize(12, 5);
      expect(all(), ['3', '4', '5', '6', '7']);
    });

    test('a saved cursor below the new bottom', () {
      t.write('\x1b[5H\x1b7');
      t.resize(10, 2);
      t.write('\x1b8x');
      expect(screen()[1], 'x');
    });
  });
}
