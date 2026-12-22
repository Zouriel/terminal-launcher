// The API agent's screen tools: read what can be tapped as text, each thing
// with a short label, and act by label. They run `phone screen labels` and
// `phone screen tap|long-press|type|scroll <LABEL|name>`. Pure Dart, unit-tested.

const apiScreenLabelsTool = 'screen_labels';
const apiScreenActTool = 'screen_act';

const apiScreenLabelsDescription =
    'Read the phone screen as text: one line per tappable thing with a short LABEL, '
    'what it is, its text, state and place, and all other text in reading order (│ lines: a chat, '
    'an article). Fast, and works without looking at a picture. Then use screen_act with a label or '
    'name. Labels are the same at every visit of a screen: reuse them. Set image only when the text is not enough: it adds the '
    'screenshot with every label drawn on it.';

const apiScreenActDescription =
    'Act on something on screen by its label from screen_labels or by its name: tap, long_press, '
    'type (into a text field) or scroll. It waits for the screen to settle and returns what '
    'changed (+ new, - gone, ~ changed), so never sleep after it or call screen_labels again. '
    'If a name fits several things, nothing is done and they are listed. A name means the row or '
    'button; for a person\'s picture say "<name> avatar". For something slow, '
    'set until_text or until_gone.';

const apiScreenLabelsSchema = {
  'type': 'object',
  'properties': {
    'all': {
      'type': 'boolean',
      'description':
          'Everything, uncut: full texts, keyboard keys, system bars.',
    },
    'image': {
      'type': 'boolean',
      'description': 'Also return the screenshot with the labels drawn on it.',
    },
  },
};

const apiScreenActSchema = {
  'type': 'object',
  'properties': {
    'action': {
      'type': 'string',
      'enum': ['tap', 'long_press', 'type', 'scroll_up', 'scroll_down'],
    },
    'label': {
      'type': 'string',
      'description': 'The label, e.g. XD, or the name of the thing, e.g. Send.',
    },
    'text': {'type': 'string', 'description': 'For type: the text.'},
    'enter': {
      'type': 'boolean',
      'description': 'For type: press Enter (Go, Search, Send) afterwards.',
    },
    'force': {
      'type': 'boolean',
      'description':
          'For tap: also open a received snap in Snapchat (refused otherwise; it can be seen once). '
          'Only if the user asked for that.',
    },
    'until_text': {
      'type': 'string',
      'description': 'Wait until this text is on screen (at most 10 s).',
    },
    'until_gone': {
      'type': 'string',
      'description': 'Wait until this text is gone (at most 10 s).',
    },
  },
  'required': ['action', 'label'],
};

/// Where the labelled screenshot is written (in Linux).
const apiLabelsImage = '/tmp/phone-labels/agent.jpg';

String _quote(String s) => "'${s.replaceAll("'", "'\\''")}'";

/// The shell command a call of [tool] with [input] runs, or null and why not.
(String?, String?) apiLabelCommand(String tool, Map<String, Object?> input) {
  if (tool == apiScreenLabelsTool) {
    return (
      'phone screen labels${input['all'] == true ? ' --all' : ''}'
          '${input['image'] == true ? ' --image $apiLabelsImage' : ''}',
      null,
    );
  }
  final given = '${input['label'] ?? ''}'.trim();
  if (given.isEmpty)
    return (null, 'label must be a label from screen_labels or a name');
  if (given.startsWith('--')) return (null, 'label must not start with --');
  final label = RegExp(r'^[A-Za-z]{2}$').hasMatch(given)
      ? given.toUpperCase()
      : _quote(given);
  final until = [
    for (final (key, flag) in [
      ('until_text', '--until-text'),
      ('until_gone', '--until-gone'),
    ])
      if ('${input[key] ?? ''}'.trim().isNotEmpty)
        ' $flag ${_quote('${input[key]}'.trim())}',
  ].join();
  final force = input['force'] == true ? ' --force' : '';
  switch (input['action']) {
    case 'tap':
      return ('phone screen tap $label$force$until', null);
    case 'long_press':
      return ('phone screen long-press $label$until', null);
    case 'scroll_up':
      return ('phone screen scroll $label up$until', null);
    case 'scroll_down':
      return ('phone screen scroll $label down$until', null);
    case 'type':
      final text = input['text'];
      if (text is! String) return (null, 'type needs text');
      return (
        'phone screen type $label ${_quote(text)}'
            '${input['enter'] == true ? ' --enter' : ''}$until',
        null,
      );
  }
  return (
    null,
    'action must be tap, long_press, type, scroll_up or scroll_down',
  );
}
