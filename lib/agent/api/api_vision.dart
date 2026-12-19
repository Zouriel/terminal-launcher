// What `tapon` (in Linux) uses to look at the screen: the active API
// profile's endpoint, model and key, written to a file only root can read in
// the Linux home. Pure Dart, so it is unit-tested.

import 'dart:convert';

import 'api_agent.dart' show apiConfigForProfile;
import 'api_http.dart' show apiTrimBase, chatCompletionsUrl;
import 'api_profile.dart';

/// The file `tapon` reads, relative to the Linux home (`/root`).
const apiVisionFile = '.config/terminal-launcher/vision.json';

/// The vision settings for [profile] with its saved [key], as the JSON
/// `tapon` reads (`kind`, `url`, `model`, `key`); null when there is nothing
/// to look with (no profile, or it can't run: no key, model or address).
/// `url` is the full request URL; `kind` is `openai` (chat completions,
/// for OpenAI and any compatible endpoint), `anthropic` or `gemini`.
String? apiVisionJson(ApiProfile? profile, String key) {
  if (profile == null) return null;
  final config = apiConfigForProfile(profile, key);
  if (config.problem.isNotEmpty) return null;
  final base = config.effectiveBaseUrl;
  final String kind;
  final String url;
  if (config.provider == 'anthropic') {
    kind = 'anthropic';
    url = '${apiTrimBase(base)}/v1/messages';
  } else {
    kind = 'openai';
    url = chatCompletionsUrl(base).toString();
  }
  return const JsonEncoder.withIndent('  ').convert({
    'kind': kind,
    'url': url,
    'model': config.effectiveModel,
    'key': config.apiKey,
    'profile': profile.name,
  });
}

/// Where `phone screenshot` saves when given no path.
const apiScreenshotFolder = '/root/screenshots/';

/// The files [command] (a bash tool call) had `phone screenshot` write:
/// its path argument (absolute, or under `~/`) and any image path it printed.
Set<String> apiScreenshotPaths(String command, String output) {
  final found = <String>{};
  if (!command.contains('phone screenshot')) return found;
  for (final m in RegExp(
    r'phone\s+screenshot\b([^;&|\n]*)',
  ).allMatches(command)) {
    final words = m.group(1)!.trim().split(RegExp(r'\s+'));
    for (var i = 0; i < words.length; i++) {
      final w = words[i].replaceAll(RegExp(r'''^["']|["']$'''), '');
      if (w.isEmpty || w.startsWith('>') || w.startsWith('2>')) break;
      if (const {'--scale', '--format', '--quality'}.contains(w)) {
        i++;
        continue;
      }
      if (w.startsWith('/')) found.add(w);
      if (w.startsWith('~/')) found.add('/root/${w.substring(2)}');
      break;
    }
  }
  for (final line in const LineSplitter().convert(output)) {
    final t = line.trim();
    if (RegExp(r'^/\S+\.(png|jpe?g|webp)$', caseSensitive: false).hasMatch(t)) {
      found.add(t);
    }
  }
  return found;
}

/// Where `phone screen watch` writes its frames (and contact sheet) by default.
const apiWatchFolder = '/tmp/phone-watch/';

/// A phone screenshot: in the screenshot folder, a `phone screen watch`
/// frame, or made by `phone screenshot` this session ([made]). A watch's
/// contact sheet is not one (its positions mean nothing on the screen).
bool apiIsPhoneScreenshot(String path, Set<String> made) =>
    path.startsWith(apiScreenshotFolder) ||
    (path.startsWith(apiWatchFolder) && !path.endsWith('/sheet.jpg')) ||
    made.contains(path);

/// Width and height of a PNG, JPEG or WebP image from its header; null when
/// it can't tell.
(int, int)? apiImageSize(List<int> b) {
  int be16(int i) => (b[i] << 8) | b[i + 1];
  int le16(int i) => b[i] | (b[i + 1] << 8);
  int be32(int i) =>
      (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3];
  try {
    if (b.length >= 24 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E) {
      return (be32(16), be32(20));
    }
    if (b.length >= 4 && b[0] == 0xFF && b[1] == 0xD8) {
      var i = 2;
      while (i + 9 < b.length) {
        if (b[i] != 0xFF) {
          i++;
          continue;
        }
        final marker = b[i + 1];
        if (marker == 0xFF) {
          i++;
          continue;
        }
        final sof =
            marker >= 0xC0 &&
            marker <= 0xCF &&
            marker != 0xC4 &&
            marker != 0xC8 &&
            marker != 0xCC;
        if (sof) return (be16(i + 7), be16(i + 5));
        if (marker == 0xD8 || (marker >= 0xD0 && marker <= 0xD7)) {
          i += 2;
          continue;
        }
        i += 2 + be16(i + 2);
      }
      return null;
    }
    if (b.length >= 30 &&
        String.fromCharCodes(b.sublist(0, 4)) == 'RIFF' &&
        String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') {
      final chunk = String.fromCharCodes(b.sublist(12, 16));
      if (chunk == 'VP8 ') {
        return (le16(26) & 0x3FFF, le16(28) & 0x3FFF);
      }
      if (chunk == 'VP8L') {
        final bits = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
        return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1);
      }
      if (chunk == 'VP8X') {
        return (
          (b[24] | (b[25] << 8) | (b[26] << 16)) + 1,
          (b[27] | (b[28] << 8) | (b[29] << 16)) + 1,
        );
      }
    }
  } catch (_) {}
  return null;
}

/// The line added to a screenshot's `view_image` result, so positions read
/// off it are not tapped as they are (the picture is scaled, and some models
/// answer on a 0-1000 grid). [screen] null: the screen size is unknown.
String apiScreenshotNote((int, int)? image, (int, int)? screen) {
  final shot = image == null
      ? 'Screenshot'
      : 'Screenshot ${image.$1}x${image.$2}';
  final of = screen == null ? '' : ' of a ${screen.$1}x${screen.$2} screen';
  return '$shot$of. Don\'t pass positions to phone screen tap directly: use '
      'tapon "<what>" (or tapn X Y for 0-1000 grid points).';
}

/// The screen size in `phone --json screen size` output, or null.
(int, int)? apiScreenSizeFrom(String output) {
  final w = RegExp(r'"width"\s*:\s*(\d+)').firstMatch(output);
  final h = RegExp(r'"height"\s*:\s*(\d+)').firstMatch(output);
  if (w == null || h == null) return null;
  return (int.parse(w.group(1)!), int.parse(h.group(1)!));
}
