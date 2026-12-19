import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/ui/photo_caption.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

void main() {
  Future<void> host(WidgetTester tester, void Function(BuildContext) onOpen) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(UiApp(
      theme: UiThemeName.dark,
      home: Builder(builder: (context) => UiButton(label: 'open', onPressed: () => onOpen(context))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('the camera button offers taking a photo or the gallery', (tester) async {
    late Future<PhotoSource?> choice;
    await host(tester, (c) => choice = showPhotoSourceMenu(c));
    expect(find.text('Take photo'), findsOneWidget);
    await tester.tap(find.text('Choose from gallery'));
    await tester.pumpAndSettle();
    expect(await choice, PhotoSource.gallery);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Take photo'));
    await tester.pumpAndSettle();
    expect(await choice, PhotoSource.camera);
  });

  Finder input() => find.descendant(
    of: find.byKey(const ValueKey('photo-caption-input')),
    matching: find.byType(EditableText),
  );

  testWidgets('caption step: Send gives the caption, Send empty gives just the photo, Cancel gives nothing', (tester) async {
    late Future<String?> caption;
    // A missing file still shows the step (the preview says it is unavailable).
    await host(tester, (c) => caption = showPhotoCaption(c, imagePath: '/nonexistent/photo.jpg'));
    expect(find.text('Photo for the agent'), findsOneWidget);
    expect(find.byKey(const ValueKey('photo-caption-image')), findsOneWidget);
    await tester.enterText(input(), '  what is this plant?  ');
    await tester.tap(find.byKey(const ValueKey('photo-caption-send')));
    await tester.pumpAndSettle();
    expect(await caption, 'what is this plant?');

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo-caption-send')));
    await tester.pumpAndSettle();
    expect(await caption, '');

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(input(), 'not sent');
    await tester.tap(find.byKey(const ValueKey('photo-caption-cancel')));
    await tester.pumpAndSettle();
    expect(await caption, isNull);
    expect(find.text('Photo for the agent'), findsNothing);
  });
}
