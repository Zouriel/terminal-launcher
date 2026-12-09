import '../core/contracts.dart' show CustomAgent;
import 'agent_cli.dart';

/// An agent the user added in the settings ([CustomAgent]): their command line,
/// run in Arch's bash the way the built-in agents run (tl-exec, same rights).
///
/// The prompt is never written into the shell text. The command runs as a
/// `bash -lc` script whose first argument is the prompt; a `{prompt}` in the
/// command becomes a reference to that argument ("$1"), quoted to suit where it
/// stands. Without `{prompt}` the prompt goes to the command's input.
/// Everything the command prints is the reply; a non-zero exit is a failure.
///
/// It keeps no conversation: each prompt runs the command afresh (and, from
/// the home chat, carries the launcher's context each time).
class CustomAgentCli extends AgentCli {
  const CustomAgentCli(this.agent);

  final CustomAgent agent;

  @override
  String get name => agent.name;

  @override
  String get title => agent.name;

  @override
  bool get custom => true;

  @override
  bool get plainOutput => true;

  @override
  String get model => '';

  @override
  String get defaultModel => '';

  @override
  AgentCli withModel(String model) => this;

  /// The name bash gives the script (its `$0`).
  String get scriptName => 'tl-agent-${agent.name}';

  @override
  List<String> argv(String prompt, {String? session}) => [
        'bash',
        '-lc',
        script(agent.command, workdir: agent.workdir.isNotEmpty),
        scriptName,
        if (agent.promptInCommand) prompt else '',
        agent.workdir,
      ];

  @override
  String? stdinFor(String prompt) => agent.promptInCommand ? null : prompt;

  @override
  String get loginCommand => '';

  @override
  String openCommand(String? session) => '';

  @override
  List<String> get binaryPaths => const [];

  @override
  List<String> get credentialPaths => const [];

  @override
  List<AgentEvent> parse(String line) => const [];

  /// The bash script for [command]: `$1` is the prompt, `$2` the working
  /// folder (`~` is the home folder) when [workdir] is set.
  static String script(String command, {bool workdir = false}) {
    final body = withPromptArgument(command);
    if (!workdir) return body;
    return 'd=\$2; case \$d in "~"|"~/"*) d=\$HOME\${d#"~"};; esac\n'
        'cd -- "\$d" || exit 1\n'
        '$body';
  }

  /// [command] with each `{prompt}` replaced by a reference to the prompt
  /// argument, never by the prompt itself: `"$1"` outside quotes, `$1` inside
  /// double quotes, and `'"$1"'` (close, quoted reference, reopen) inside
  /// single quotes (`'"$1"$'` inside `$'...'`). Command substitutions
  /// (`$(...)`, backticks) and subshells start afresh and comments are copied
  /// as they are. So the prompt is always one word and never shell code.
  /// (Here-documents are not followed: there `{prompt}` gets literal quotes.)
  static String withPromptArgument(String command) {
    const p = CustomAgent.placeholder;
    final out = StringBuffer();
    // 0 none, 1 single, 2 double, 3 $'...'
    var quote = 0;
    // The quoting to return to at each `)` or closing backtick.
    final outer = <(int, String)>[];
    var i = 0;
    bool wordStart() {
      if (i == 0) return true;
      return ' \t\n;|&()'.contains(command[i - 1]);
    }

    while (i < command.length) {
      if (command.startsWith(p, i)) {
        out.write(switch (quote) {
          0 => '"\$1"',
          1 => '\'"\$1"\'',
          3 => '\'"\$1"\$\'',
          _ => '\$1',
        });
        i += p.length;
        continue;
      }
      final c = command[i];
      if (quote != 1 && c == '\\' && i + 1 < command.length) {
        // An escaped character (outside single quotes): copied as it is.
        out
          ..write(c)
          ..write(command[i + 1]);
        i += 2;
        continue;
      }
      if (quote == 1 || quote == 3) {
        if (c == "'") quote = 0;
        out.write(c);
        i++;
        continue;
      }
      // Unquoted or in double quotes.
      if (c == r'$' && i + 1 < command.length && command[i + 1] == '(') {
        outer.add((quote, ')'));
        quote = 0;
        out.write(r'$(');
        i += 2;
        continue;
      }
      if (c == '`') {
        if (outer.isNotEmpty && outer.last.$2 == '`' && quote == 0) {
          quote = outer.removeLast().$1;
        } else {
          outer.add((quote, '`'));
          quote = 0;
        }
        out.write(c);
        i++;
        continue;
      }
      if (quote == 2) {
        if (c == '"') quote = 0;
        out.write(c);
        i++;
        continue;
      }
      // Unquoted.
      if (c == '#' && wordStart()) {
        // A comment, to the end of the line.
        final end = command.indexOf('\n', i);
        final stop = end < 0 ? command.length : end;
        out.write(command.substring(i, stop));
        i = stop;
        continue;
      }
      if (c == r'$' && i + 1 < command.length && command[i + 1] == "'") {
        quote = 3;
        out.write(r"$'");
        i += 2;
        continue;
      }
      if (c == "'") quote = 1;
      if (c == '"') quote = 2;
      if (c == '(') outer.add((0, ')'));
      if (c == ')' && outer.isNotEmpty && outer.last.$2 == ')') quote = outer.removeLast().$1;
      out.write(c);
      i++;
    }
    return out.toString();
  }
}
