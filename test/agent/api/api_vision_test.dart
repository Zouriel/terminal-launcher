import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/api/api_profile.dart';
import 'package:terminal_launcher/agent/api/api_vision.dart';

void main() {
  Map<String, Object?> vision(ApiProfile p, String key) =>
      (jsonDecode(apiVisionJson(p, key)!) as Map).cast<String, Object?>();

  test('vision.json: the active profile\'s endpoint, model and key', () {
    final claude = vision(
      const ApiProfile(id: 'a', name: 'Claude', keyName: 'k'),
      ' sk-ant ',
    );
    expect(claude['kind'], 'anthropic');
    expect(claude['url'], 'https://api.anthropic.com/v1/messages');
    expect(claude['model'], 'claude-opus-5-5');
    expect(claude['key'], 'sk-ant');

    final openai = vision(
      const ApiProfile(
        id: 'o',
        name: 'GPT',
        provider: 'openai',
        model: 'gpt-5',
      ),
      'sk',
    );
    expect(openai['kind'], 'openai');
    expect(openai['url'], 'https://api.openai.com/v1/chat/completions');

    // A local model needs no key; Gemini's OpenAI endpoint keeps its path.
    final local = vision(
      const ApiProfile(
        id: 'l',
        name: 'PC',
        provider: 'compatible',
        baseUrl: 'http://pc.local:8081/',
        model: 'qwen',
      ),
      '',
    );
    expect(local['url'], 'http://pc.local:8081/v1/chat/completions');
    expect(local['key'], '');
    final gemini = vision(
      const ApiProfile(
        id: 'g',
        name: 'Gemini',
        provider: 'compatible',
        baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
        model: 'gemini-flash',
      ),
      'g',
    );
    expect(
      gemini['url'],
      'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
    );
  });

  test('no vision.json when nothing can look', () {
    expect(apiVisionJson(null, 'k'), isNull);
    // Anthropic without a key; compatible without an address or model.
    expect(apiVisionJson(const ApiProfile(id: 'a', name: 'C'), ''), isNull);
    expect(
      apiVisionJson(
        const ApiProfile(
          id: 'c',
          name: 'X',
          provider: 'compatible',
          model: 'm',
        ),
        '',
      ),
      isNull,
    );
  });

  test('screenshot paths come from the command and what it printed', () {
    expect(
      apiScreenshotPaths(
        'phone screenshot /tmp/a.jpg --scale 0.5 && echo ok',
        'ok',
      ),
      {'/tmp/a.jpg'},
    );
    expect(apiScreenshotPaths('phone screenshot --scale 1 ~/s.png', ''), {
      '/root/s.png',
    });
    expect(
      apiScreenshotPaths(
        'phone screenshot',
        '/root/screenshots/screen-20261216-101010.png\n',
      ),
      {'/root/screenshots/screen-20261216-101010.png'},
    );
    expect(apiScreenshotPaths('ls /tmp/a.png', '/tmp/a.png'), isEmpty);
    expect(apiIsPhoneScreenshot('/root/screenshots/x.webp', {}), isTrue);
    expect(apiIsPhoneScreenshot('/tmp/a.jpg', {'/tmp/a.jpg'}), isTrue);
    // `phone screen watch` frames, but not its contact sheet.
    expect(apiIsPhoneScreenshot('/tmp/phone-watch/frame-003.jpg', {}), isTrue);
    expect(apiIsPhoneScreenshot('/tmp/phone-watch/sheet.jpg', {}), isFalse);
    expect(
      apiIsPhoneScreenshot('/root/images/cat.jpg', {'/tmp/a.jpg'}),
      isFalse,
    );
  });

  test('image size from PNG, JPEG and WebP headers', () {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScL0RwAAAABJRU5ErkJggg==',
    );
    expect(apiImageSize(png), (1, 1));
    // SOI, an APP0 segment, then SOF0 with height 1170 and width 540.
    final jpeg = [
      0xFF, 0xD8, //
      0xFF, 0xE0, 0x00, 0x04, 0x00, 0x00,
      0xFF, 0xC0, 0x00, 0x11, 0x08, 0x04, 0x92, 0x02, 0x1C, 0x03, 0, 0, 0,
    ];
    expect(apiImageSize(jpeg), (540, 1170));
    // WebP VP8X: canvas 540x1170 stored minus one, 24-bit little endian.
    final webp = [
      ...ascii.encode('RIFF'), 0, 0, 0, 0, ...ascii.encode('WEBPVP8X'),
      10, 0, 0, 0, 0, 0, 0, 0, //
      0x1B, 0x02, 0x00, 0x91, 0x04, 0x00,
    ];
    expect(apiImageSize(webp), (540, 1170));
    expect(apiImageSize([1, 2, 3]), isNull);
  });

  test('the screenshot line', () {
    expect(
      apiScreenshotNote((540, 1170), (1080, 2340)),
      'Screenshot 540x1170 of a 1080x2340 screen. Don\'t pass positions to '
      'phone screen tap directly: use tapon "<what>" (or tapn X Y for 0-1000 grid points).',
    );
    expect(apiScreenshotNote(null, null), startsWith('Screenshot. Don\'t'));
    expect(apiScreenSizeFrom('{"width": 720,"height":1600}'), (720, 1600));
    expect(apiScreenSizeFrom('phone: no screen'), isNull);
  });
}
