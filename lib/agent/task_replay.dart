import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The result of one command issued in the Arch userland.
class TaskReplayCommandResult {
  const TaskReplayCommandResult(this.exitCode, this.stdout, this.stderr);

  final int exitCode;
  final String stdout;
  final String stderr;
}

/// What stopped a deterministic named-task replay.
enum TaskReplayStatus { complete, failed, needsAgent }

class TaskReplayResult {
  const TaskReplayResult({
    required this.status,
    required this.summary,
    this.step,
    this.seen = '',
  });

  final TaskReplayStatus status;
  final String summary;
  final int? step;
  final String seen;
  bool get ok => status == TaskReplayStatus.complete;
}

/// Runs the persisted replay format without depending on a guest-language
/// runtime. Commands still execute in Arch, exactly as agent tool commands do.
class TaskReplayRunner {
  TaskReplayRunner({
    required this.exec,
    Future<String> Function(String path)? readFile,
  }) : _readFile = readFile ?? ((path) => File(path).readAsString());

  final Future<TaskReplayCommandResult> Function(List<String> argv) exec;
  final Future<String> Function(String path) _readFile;

  Future<TaskReplayResult> run(String replayFilePath) async {
    final String source;
    try {
      source = await _readFile(replayFilePath);
    } catch (_) {
      return const TaskReplayResult(
        status: TaskReplayStatus.failed,
        summary: 'no replay file',
      );
    }
    final steps = parseTaskReplay(source);
    if (steps == null) {
      return const TaskReplayResult(
        status: TaskReplayStatus.failed,
        summary: 'invalid replay JSON',
      );
    }
    for (var index = 0; index < steps.length; index++) {
      final step = steps[index];
      final number = index + 1;
      if (step.password || step.cmd.contains('<password:')) {
        return TaskReplayResult(
          status: TaskReplayStatus.needsAgent,
          step: number,
          summary: 'step $number needs password; hand over to agent',
        );
      }
      final command = await exec(['bash', '-lc', step.cmd]);
      if (command.exitCode != 0) {
        return TaskReplayResult(
          status: TaskReplayStatus.failed,
          step: number,
          summary:
              'step $number command failed: ${_oneLine(command.stderr.isNotEmpty ? command.stderr : command.stdout)}',
        );
      }
      if (step.waitMs > 0)
        await Future<void>.delayed(Duration(milliseconds: step.waitMs));
      if (step.expect.isEmpty) continue;

      final screen = await exec(const ['phone', '--json', 'screen']);
      final seen = screen.stdout.trim();
      if (screen.exitCode != 0) {
        return TaskReplayResult(
          status: TaskReplayStatus.failed,
          step: number,
          seen: seen,
          summary:
              'step $number screen check failed: ${_oneLine(screen.stderr)}',
        );
      }
      if (!_matches(step.expect, seen)) {
        return TaskReplayResult(
          status: TaskReplayStatus.failed,
          step: number,
          seen: seen,
          summary:
              'step $number expected ${jsonEncode(step.expect)}; saw ${_oneLine(seen, 800)}',
        );
      }
    }
    return const TaskReplayResult(
      status: TaskReplayStatus.complete,
      summary: 'replay complete',
    );
  }

  static bool _matches(Map<String, Object?> expect, String source) {
    try {
      final raw = jsonDecode(source);
      if (raw is! Map) return false;
      final package = expect['package'] as String?;
      if (package != null && raw['package'] != package) return false;
      final texts = expect['texts_any'] as List<String>?;
      if (texts == null || texts.isEmpty) return true;
      final labels = <String>[];
      final nodes = raw['nodes'];
      if (nodes is List) {
        for (final node in nodes) {
          if (node is Map) {
            for (final key in ['text', 'description']) {
              final value = node[key];
              if (value is String) labels.add(value.toLowerCase());
            }
          }
        }
      }
      return texts.any(
        (text) => labels.any((label) => label.contains(text.toLowerCase())),
      );
    } catch (_) {
      return false;
    }
  }

  static String _oneLine(String value, [int max = 240]) {
    final line = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return line.length <= max ? line : '${line.substring(0, max)}…';
  }
}

/// Strict schema shared by the writer prompt and the replay runner.
class TaskReplayStep {
  const TaskReplayStep({
    required this.cmd,
    required this.waitMs,
    required this.expect,
    required this.password,
  });
  final String cmd;
  final int waitMs;
  final Map<String, Object?> expect;
  final bool password;

  static TaskReplayStep? fromJson(Object? raw) {
    if (raw is! Map ||
        raw['cmd'] is! String ||
        (raw['cmd'] as String).trim().isEmpty)
      return null;
    if (raw.containsKey('password') && raw['password'] is! bool) return null;
    final password = raw['password'] == true;
    final cmd = raw['cmd'] as String;
    if (!password &&
        !cmd.startsWith('phone launch ') &&
        !cmd.startsWith('phone screen ')) {
      return null;
    }
    final wait = raw['wait_ms'];
    if (wait != null && (wait is! int || wait < 0 || wait > 600000))
      return null;
    final expected = raw['expect'];
    if (expected != null && expected is! Map) return null;
    final expect = expected == null
        ? <String, Object?>{}
        : Map<String, Object?>.from(expected);
    if (expect.keys.any((key) => key != 'package' && key != 'texts_any'))
      return null;
    if (expect['package'] != null && expect['package'] is! String) return null;
    final texts = expect['texts_any'];
    if (texts != null &&
        (texts is! List || texts.any((text) => text is! String)))
      return null;
    if (texts is List) expect['texts_any'] = List<String>.from(texts);
    return TaskReplayStep(
      cmd: cmd,
      waitMs: wait ?? 0,
      expect: expect,
      password: password,
    );
  }
}

List<TaskReplayStep>? parseTaskReplay(String source) {
  try {
    final raw = jsonDecode(source);
    if (raw is! List) return null;
    final steps = raw.map(TaskReplayStep.fromJson).toList();
    return steps.any((step) => step == null)
        ? null
        : steps.cast<TaskReplayStep>();
  } catch (_) {
    return null;
  }
}
