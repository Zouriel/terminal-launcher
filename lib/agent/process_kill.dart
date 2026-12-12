import 'dart:async';
import 'dart:io';

class _ProcStat {
  const _ProcStat(this.state, this.ppid, this.pgrp, this.startTime);
  final String state;
  final int ppid;
  final int pgrp;
  final String startTime;
}

_ProcStat? _stat(int pid) {
  try {
    final text = File('/proc/$pid/stat').readAsStringSync();
    final close = text.lastIndexOf(')');
    if (close < 0) return null;
    final fields = text.substring(close + 2).trim().split(RegExp(r'\s+'));
    // After "(comm) ": 0=state, 1=ppid, 2=pgrp, ..., 19=starttime.
    if (fields.length < 20) return null;
    return _ProcStat(fields[0], int.parse(fields[1]), int.parse(fields[2]), fields[19]);
  } catch (_) {
    return null;
  }
}

List<int> _childrenOf(int pid) {
  final fromChildren = <int>[];
  try {
    for (final task in Directory('/proc/$pid/task').listSync()) {
      final file = File('${task.path}/children');
      if (file.existsSync()) {
        for (final token in file.readAsStringSync().trim().split(RegExp(r'\s+'))) {
          final parsed = int.tryParse(token);
          if (parsed != null) fromChildren.add(parsed);
        }
      }
    }
  } catch (_) {}
  if (fromChildren.isNotEmpty) return fromChildren;
  final found = <int>[];
  try {
    for (final entry in Directory('/proc').listSync()) {
      final p = int.tryParse(entry.path.split('/').last);
      if (p == null) continue;
      final stat = _stat(p);
      if (stat != null && stat.ppid == pid) found.add(p);
    }
  } catch (_) {}
  return found;
}

/// All descendant PIDs of [rootPid] in post-order (deepest children first).
List<int> descendantPids(int rootPid) {
  // Test doubles may use small sentinel pids; never inspect or signal init/kernel.
  if (rootPid <= 2 || _stat(rootPid) == null) return const [];
  final result = <int>[];
  final seen = <int>{rootPid};
  void visit(int pid) {
    for (final child in _childrenOf(pid)) {
      if (seen.add(child)) {
        visit(child);
        result.add(child);
      }
    }
  }

  visit(rootPid);
  return result;
}

/// True when [pid] currently exists in `/proc` and is not a zombie.
bool isPidAlive(int pid) {
  if (pid <= 0) return false;
  final stat = _stat(pid);
  return stat != null && stat.state != 'Z';
}

bool _isSameLiveProcess(int pid, String expectedStartTime) {
  if (pid <= 0) return false;
  final stat = _stat(pid);
  return stat != null && stat.state != 'Z' && stat.startTime == expectedStartTime;
}

void _collectDescendants(int seedPid, Map<int, String> tracked) {
  for (final pid in descendantPids(seedPid)) {
    if (tracked.containsKey(pid)) continue;
    final stat = _stat(pid);
    if (stat != null && stat.state != 'Z') {
      tracked[pid] = stat.startTime;
    }
  }
}

void _signalTree(
  Process process,
  ProcessSignal signal,
  int? ownedPgrp,
  Map<int, String> tracked,
) {
  if (ownedPgrp != null) {
    try {
      Process.killPid(-ownedPgrp, signal);
    } catch (_) {}
  }
  for (final entry in tracked.entries.toList()) {
    if (_isSameLiveProcess(entry.key, entry.value)) {
      try {
        Process.killPid(entry.key, signal);
      } catch (_) {}
    }
  }
  try {
    process.kill(signal);
  } catch (_) {}
}

bool _anyTrackedAlive(Map<int, String> tracked) =>
    tracked.entries.any((e) => _isSameLiveProcess(e.key, e.value));

Future<bool> _waitGone(
  Future<int> exitCode,
  Map<int, String> tracked,
  Duration limit,
  bool Function() parentExited,
) async {
  final deadline = DateTime.now().add(limit);
  while (true) {
    if (parentExited() && !_anyTrackedAlive(tracked)) return true;
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) return parentExited() && !_anyTrackedAlive(tracked);
    final step = remaining < const Duration(milliseconds: 25) ? remaining : const Duration(milliseconds: 25);
    if (!parentExited()) {
      await Future.any<void>([
        exitCode.then((_) {}).catchError((_) {}),
        Future<void>.delayed(step),
      ]);
    } else {
      await Future<void>.delayed(step);
    }
  }
}

/// Kills [process] and its entire process tree / process group:
/// SIGINT immediately, escalating to SIGTERM after [sigtermAfter], then
/// SIGKILL after [sigkillAfter] if the process or any descendant survives.
/// Validates `/proc/<pid>/stat` start time before signaling tracked descendants
/// so PID reuse can never signal an unrelated process.
Future<void> killProcessTree(
  Process process, {
  Duration sigtermAfter = const Duration(milliseconds: 400),
  Duration sigkillAfter = const Duration(milliseconds: 800),
  Future<int>? exitCode,
}) async {
  final code = exitCode ?? process.exitCode;
  var exited = false;
  unawaited(code.then((_) => exited = true).catchError((_) => exited = true));

  final root = process.pid;
  final rootStat = root > 2 ? _stat(root) : null;
  // Remember if root owns its own process group so stages 2 & 3 can still
  // signal -ownedPgrp even after root itself has exited.
  final int? ownedPgrp = (rootStat != null && rootStat.pgrp == root) ? root : null;

  final tracked = <int, String>{};
  void snapshot() {
    _collectDescendants(root, tracked);
    for (final pid in tracked.keys.toList()) {
      if (_isSameLiveProcess(pid, tracked[pid]!)) {
        _collectDescendants(pid, tracked);
      }
    }
  }

  snapshot();
  _signalTree(process, ProcessSignal.sigint, ownedPgrp, tracked);
  if (await _waitGone(code, tracked, sigtermAfter, () => exited)) return;

  snapshot();
  _signalTree(process, ProcessSignal.sigterm, ownedPgrp, tracked);
  if (await _waitGone(code, tracked, sigkillAfter, () => exited)) return;

  snapshot();
  _signalTree(process, ProcessSignal.sigkill, ownedPgrp, tracked);
  await _waitGone(code, tracked, const Duration(milliseconds: 250), () => exited);
}
