import 'package:xterm/src/utils/hash_values.dart';

class CellData {
  CellData({
    required this.foreground,
    required this.background,
    required this.flags,
    required this.content,
  });

  factory CellData.empty() {
    return CellData(
      foreground: 0,
      background: 0,
      flags: 0,
      content: 0,
    );
  }

  int foreground;

  int background;

  int flags;

  int content;

  int getHash() {
    return hashValues(foreground, background, flags, content);
  }

  @override
  String toString() {
    return 'CellData{foreground: $foreground, background: $background, flags: $flags, content: $content}';
  }
}

abstract class CellAttr {
  static const bold = 1 << 0;
  static const faint = 1 << 1;
  static const italic = 1 << 2;
  static const underline = 1 << 3;
  static const blink = 1 << 4;
  static const inverse = 1 << 5;
  static const invisible = 1 << 6;
  static const strikethrough = 1 << 7;
}

abstract class CellColor {
  static const valueMask = 0xFFFFFF;

  static const typeShift = 25;
  static const typeMask = 3 << typeShift;

  static const normal = 0 << typeShift;
  static const named = 1 << typeShift;
  static const palette = 2 << typeShift;
  static const rgb = 3 << typeShift;
}

abstract class CellContent {
  /// The character of a cell: a code point, or above [_maxCodePoint] the
  /// number of a character with combining marks (see [combine]).
  static const codepointMask = 0x1fffff;

  static const _maxCodePoint = 0x10ffff;

  static const _maxClusters = 1 << 16;

  static const _maxClusterLength = 32;

  static final _clusters = <String>[];

  static final _clusterIds = <String, int>{};

  /// The text of the character [codePoint] of a cell.
  static String text(int codePoint) {
    return codePoint <= _maxCodePoint
        ? String.fromCharCode(codePoint)
        : _clusters[codePoint - _maxCodePoint - 1];
  }

  /// The code point of the character [codePoint] of a cell, without marks.
  static int base(int codePoint) {
    return codePoint <= _maxCodePoint
        ? codePoint
        : text(codePoint).runes.first;
  }

  /// The character of a cell holding [codePoint] followed by the zero-width
  /// [mark] (an accent, a vowel sign, a variation selector...).
  static int combine(int codePoint, int mark) {
    final cluster = text(codePoint) + String.fromCharCode(mark);
    final id = _clusterIds[cluster];
    if (id != null) return id;
    if (_clusters.length >= _maxClusters ||
        cluster.length > _maxClusterLength) {
      return codePoint;
    }
    _clusters.add(cluster);
    return _clusterIds[cluster] = _maxCodePoint + _clusters.length;
  }

  static const widthShift = 22;
  // static const widthMask = 3 << widthShift;
}
