/// "..., over": a spoken request whose last word is "over" (or "over and
/// out") ends voice mode once the agent's turn for it is done.
///
/// Decided here, in the launcher, not by the model:
/// * The final "over" is taken off before the request goes to the agent.
/// * A question ("over?") is never an ending.
/// * With punctuation before it ("on my way, over", "Done. Over.") the final
///   "over" always ends. Without any (speech recognizers often add none), it
///   ends unless the word before it usually goes with "over" ("game over",
///   "turn it over", "come over", "start over", "it's over"): say ", over"
///   with a pause to be sure.
/// * "over and out" always ends (nobody means anything else by it).
/// * An "over" turn says nothing aloud: the reply shows in the chat, then
///   voice goes off. If the user speaks (or types) again before that turn is
///   done, the ending is dropped and voice stays on.
class OverEnding {
  /// A spoken line split into the request and whether it ended with "over".
  /// [text] is [said] without the final "over" (trimmed, the punctuation
  /// before it dropped); [over] is false when nothing was taken off.
  static ({String text, bool over}) parse(String said) {
    final t = said.trim();
    final no = (text: t, over: false);
    if (t.isEmpty || t.endsWith('?')) return no;
    final m = _ending.firstMatch(t);
    if (m == null) return no;
    final before = t.substring(0, m.start);
    final sep = m.group(1) ?? '';
    final andOut = m.group(2) != null;
    var request = before.trimRight();
    if (!andOut && !RegExp(r'[,.;:!…-]').hasMatch(sep)) {
      // No punctuation before "over": only when the word before it is not one
      // that usually takes "over" ("game over", "turn it over").
      final last = RegExp(r"([A-Za-z']+)$").firstMatch(request)?.group(1);
      if (last != null && _takesOver.contains(last.toLowerCase())) return no;
    }
    request = request.replaceFirst(RegExp(r'[\s,;:…-]+$'), '').trim();
    // A request that ends in "?" before ", over" is still a request.
    return (text: request, over: true);
  }

  /// The final "over" (or "over and out"), alone as a word, then only
  /// punctuation that isn't "?". Group 1: what separates it from the request.
  static final _ending = RegExp(
    r'(^|[\s,.;:!…-]+)over(\s+and\s+out)?[\s.!,;:…]*$',
    caseSensitive: false,
  );

  /// Words after which a bare "over" is part of the sentence, not an ending.
  static const _takesOver = {
    'game', "game's", 'it', "it's", 'its', 'them', 'him', 'her', 'me', 'us',
    'this', 'that', "that's", "what's", 'everything', 'something', 'anything',
    'nothing', 'all', 'is', 'was', 'are', 'were', 'be', 'been', 'turn',
    'turned', 'turning', 'come', 'came', 'coming', 'hand', 'handed', 'take',
    'took', 'taking', 'think', 'thought', 'start', 'started', 'starting',
    'move', 'moved', 'pull', 'pulled', 'roll', 'rolled', 'flip', 'flipped',
    'go', 'went', 'going', 'get', 'got', 'run', 'ran', 'knock', 'knocked',
    'look', 'looked', 'hang', 'hung', 'fall', 'fell', 'push', 'pushed', 'bend',
    'bent', 'tip', 'tipped', 'blow', 'blew', 'boil', 'boiled', 'pass', 'passed',
    'cross', 'crossed', 'win', 'won', 'talk', 'talked', 'stay', 'stayed',
    'sleep', 'slept', 'do', 'did', 'done', 'bring', 'brought', 'make', 'made',
    'head', 'headed', 'pop', 'popped', 'drive', 'drove', 'fly', 'flew', 'walk',
    'walked', 'swing', 'mull', 'chew', 'pore', 'fuss', 'fussed', 'fight',
    'fought', 'argue', 'argued', 'worry', 'worried', 'cry', 'cried', 'spill',
    'spilled', 'freeze', 'froze', 'frozen', 'cloud', 'clouded', 'glaze',
    'glazed', 'paint', 'painted', 'paper', 'papered', 'smooth', 'smoothed',
    'lord', 'boss', 'rule', 'ruled', 'sign', 'signed', 'read', 'again', 'once',
    'twice', 'ages',
  };

  int _heard = 0;
  int? _overAt;

  /// Something new from the user reached voice mode (a line heard, or typed
  /// while voice is on): an "over" turn under way no longer ends voice.
  void heard() => _heard++;

  /// A turn starts on everything heard so far; [over] when its request ended
  /// with "over" ([parse]).
  void beginTurn({required bool over}) => _overAt = over ? _heard : null;

  /// Whether this "over" turn is still on course to end voice.
  bool get pending => _overAt != null && _overAt == _heard;

  /// The turn is done: true when voice should go off now (its request ended
  /// with "over" and nothing new was heard since it began).
  bool endTurn() {
    final off = pending;
    _overAt = null;
    return off;
  }

  /// Voice went off (or on again): nothing pending.
  void reset() => _overAt = null;
}
