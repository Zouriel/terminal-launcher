part of '../terminal_shell.dart';

class _AsciiBanner extends StatefulWidget {
  const _AsciiBanner({
    required this.text,
    required this.glitch,
    this.active = true,
  });
  final String text;
  final bool glitch;
  final bool active;

  @override
  State<_AsciiBanner> createState() => _AsciiBannerState();
}

class _AsciiBannerState extends State<_AsciiBanner>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _jitter = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    if (!widget.glitch || !widget.active) return;
    _timer = Timer.periodic(const Duration(milliseconds: 2600), (_) {
      if (!mounted || !context.uiAnimate) return;
      setState(() => _jitter = true);
      Timer(const Duration(milliseconds: 250), () {
        if (mounted) setState(() => _jitter = false);
      });
    });
  }

  @override
  void didUpdateWidget(covariant _AsciiBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.glitch != widget.glitch ||
        oldWidget.active != widget.active) {
      _schedule();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _timer?.cancel();
    } else if (state == AppLifecycleState.resumed) {
      _schedule();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final rows = bannerBitmap(widget.text);
    return LayoutBuilder(
      builder: (_, constraints) {
        // Square cells (a cell is two terminal characters wide). The width of the
        // two panes is the limit; banners shorter than seven letters keep the
        // seven-letter cell size and are centred instead of growing taller.
        final columns = rows.first.length;
        final cell =
            constraints.maxWidth / math.max(columns, bannerColumnsFor(7));
        return SizedBox(
          width: constraints.maxWidth,
          height: cell * 5 + c.ui.space2 * 2,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: c.ui.space2),
            // Its own layer: the glitch redraws repaint only the banner.
            child: RepaintBoundary(
              child: CustomPaint(
                painter: AsciiBannerPainter(
                  rows: rows,
                  cell: cell,
                  color: c.ui.primary,
                  jitter: _jitter,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The banner alone, for tests.
@visibleForTesting
class TerminalBannerForTest extends StatelessWidget {
  const TerminalBannerForTest({super.key, required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => _AsciiBanner(text: text, glitch: false);
}

/// Columns used by [count] letters: three per glyph and one between glyphs.
int bannerColumnsFor(int count) => count <= 0 ? 0 : count * 4 - 1;

/// The banner as rows of '1'/'0' cells, glyphs separated by one empty column.
List<String> bannerBitmap(String text) {
  final letters = text
      .toUpperCase()
      .split('')
      .where((l) => l.trim().isNotEmpty)
      .toList();
  final glyphs = [
    for (final l in letters) _bannerGlyphs[l] ?? _bannerGlyphs['?']!,
  ];
  if (glyphs.isEmpty) return List.filled(5, '');
  return List.generate(5, (row) => glyphs.map((g) => g[row]).join('0'));
}

class AsciiBannerPainter extends CustomPainter {
  AsciiBannerPainter({
    required this.rows,
    required this.cell,
    required this.color,
    required this.jitter,
  });
  final List<String> rows;
  final double cell;
  final Color color;
  final bool jitter;

  void _paint(Canvas canvas, Size size, Color c, double dx) {
    final width = rows.first.length * cell;
    final left = (size.width - width) / 2 + dx;
    final paint = Paint()..color = c;
    for (var y = 0; y < rows.length; y++) {
      for (var x = 0; x < rows[y].length; x++) {
        if (rows[y][x] != '1') continue;
        // Overlap by a hair so neighbouring cells don't show seams.
        canvas.drawRect(
          Rect.fromLTWH(left + x * cell, y * cell, cell + .5, cell + .5),
          paint,
        );
      }
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (rows.first.isEmpty) return;
    if (jitter) {
      _paint(canvas, size, const Color(0xccef476f), -cell * .25);
      _paint(canvas, size, const Color(0xcc55d6e8), cell * .25);
    }
    _paint(canvas, size, color, jitter ? cell * .1 : 0);
  }

  @override
  bool shouldRepaint(AsciiBannerPainter old) =>
      old.rows.join() != rows.join() ||
      old.cell != cell ||
      old.color != color ||
      old.jitter != jitter;
}

const _bannerGlyphs = <String, List<String>>{
  'A': ['010', '101', '111', '101', '101'],
  'B': ['110', '101', '110', '101', '110'],
  'C': ['011', '100', '100', '100', '011'],
  'D': ['110', '101', '101', '101', '110'],
  'E': ['111', '100', '110', '100', '111'],
  'F': ['111', '100', '110', '100', '100'],
  'G': ['011', '100', '101', '101', '011'],
  'H': ['101', '101', '111', '101', '101'],
  'I': ['111', '010', '010', '010', '111'],
  'J': ['001', '001', '001', '101', '010'],
  'K': ['101', '101', '110', '101', '101'],
  'L': ['100', '100', '100', '100', '111'],
  'M': ['101', '111', '111', '101', '101'],
  'N': ['110', '101', '101', '101', '101'],
  'O': ['010', '101', '101', '101', '010'],
  'P': ['110', '101', '110', '100', '100'],
  'Q': ['010', '101', '101', '011', '001'],
  'R': ['110', '101', '110', '101', '101'],
  'S': ['011', '100', '010', '001', '110'],
  'T': ['111', '010', '010', '010', '010'],
  'U': ['101', '101', '101', '101', '010'],
  'V': ['101', '101', '101', '010', '010'],
  'W': ['101', '101', '111', '111', '101'],
  'X': ['101', '101', '010', '101', '101'],
  'Y': ['101', '101', '010', '010', '010'],
  'Z': ['111', '001', '010', '100', '111'],
  '0': ['010', '101', '101', '101', '010'],
  '1': ['010', '110', '010', '010', '111'],
  '2': ['110', '001', '010', '100', '111'],
  '3': ['110', '001', '010', '001', '110'],
  '4': ['101', '101', '111', '001', '001'],
  '5': ['111', '100', '110', '001', '110'],
  '6': ['011', '100', '110', '101', '010'],
  '7': ['111', '001', '010', '010', '010'],
  '8': ['010', '101', '010', '101', '010'],
  '9': ['010', '101', '011', '001', '110'],
  '?': ['110', '001', '010', '000', '010'],
};

/// The banner font is deliberately tiny and deterministic: every glyph is
/// exactly three columns by five rows.
String renderBannerGlyph(String character) =>
    (_bannerGlyphs[character.toUpperCase()] ?? _bannerGlyphs['?']!).join('\n');
