import 'dart:async';

import 'package:asl_flutter/asl_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/ui/switcher_layout.dart';
import 'package:terminal_launcher/ui/terminal_shell.dart';
import 'package:xterm/xterm.dart';
import 'package:zouriel_ui/zouriel_ui.dart';

import 'fake_shell.dart';

class _Pty implements TerminalPty {
  final out = StreamController<Uint8List>.broadcast();
  final exit = Completer<int>();
  @override
  Stream<Uint8List> get output => out.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  bool kill() {
    if (!exit.isCompleted) exit.complete(-15);
    return true;
  }

  @override
  void resize(int rows, int columns) {}
  @override
  void write(Uint8List data) {}
}

/// Every element whose build scope is not its parent's (or, under a
/// LayoutBuilder, that builder's own). Such an element is marked dirty in a
/// scope that may be gone: the black screen's "Null check operator" in
/// `_LayoutBuilderElement._scheduleRebuild`.
List<String> _strayScopes() {
  final out = <String>[];
  void visit(Element parent) {
    parent.visitChildren((child) {
      if (child.widget is! AbstractLayoutBuilder &&
          !identical(child.buildScope, parent.buildScope)) {
        out.add('${child.widget.runtimeType} under ${parent.widget.runtimeType}');
      }
      visit(child);
    });
  }

  visit(WidgetsBinding.instance.rootElement!);
  return out;
}

/// Every exception the framework reported since the last call.
List<String> _drainErrors(WidgetTester tester) {
  final out = <String>[];
  for (Object? e = tester.takeException(); e != null; e = tester.takeException()) {
    out.add('$e');
  }
  return out;
}

void main() {
  testWidgets('terminal ↔ home inside one fade: each view once, no duplicate keys or GlobalKeys', (tester) async {
    final ptys = <_Pty>[];
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(
      UiApp(
        theme: UiThemeName.dark,
        home: TerminalShell(
          shell: FakeShell(),
          ptyFactory: ({required home, required rows, required columns, required spec}) {
            final p = _Pty();
            ptys.add(p);
            return p;
          },
        ),
      ),
    );
    await tester.pump();
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
    }

    await tester.tap(find.byKey(const ValueKey('home-new-tab')));
    await settle();
    expect(find.byType(TerminalView), findsOneWidget);
    final errors = <String>[];

    Future<void> swipe(int step) =>
        tester.drag(find.byKey(const ValueKey('tab-swipe')), Offset(step > 0 ? -200 : 200, 0));

    // Home, terminal, home, ... each 60 ms apart: well inside the 480 ms
    // fade, so the switcher holds several outgoing copies of each view. The
    // keyboard comes and goes too (the header folds and unfolds).
    for (var r = 0; r < 4; r++) {
      await swipe(-1);
      tester.view.viewInsets = FakeViewPadding(bottom: (r.isEven ? 0 : 300) * tester.view.devicePixelRatio);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      errors.addAll(_drainErrors(tester));
      expect(find.byType(TerminalView, skipOffstage: false).evaluate().length, lessThanOrEqualTo(1));
      await swipe(1);
      tester.view.viewInsets = FakeViewPadding(bottom: (r.isEven ? 300 : 0) * tester.view.devicePixelRatio);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      errors.addAll(_drainErrors(tester));
      expect(find.byType(TerminalView, skipOffstage: false), findsOneWidget);
    }
    await settle();
    errors.addAll(_drainErrors(tester));
    expect(_strayScopes(), isEmpty);

    // Then the user's steps: back home while the keyboard closes, more
    // switches and inset changes. Each would hit any element left behind.
    for (var r = 0; r < 30; r++) {
      await swipe(r.isEven ? -1 : 1);
      tester.view.viewInsets = FakeViewPadding(bottom: (r.isEven ? 0 : 300) * tester.view.devicePixelRatio);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      tester.view.viewInsets = FakeViewPadding(bottom: (r.isEven ? 150 : 0) * tester.view.devicePixelRatio);
      await settle();
      errors.addAll(_drainErrors(tester));
    }
    expect(errors, isEmpty, reason: errors.join('\n----\n'));
    expect(_strayScopes(), isEmpty);
    expect(find.bySemanticsLabel('Command prompt'), findsNothing); // ended on the terminal
    for (final p in ptys) {
      if (!p.exit.isCompleted) p.exit.complete(0);
    }
  });

  group('uniqueKeySwitcherLayout', () {
    Widget switcher(String key, {AnimatedSwitcherLayoutBuilder? layout}) => Directionality(
      textDirection: TextDirection.ltr,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 500),
        layoutBuilder: layout ?? AnimatedSwitcher.defaultLayoutBuilder,
        child: LayoutBuilder(
          key: ValueKey(key),
          builder: (context, _) => Text('$key ${MediaQuery.sizeOf(context).width}'),
        ),
      ),
    );

    Future<List<String>> flip(WidgetTester tester, AnimatedSwitcherLayoutBuilder? layout) async {
      final errors = <String>[];
      for (final k in ['a', 'b', 'a', 'b', 'a']) {
        await tester.pumpWidget(switcher(k, layout: layout));
        await tester.pump(const Duration(milliseconds: 50));
        errors.addAll(_drainErrors(tester));
      }
      await tester.pump(const Duration(seconds: 1));
      errors.addAll(_drainErrors(tester));
      return errors;
    }

    testWidgets("Flutter's default layout puts two children with one key in the Stack (the bug)", (tester) async {
      final reported = <String>[];
      final previous = FlutterError.onError;
      FlutterError.onError = (details) => reported.add(details.exceptionAsString());
      try {
        await flip(tester, null);
      } finally {
        FlutterError.onError = previous;
      }
      expect(reported.join('\n'), contains('Duplicate keys found'));
    });

    testWidgets('A/B/A/B inside one animation: no duplicate keys, each key once', (tester) async {
      final errors = await flip(tester, uniqueKeySwitcherLayout());
      expect(errors, isEmpty);
      expect(find.byType(LayoutBuilder), findsOneWidget);
      expect(_strayScopes(), isEmpty);
    });

    test('keeps the newest entry per key, oldest first, never the current key', () {
      const a1 = SizedBox(key: ValueKey('a'), width: 1);
      const b1 = SizedBox(key: ValueKey('b'), width: 1);
      const a2 = SizedBox(key: ValueKey('a'), width: 2);
      const c = SizedBox(key: ValueKey('c'));
      const plain = SizedBox();
      expect(uniqueOutgoing(c, [a1, b1, a2, plain, c]), [b1, a2, plain]);
      expect(uniqueOutgoing(null, [a1, a2]), [a2]);
    });
  });
}
