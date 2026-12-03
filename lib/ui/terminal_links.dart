/// Links in terminal output open in the phone's browser when tapped.
///
/// Pure functions over the screen's rows so they are testable without a
/// terminal. Each row string must have one character per cell (empty cells as
/// spaces), so a column is also a string index.
library;

/// Every character RFC 3986 allows in a URL: unreserved, reserved and "%".
/// Anything else (spaces, quotes, <>, box-drawing borders, emoji) ends it.
const _urlChar = r"[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]";
final _link = RegExp('(?:https?://|www\\.)$_urlChar+', caseSensitive: false);
final _urlCharOnly = RegExp('^$_urlChar\$');

/// A logical line: rows joined where the terminal itself wrapped them.
class _Block {
  _Block(this.first, this.last, this.text);
  final int first;
  final int last;

  /// Its rows joined, each the full screen width (blank cells as spaces).
  final String text;
}

/// The link under column [x] of row [y], or null. [wrapped] says whether a
/// row continues the one above it (a long line the terminal wrapped), so a
/// link broken over rows is found whole.
///
/// Full-screen programs (Claude Code, less, vim) break long lines with a real
/// newline instead, often indenting the next row. A link that runs right up
/// to the edge of the screen therefore also continues on the next row when
/// that row starts (after up to 8 spaces of indent) with URL characters.
String? linkAt(List<String> rows, List<bool> wrapped, int y, int x) {
  if (y < 0 || y >= rows.length || x < 0) return null;
  final blocks = <_Block>[];
  var at = 0;
  while (at < rows.length) {
    var end = at;
    while (end + 1 < rows.length && wrapped[end + 1]) {
      end++;
    }
    blocks.add(_Block(at, end, rows.sublist(at, end + 1).join()));
    at = end + 1;
  }
  var c = blocks.indexWhere((b) => y >= b.first && y <= b.last);
  if (c < 0) return null;
  var offset = rows.sublist(blocks[c].first, y).fold<int>(0, (n, r) => n + r.length) + x;
  if (offset >= blocks[c].text.length) return null;

  // Pull in the rows a link carries on to, before and after the tapped one.
  var text = blocks[c].text;
  for (var i = c - 1; i >= 0; i--) {
    final indent = _continues(blocks[i].text, text);
    if (indent == null) break;
    final head = blocks[i].text.trimRight();
    if (offset < indent) return null; // the tap was in the indent
    offset = head.length + offset - indent;
    text = head + text.substring(indent);
  }
  for (var i = c + 1; i < blocks.length; i++) {
    final indent = _continues(text, blocks[i].text);
    if (indent == null) break;
    text = text.trimRight() + blocks[i].text.substring(indent);
  }

  for (final m in _link.allMatches(text)) {
    final url = trimLink(m.group(0)!);
    if (offset >= m.start && offset < m.start + url.length) {
      return url.toLowerCase().startsWith('www.') ? 'https://$url' : url;
    }
  }
  return null;
}

/// Whether [next] carries on a link that [line] (padded to the screen's
/// width) ends on at its right edge. Returns the indent to drop from [next],
/// or null.
int? _continues(String line, String next) {
  final head = line.trimRight();
  // The link must reach the edge (the last column, or one short of it when a
  // program leaves the last cell blank).
  if (head.isEmpty || head.length < line.length - 1) return null;
  final last = _link.allMatches(head).lastOrNull;
  if (last == null || last.end != head.length) return null;
  var indent = 0;
  while (indent < next.length && indent <= 8 && next[indent] == ' ') {
    indent++;
  }
  if (indent > 8 || indent >= next.length) return null;
  return _urlCharOnly.hasMatch(next[indent]) ? indent : null;
}

/// Drops sentence punctuation after a link, and a closing bracket unless the
/// link opened one ("(see https://x.org/a_(b))" keeps "a_(b)").
String trimLink(String url) {
  var u = url;
  while (u.isNotEmpty) {
    final last = u[u.length - 1];
    if ('.,;:!?\'"*'.contains(last)) {
      u = u.substring(0, u.length - 1);
      continue;
    }
    const pairs = {')': '(', ']': '[', '}': '{', '>': '<'};
    final open = pairs[last];
    if (open != null && open.allMatches(u).length < last.allMatches(u).length) {
      u = u.substring(0, u.length - 1);
      continue;
    }
    break;
  }
  return u;
}
