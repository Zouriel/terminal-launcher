import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/agent/agent_activity.dart';
import 'package:terminal_launcher/agent/agent_cli.dart';

void main() {
  test('tools map to the design groups by name, for every backend', () {
    expect(stateForTool('Bash'), ActivityState.running);
    expect(stateForTool('shell'), ActivityState.running);
    expect(stateForTool('run_command'), ActivityState.running);
    expect(stateForTool('Read'), ActivityState.reading);
    expect(stateForTool('Grep'), ActivityState.reading);
    expect(stateForTool('view_file'), ActivityState.reading);
    expect(stateForTool('Edit'), ActivityState.editing);
    expect(stateForTool('Write'), ActivityState.editing);
    expect(stateForTool('replace_file_content'), ActivityState.editing);
    expect(stateForTool('WebSearch'), ActivityState.web);
    expect(stateForTool('WebFetch'), ActivityState.web);
    expect(stateForTool('Task'), ActivityState.subAgent);
  });

  test('a tool event gives the blob its title and the main argument', () {
    final run = activityForTool('Bash: flutter test');
    expect(run.state, ActivityState.running);
    expect(run.title, r'$ flutter test');
    final read = activityForTool('Read: lib/home/rail.dart');
    expect(read.state, ActivityState.reading);
    expect(read.detail, 'lib/home/rail.dart');
    expect(activityForTool('Bash: cp photo.jpg ~/wallpapers').state, ActivityState.copying);
    expect(activityForTool('shell: ${'x' * 300}').title.length, lessThan(90), reason: 'one line');
  });

  test('done, failed and stopped end the work; stopped is not a failure', () {
    const working = AgentActivity(ActivityState.running, title: r'$ ls');
    expect(activityForEvent(const AgentEvent(AgentEventKind.done, 'all good'), working, agent: 'claude')!.state, ActivityState.done);
    final failed = activityForEvent(const AgentEvent(AgentEventKind.error, 'boom'), working, agent: 'claude')!;
    expect(failed.state, ActivityState.failed);
    expect(failed.state.sticky, isTrue);
    expect(activityForEvent(const AgentEvent(AgentEventKind.error, 'stopped'), working, agent: 'claude')!.state, ActivityState.done);
    expect(activityForEvent(const AgentEvent(AgentEventKind.session, 'id'), working, agent: 'claude'), isNull);
  });
}
