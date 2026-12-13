import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/canvas_history.dart';

void main() {
  test(
    'canvas history persists complete event sequences and caps at fifty',
    () async {
      final dir = await Directory.systemTemp.createTemp('canvas-history-test-');
      addTearDown(() => dir.delete(recursive: true));
      final store = CanvasHistoryStore(
        '${dir.path}/canvas-history/canvases.json',
      );
      final entries = [
        for (var i = 0; i < 55; i++)
          CanvasHistoryEntry(
            events: [
              'agentShow:{"blocks":[{"id":"$i","type":"text","nodes":[]}]}',
            ],
            title: 'canvas $i',
            time: DateTime(2026, 1, 1).add(Duration(seconds: i)),
          ),
      ];
      await store.save(entries);
      final restored = await CanvasHistoryStore(store.path).load();
      expect(restored, hasLength(CanvasHistoryStore.maxEntries));
      expect(restored.first.events, entries.first.events);
      expect(restored.last.title, 'canvas 49');
    },
  );
}
