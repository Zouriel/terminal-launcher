import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/core/update_check.dart';

/// Android's side, faked: no network.
class FakeUpdatePlatform implements SelfUpdatePlatform {
  FakeUpdatePlatform({this.version = '1.10.50', this.freshInstall = false});
  String version;
  bool freshInstall;
  Map<String, Object?>? latest = {
    'current': '1.10.50',
    'latest': '1.10.56',
    'newer': true,
    'notes': '- inbox',
    'apkUrl': 'https://example.invalid/terminal-launcher-1.10.56-x86_64.apk',
    'apkName': 'terminal-launcher-1.10.56-x86_64.apk',
  };
  Map<String, String?> notes = {'1.10.56': '- inbox\n- more'};
  int checks = 0;
  int installs = 0;
  final notesAsked = <String>[];

  @override
  Future<Map<String, Object?>> updateInstallInfo() async => {
    'version': version,
    'freshInstall': freshInstall,
  };

  @override
  Future<Map<String, Object?>?> updateCheck() async {
    checks++;
    return latest;
  }

  @override
  Future<String> updateInstall() async {
    installs++;
    return 'downloading 1.10.56...';
  }

  @override
  Future<String?> updateNotes(String version) async {
    notesAsked.add(version);
    return notes[version];
  }

  @override
  Future<String?> markdownCanvasEvent(String title, String markdown) async =>
      'agentShow:{"title":"$title"}';
}

