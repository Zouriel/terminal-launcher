class EscapeEmitter {
  const EscapeEmitter();

  String primaryDeviceAttributes() {
    return '\x1b[?1;2c';
  }

  String secondaryDeviceAttributes() {
    const model = 0;
    const version = 0;
    return '\x1b[>$model;$version;0c';
  }

  String tertiaryDeviceAttributes() {
    return '\x1bP!|00000000\x1b\\';
  }

  String operatingStatus() {
    return '\x1b[0n';
  }

  /// [x] and [y] start from 0; the report counts from 1.
  String cursorPosition(int x, int y) {
    return '\x1b[${y + 1};${x + 1}R';
  }

  String extendedCursorPosition(int x, int y) {
    return '\x1b[?${y + 1};${x + 1}R';
  }

  /// Answer to DECRQM. [enabled] is null for a mode this terminal doesn't have.
  String modeReport(int mode, bool? enabled, {required bool isDecMode}) {
    final value = enabled == null
        ? 0
        : enabled
            ? 1
            : 2;
    return '\x1b[${isDecMode ? '?' : ''}$mode;$value\$y';
  }

  String bracketedPaste(String text) {
    return '\x1b[200~$text\x1b[201~';
  }

  String size(int rows, int cols) {
    return '\x1b[8;$rows;${cols}t';
  }
}
