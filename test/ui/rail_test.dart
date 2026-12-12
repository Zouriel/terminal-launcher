import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'package:terminal_launcher/core/contracts.dart';
import 'package:terminal_launcher/ui/home_surface.dart';
import 'package:terminal_launcher/ui/rail.dart';

void main() {
  test('the rail tab keeps a fixed width until the dots need more', () {
    expect(railTabWidth(1), 76);
    expect(railTabWidth(4), 76);
    // 9 dots (home + 8 tabs): 16 + 9 * 10 + 8 * 6.
    expect(railTabWidth(9), 154);
  });

  test('rail stats: ram and cpu left, storage right; -- when the phone hides cpu', () {
    expect(railStats(null), (left: '', right: ''));
    final s = railStats(const SystemUsage(ramUsed: 3, ramTotal: 8, storageUsed: 68, storageTotal: 100, cpu: 23.4));
    expect(s, (left: 'ram 38%  cpu 23%', right: 'storage 68%'));
    expect(
      railStats(const SystemUsage(ramUsed: 1, ramTotal: 2, storageUsed: 1, storageTotal: 4)).left,
      'ram 50%  cpu --',
    );
  });

  testWidgets('home surface places apps on the dense grid and launches them', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final launched = <String>[];
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.cocoaDark,
        home: HomeSurface(
          apps: const ['0,0:com.phone=phone', '3,1:com.maps=maps'],
          iconFor: (_) async => null,
          iconColour: const Color(0xFFFF7D93),
          colourIcons: false,
          onLaunch: launched.add,
        ),
      ),
    );
    await tester.pump();
    final phone = tester.getRect(find.byKey(const ValueKey('home-app-com.phone')));
    final maps = tester.getRect(find.byKey(const ValueKey('home-app-com.maps')));
    expect(maps.top - phone.top, HomeSurface.rowHeight, reason: 'one row down');
    expect(maps.left, greaterThan(390 * 2 / 5 - 1), reason: 'reflowed to column 2 on 5-column grid');
    expect(find.text('phone'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('home-app-com.maps')));
    await tester.pump();
    expect(launched, ['com.maps']);
  });
}