void main() {
  group('versions', () {
    test('compare by number, ignoring v and the build number', () {
      expect(isNewerVersion('v1.10.56', '1.10.50+4090'), isTrue);
      expect(isNewerVersion('1.10.100', '1.10.99'), isTrue);
      expect(isNewerVersion('2.0.0', '1.99.99'), isTrue);
      expect(isNewerVersion('1.10.56', '1.10.56+4098'), isFalse);
      expect(isNewerVersion('1.10.9', '1.10.56'), isFalse);
      expect(compareVersions('v1.10', '1.10.0'), 0);
      expect(compareVersions('rootfs-20261203', '1.10.56'), isNull);
      expect(isNewerVersion('nightly', '1.0.0'), isFalse);
      expect(cleanVersion('v1.10.56+4098'), '1.10.56');
    });

    test('a check result carries the update only when it is newer', () {
      final r = UpdateCheckResult.fromMap({
        'current': '1.10.50',
        'latest': '1.10.56',
        'notes': 'n',
        'apkUrl': 'https://x/a.apk',
        'sumsUrl': 'https://x/SHA256SUMS',
      })!;
      expect(r.update?.version, '1.10.56');
      expect(r.update?.sha256Url, 'https://x/SHA256SUMS');
      expect(r.notes, 'n');
      final same = UpdateCheckResult.fromMap({
        'current': '1.10.56',
        'latest': '1.10.56',
      })!;
      expect(same.update, isNull);
      expect(UpdateCheckResult.fromMap(null), isNull);
      expect(UpdateCheckResult.fromMap({'current': '1.0.0'}), isNull);
    });
  });

  group('update notice in the strip', () {
    const u = AvailableUpdate(version: '1.10.57');
    test('one id per version', () {
      expect(updateNoticeId('v1.10.57'), 'update-1.10.57');
      expect(updateNoticeVersion('update-1.10.57'), '1.10.57');
      expect(updateNoticeVersion('inbox-1'), isNull);
    });
    test('kept while that update is available', () {
      expect(
        updateNoticeStale(
          'update-1.10.57',
          current: '1.10.56',
          checked: true,
          available: u,
        ),
        isFalse,
      );
      // Not checked yet this run (a saved notice at start): kept.
      expect(
        updateNoticeStale('update-1.10.57', current: '1.10.56', checked: false),
        isFalse,
      );
      expect(updateNoticeStale('update-1.10.57', checked: false), isFalse);
    });
    test('gone once installed, or when a check finds none or another', () {
      expect(
        updateNoticeStale('update-1.10.57', current: '1.10.57', checked: false),
        isTrue,
      );
      expect(
        updateNoticeStale('update-1.10.57', current: '1.10.58', checked: false),
        isTrue,
      );
      expect(
        updateNoticeStale('update-1.10.57', current: '1.10.56', checked: true),
        isTrue,
      );
      expect(
        updateNoticeStale(
          'update-1.10.57',
          current: '1.10.56',
          checked: true,
          available: const AvailableUpdate(version: '1.10.58'),
        ),
        isTrue,
      );
      expect(updateNoticeStale('inbox-1', checked: false), isTrue);
    });
  });

  group('whatsNewStep (last seen version)', () {
    test('a fresh install only records the version', () {
      expect(
        whatsNewStep(lastSeen: null, current: '1.10.56', freshInstall: true),
        WhatsNewStep.record,
      );
    });

    test('an update from a version before this feature shows it', () {
      expect(
        whatsNewStep(lastSeen: null, current: '1.10.57', freshInstall: false),
        WhatsNewStep.show,
      );
    });

    test('a newer version shows it once; the same one does not', () {
      expect(
        whatsNewStep(
          lastSeen: '1.10.50',
          current: '1.10.56',
          freshInstall: false,
        ),
        WhatsNewStep.show,
      );
      expect(
        whatsNewStep(
          lastSeen: '1.10.56',
          current: '1.10.56',
          freshInstall: false,
        ),
        WhatsNewStep.none,
      );
    });

    test('a downgrade is recorded, not shown', () {
      expect(
        whatsNewStep(
          lastSeen: '1.10.56',
          current: '1.10.50',
          freshInstall: false,
        ),
        WhatsNewStep.record,
      );
    });

    test('notes that could not be fetched are tried again', () {
      expect(
        whatsNewStep(
          lastSeen: '1.10.56',
          current: '1.10.56',
          freshInstall: false,
          notesPending: '1.10.56',
        ),
        WhatsNewStep.retryNotes,
      );
    });

    test('offline: a short built-in line', () {
      final c = whatsNewCanvas('1.10.56', null);
      expect(c.title, "What's new in 1.10.56");
      expect(c.markdown, startsWith('Updated to 1.10.56.'));
      expect(whatsNewCanvas('1.10.56', '- a').markdown, '- a');
    });
  });

  group('UpdateChecker', () {
    late Directory dir;
    late DateTime now;
    late FakeUpdatePlatform platform;
    UpdateChecker checker() => UpdateChecker(
      platform: platform,
      statePath: '${dir.path}/update/state.json',
      clock: () => now,
    );

    setUp(() {
      dir = Directory.systemTemp.createTempSync('update-check');
      now = DateTime(2026, 12, 19, 12);
      platform = FakeUpdatePlatform();
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('check publishes the newer release', () async {
      final c = checker();
      expect(c.available.value, isNull);
      final r = await c.check();
      expect(r?.latest, '1.10.56');
      expect(c.available.value?.version, '1.10.56');
      expect(c.available.value?.apkUrl, endsWith('x86_64.apk'));
      platform.latest = {'current': '1.10.56', 'latest': '1.10.56'};
      await c.check();
      expect(c.available.value, isNull);
    });

    test('checkIfDue checks at most once an hour, across restarts', () async {
      await checker().checkIfDue();
      expect(platform.checks, 1);
      now = now.add(const Duration(minutes: 30));
      await checker().checkIfDue();
      expect(platform.checks, 1);
      now = now.add(const Duration(minutes: 31));
      await checker().checkIfDue();
      expect(platform.checks, 2);
    });

    test('unreachable GitHub keeps what was known', () async {
      final c = checker();
      await c.check();
      platform.latest = null;
      expect(await c.check(), isNull);
      expect(c.available.value?.version, '1.10.56');
    });

    test('latestNotes uses the check', () async {
      final n = await checker().latestNotes();
      expect(n?.version, '1.10.56');
      expect(n?.notes, '- inbox');
    });

    test('What\'s new: fresh install never, update once', () async {
      platform
        ..version = '1.10.50'
        ..freshInstall = true;
      expect(await checker().whatsNew(), isNull);
      platform
        ..version = '1.10.56'
        ..freshInstall = false;
      final shown = await checker().whatsNew();
      expect(shown?.title, "What's new in 1.10.56");
      expect(shown?.markdown, '- inbox\n- more');
      expect(platform.notesAsked, ['1.10.56']);
      // The next open (and the next run) shows nothing.
      expect(await checker().whatsNew(), isNull);
    });

    test(
      'What\'s new offline: the built-in line, then the notes later',
      () async {
        platform.notes = {};
        await checker().whatsNew(); // 1.10.50 recorded (an update: shown)
        platform.version = '1.10.56';
        final offline = await checker().whatsNew();
        expect(offline?.markdown, startsWith('Updated to 1.10.56.'));
        // Still offline: nothing new to show.
        expect(await checker().whatsNew(), isNull);
        platform.notes = {'1.10.56': '- inbox'};
        final later = await checker().whatsNew();
        expect(later?.markdown, '- inbox');
        expect(await checker().whatsNew(), isNull);
      },
    );
  });
}
