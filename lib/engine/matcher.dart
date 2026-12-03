// ignore_for_file: unnecessary_lambdas

import '../core/contracts.dart';

final _diacritics = RegExp(r'[ً-ٰٟۖ-ۭ]');
final _alef = RegExp('[أإآ]');
final _space = RegExp(r'\s+');

String normaliseArabic(String value) {
  final lower = value.toLowerCase();
  if (lower.codeUnits.every((unit) => unit < 0x80)) return lower;
  return lower
      .replaceAll(_diacritics, '')
      .replaceAll('ـ', '')
      .replaceAll(_alef, 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي');
}

String normalise(String value) => normaliseArabic(value.trim());

/// A candidate label, normalised once and remembered: completion runs on every
/// keystroke over hundreds of apps and thousands of contacts (spec: < 30 ms).
class _Prepared {
  _Prepared(String label)
      : text = normalise(label),
        words = normalise(label).split(_space);
  final String text;
  final List<String> words;
}

final _prepared = <String, _Prepared>{};

_Prepared _prepare(String label) {
  final hit = _prepared[label];
  if (hit != null) return hit;
  if (_prepared.length > 20000) _prepared.clear(); // bound memory
  return _prepared[label] = _Prepared(label);
}

/// Prepares labels ahead of typing (called when apps or contacts load).
void warmMatcher(Iterable<String> labels) {
  for (final l in labels) {
    _prepare(l);
  }
}

int matchRank(String query, String candidate) => _rank(normalise(query), _prepare(candidate));

int _rank(String q, _Prepared c) {
  if (q.isEmpty) return 0;
  if (c.text == q) return 0;
  if (c.text.startsWith(q)) return 1;
  for (final word in c.words) {
    if (word.startsWith(q)) return 2;
  }
  var at = 0;
  for (var i = 0; i < q.length; i++) {
    at = c.text.indexOf(q[i], at);
    if (at < 0) return 999;
    at++;
  }
  return 3;
}

List<T> ranked<T>(String query, Iterable<T> values, String Function(T) label) {
  final q = normalise(query);
  final entries = <({T value, int rank, int index})>[];
  var index = 0;
  for (final value in values) {
    final rank = _rank(q, _prepare(label(value)));
    if (rank < 999) entries.add((value: value, rank: rank, index: index));
    index++;
  }
  entries.sort(
    (a, b) => a.rank != b.rank ? a.rank - b.rank : a.index - b.index,
  );
  return entries.map((e) => e.value).toList();
}

List<Contact> rankContacts(String query, Iterable<Contact> contacts) =>
    ranked(query, contacts, (c) => c.name);
