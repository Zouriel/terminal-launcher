/// Optional Android service used by the terminal UI to prepare bundled tools.
///
/// It intentionally stays outside [PlatformServices]: hosts that do not expose
/// native terminal tools can continue to implement the shared platform
/// contract without a terminal-specific method.
abstract class TerminalToolPlatform {
  /// Creates links for any bundled native tools and returns the native library
  /// directory when Android can provide it.
  Future<String?> prepareTerminalTools();
}
