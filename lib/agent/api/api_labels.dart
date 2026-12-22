// The API agent's screen tools: read what can be tapped as text, each thing
// with a short label, and act by label. They run `phone screen labels` and
// `phone screen tap|long-press|type|scroll <LABEL>`. Pure Dart, unit-tested.

const apiScreenLabelsTool = 'screen_labels';
const apiScreenActTool = 'screen_act';

const apiScreenLabelsDescription =
    'Read the phone screen as text: one line per tappable thing with a short LABEL, '
    'what it is, its text, state and place, then the other words on screen. Fast, and works '
    'without looking at a picture. Then use screen_act with a label. Labels stay the same '
    'while a thing stays on screen. Set image only when the text is not enough: it adds the '
    'screenshot with every label drawn on it.';

const apiScreenActDescription =
    'Act on a label from screen_labels: tap, long_press, type (into a text field) or '
    'scroll. It finds where the thing is now, waits for the screen to settle and returns '
    'what changed (+ new, - gone, ~ changed labels), so there is usually no need to call '
    'screen_labels again.';

const apiScreenLabelsSchema = {
  'type': 'object',
  'properties': {
    'all': {
      'type': 'boolean',
      'description': 'Everything, uncut: full texts, keyboard keys, system bars.',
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
    'label': {'type': 'string', 'description': 'The label, e.g. SD.'},
    'text': {'type': 'string', 'description': 'For type: the text.'},
    'enter': {
      'type': 'boolean',
      'description': 'For type: press Enter (Go, Search, Send) afterwards.',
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
  final label = '${input['label'] ?? ''}'.trim().toUpperCase();
  if (!RegExp(r'^[A-Z]{1,2}$').hasMatch(label)) {
    return (null, 'label must be one or two letters from screen_labels');
  }
  switch (input['action']) {
    case 'tap':
      return ('phone screen tap $label', null);
    case 'long_press':
      return ('phone screen long-press $label', null);
    case 'scroll_up':
      return ('phone screen scroll $label up', null);
    case 'scroll_down':
      return ('phone screen scroll $label down', null);
    case 'type':
      final text = input['text'];
      if (text is! String) return (null, 'type needs text');
      return (
        'phone screen type $label ${_quote(text)}'
            '${input['enter'] == true ? ' --enter' : ''}',
        null,
      );
  }
  return (null, 'action must be tap, long_press, type, scroll_up or scroll_down');
}
