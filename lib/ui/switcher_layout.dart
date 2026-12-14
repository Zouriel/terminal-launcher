import 'package:flutter/widgets.dart';

/// An [AnimatedSwitcher.layoutBuilder] that never puts two children with the
/// same key in its [Stack].
///
/// [AnimatedSwitcher] keys each entry by its child's key (the default
/// transition is `FadeTransition(key: ValueKey(child.key))`). Switch
/// A → B → A → B inside one animation and two outgoing "A" entries share one
/// key. The switcher only filters out entries that match the current child, so
/// both reach the [Stack].
///
/// - Debug builds report "Duplicate keys found".
/// - Release builds skip that check. `Element.updateChildren` keeps one of the
///   two elements and drops the other without deactivating it. The dropped
///   subtree stays active and still depends on MediaQuery and the theme, but
///   it is no longer in the tree. Once the LayoutBuilder above it is
///   unmounted, the next inset or theme change marks it dirty in that dead
///   build scope. That throws "Null check operator used on a null value" in
///   `_LayoutBuilderElement._scheduleRebuild`, and the screen goes black
///   (flutter/flutter#194834).
/// - A subtree with a GlobalKey in it (a terminal's view) is also built twice,
///   so the GlobalKey moves between two LayoutBuilders on every rebuild.
///
/// Only the newest entry for each key is kept: one widget per key, as the
/// framework expects.
AnimatedSwitcherLayoutBuilder uniqueKeySwitcherLayout({
  AlignmentGeometry alignment = Alignment.center,
}) =>
    (Widget? current, List<Widget> previous) => Stack(
      alignment: alignment,
      children: [...uniqueOutgoing(current, previous), ?current],
    );

/// [previous] without children keyed like [current] or like a newer entry,
/// in their original order (oldest first, so the newest paints on top).
List<Widget> uniqueOutgoing(Widget? current, List<Widget> previous) {
  final seen = <Key?>{?current?.key};
  final kept = <Widget>[];
  for (final child in previous.reversed) {
    final key = child.key;
    if (key == null || seen.add(key)) kept.add(child);
  }
  return kept.reversed.toList(growable: false);
}
