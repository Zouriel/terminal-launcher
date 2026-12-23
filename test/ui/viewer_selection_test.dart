import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/ui/agent_viewer.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

/// A long message is laid out as several paragraphs (so a streamed line
/// touches the last only); selecting across them must not show.
void main() {
  testWidgets('a selection over the whole of a long message copies every line break', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    // 100 lines: three paragraphs, one of them starting with a blank line.
    final text = [for (var i = 0; i < 100; i++) i == 40 ? '' : 'line $i'].join('\n');
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: Center(
          child: SizedBox(
            width: 360,
            child: AgentViewer(content: AgentViewerContent.text(text, title: 't')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final region = tester.state<SelectableRegionState>(find.byType(SelectableRegion));
    region.selectAll(SelectionChangedCause.toolbar);
    await tester.pumpAndSettle();
    region.contextMenuButtonItems
        .firstWhere((i) => i.type == ContextMenuButtonType.copy)
        .onPressed!();
    await tester.pumpAndSettle();
    expect(copied, [text]);
  });
}
