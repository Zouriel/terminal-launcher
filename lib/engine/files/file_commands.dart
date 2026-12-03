// ignore_for_file: curly_braces_in_flow_control_structures, unnecessary_non_null_assertion, prefer_initializing_formals

import 'dart:io';

import '../../core/contracts.dart';

/// Dart implementations of the launcher's shared-storage commands.
class FileCommands {
  FileCommands({
    required String homeRoot,
    String? sdCardRoot,
    required PlatformServices platform,
  }) : _homeRoot = _cleanRoot(homeRoot),
       _sdCardRoot = sdCardRoot == null ? null : _cleanRoot(sdCardRoot),
       _platform = platform {
    _cwd = _homeRoot;
  }

  static const names = {
    'ls',
    'cd',
    'pwd',
    'open',
    'cat',
    'mkdir',
    'touch',
    'cp',
    'mv',
    'rm',
    'find',
  };

  final String _homeRoot;
  final String? _sdCardRoot;
  final PlatformServices _platform;
  late String _cwd;

  String get realCwd => _cwd;

  String get promptDir {
    if (_cwd == _homeRoot) return '~';
    if (_sdCardRoot != null &&
        (_cwd == _sdCardRoot || _cwd.startsWith('$_sdCardRoot/'))) {
      final suffix = _cwd
          .substring(_sdCardRoot!.length)
          .replaceFirst(RegExp(r'^/'), '');
      return suffix.isEmpty ? '~/sdcard' : '~/sdcard/$suffix';
    }
    return '~${_cwd.substring(_homeRoot.length)}';
  }

  void resetToHome() => _cwd = _homeRoot;

  Future<CommandResult> run(String name, List<String> args) async {
    if (!await _platform.hasPermission(LauncherPermission.files)) {
      return CommandResult.err(
        '$name: needs all files access permission. run: permissions',
      );
    }
    try {
      switch (name) {
        case 'ls':
          return await _ls(args);
        case 'cd':
          return await _cd(args);
        case 'pwd':
          return CommandResult.out(_cwd);
        case 'open':
          return await _open(args);
        case 'cat':
          return await _cat(args);
        case 'mkdir':
          return await _mkdir(args);
        case 'touch':
          return await _touch(args);
        case 'cp':
          return await _copyMove('cp', args);
        case 'mv':
          return await _copyMove('mv', args);
        case 'rm':
          return await _rm(args);
        case 'find':
          return await _find(args);
        default:
          return CommandResult.err('$name: command not found');
      }
    } on FileSystemException catch (e) {
      return CommandResult.err('$name: ${e.message}');
    } catch (_) {
      return CommandResult.err('$name: operation failed');
    }
  }

  Future<CommandResult> _ls(List<String> raw) async {
    var showAll = false;
    var long = false;
    final args = <String>[];
    for (final arg in raw) {
      if (arg == '-a') {
        showAll = true;
      } else if (arg == '-l') {
        long = true;
      } else if (arg == '-al' || arg == '-la') {
        showAll = true;
        long = true;
      } else if (arg.startsWith('-')) {
        return CommandResult.err('usage: ls [-a] [-l] [dir]');
      } else {
        args.add(arg);
      }
    }
    if (args.length > 1) {
      return CommandResult.err('usage: ls [-a] [-l] [dir]');
    }
    final directory = args.isEmpty ? _cwd : _resolve(args.single);
    if (!await Directory(directory).exists())
      return CommandResult.err(
        'ls: no such directory: ${args.isEmpty ? directory : args.single}',
      );
    if (args.isEmpty)
      return CommandResult(pane: filesPane(showAll: showAll), keepPane: true);
    final entries = await _entries(directory, showAll);
    return CommandResult(
      lines: [LogLine(entries.map((e) => _formatEntry(e, long)).join('\n'))],
    );
  }

  Future<CommandResult> _cd(List<String> args) async {
    final value = args.isEmpty ? '~' : args.single;
    final target = _resolve(value);
    if (!await Directory(target).exists() || !_insideAllowed(target))
      return CommandResult.err('cd: no such directory: $value');
    _cwd = target;
    return CommandResult(keepPane: true, pane: filesPane());
  }

  Future<CommandResult> _open(List<String> args) async {
    if (args.length != 1) return CommandResult.err('open: missing file');
    final path = _resolve(args.single);
    if (await Directory(path).exists()) {
      _cwd = path;
      return CommandResult(keepPane: true, pane: filesPane());
    }
    if (!await File(path).exists())
      return CommandResult.err('open: no such file: ${args.single}');
    if (!await _platform.openFile(path))
      return CommandResult.err('no app can open ${args.single}');
    return const CommandResult();
  }

  Future<CommandResult> _cat(List<String> args) async {
    if (args.length != 1) return CommandResult.err('cat: missing file');
    final path = _resolve(args.single);
    final file = File(path);
    if (!await file.exists())
      return CommandResult.err('cat: no such file: ${args.single}');
    if (await Directory(path).exists())
      return CommandResult.err('cat: ${args.single} is a directory');
    final lines = await file.readAsLines();
    return CommandResult(lines: [LogLine(lines.take(200).join('\n'))]);
  }

  Future<CommandResult> _mkdir(List<String> args) async {
    if (args.length != 1) return CommandResult.err('mkdir: missing operand');
    final path = _resolve(args.single);
    if (await FileSystemEntity.type(path) != FileSystemEntityType.notFound)
      return CommandResult.err('mkdir: ${args.single} already exists');
    await Directory(path).create();
    return CommandResult(keepPane: true, pane: filesPane());
  }

  Future<CommandResult> _touch(List<String> args) async {
    if (args.length != 1) return CommandResult.err('touch: missing file');
    final path = _resolve(args.single);
    if (await Directory(path).exists())
      return CommandResult.err('touch: ${args.single} already exists');
    await File(path).create(recursive: false);
    return CommandResult(keepPane: true, pane: filesPane());
  }

  Future<CommandResult> _copyMove(String command, List<String> raw) async {
    var recursive = false;
    var force = false;
    final args = <String>[];
    for (final arg in raw) {
      if (arg == '-r')
        recursive = true;
      else if (arg == '-f')
        force = true;
      else if (arg == '-rf' || arg == '-fr') {
        recursive = true;
        force = true;
      } else if (arg.startsWith('-')) {
        return CommandResult.err('usage: $command [-r] [-f] <from> <to>');
      } else {
        args.add(arg);
      }
    }
    if (args.length != 2)
      return CommandResult.err('$command: missing file operand');
    final source = _resolve(args[0]);
    var target = _resolve(args[1]);
    final sourceType = await FileSystemEntity.type(source);
    if (sourceType == FileSystemEntityType.notFound)
      return CommandResult.err('$command: no such file: ${args[0]}');
    if (sourceType == FileSystemEntityType.directory && !recursive)
      return CommandResult.err(
        '$command: ${args[0]} is a directory, use $command -r',
      );
    if (sourceType == FileSystemEntityType.directory && _inside(target, source))
      return CommandResult.err(
        '$command: cannot ${command == 'cp' ? 'copy' : 'move'} a folder into itself',
      );
    if (await Directory(target).exists()) target = _join(target, _base(source));
    if (_samePath(source, target)) {
      return CommandResult.err(
        '$command: cannot ${command == 'cp' ? 'copy' : 'move'} a file into itself',
      );
    }
    if (await FileSystemEntity.type(target) != FileSystemEntityType.notFound &&
        !force)
      return CommandResult.err('$command: ${args[1]} already exists');
    if (command == 'mv') {
      if (force &&
          await FileSystemEntity.type(target) !=
              FileSystemEntityType.notFound) {
        if (await Directory(target).exists()) {
          await Directory(target).delete(recursive: true);
        } else {
          await File(target).delete();
        }
      }
      if (sourceType == FileSystemEntityType.directory) {
        await Directory(source).rename(target);
      } else {
        await File(source).rename(target);
      }
    } else if (sourceType == FileSystemEntityType.directory) {
      await _copyDirectory(Directory(source), Directory(target), force);
    } else {
      await File(source).copy(target);
    }
    return CommandResult(keepPane: true, pane: filesPane());
  }

  Future<CommandResult> _rm(List<String> raw) async {
    var recursive = false;
    final args = <String>[];
    for (final arg in raw) {
      if (arg == '-r') {
        recursive = true;
      } else if (arg.startsWith('-')) {
        return CommandResult.err('usage: rm [-r] <name>');
      } else {
        args.add(arg);
      }
    }
    if (args.length != 1) return CommandResult.err('rm: missing operand');
    final path = _resolve(args.single);
    final type = await FileSystemEntity.type(path);
    if (type == FileSystemEntityType.notFound)
      return CommandResult.err('rm: no such file: ${args.single}');
    if (type == FileSystemEntityType.directory && !recursive)
      return CommandResult.err('rm: ${args.single} is a directory, use rm -r');
    if (type == FileSystemEntityType.directory) {
      final count = await Directory(path).list(recursive: false).length;
      if (count > 20) {
        return CommandResult(
          lines: [
            LogLine('rm: $count items in ${args.single}; type y to confirm'),
          ],
          pending: PendingPrompt((answer) async {
            if (answer.trim().toLowerCase() != 'y')
              return CommandResult.err('rm: cancelled');
            await Directory(path).delete(recursive: true);
            return CommandResult(keepPane: true, pane: filesPane());
          }),
        );
      }
      await Directory(path).delete(recursive: true);
    } else {
      await File(path).delete();
    }
    return CommandResult(keepPane: true, pane: filesPane());
  }

  Future<CommandResult> _find(List<String> args) async {
    if (args.length != 1) return CommandResult.err('find: missing text');
    final needle = args.single.toLowerCase();
    final found = <String>[];
    await for (final entity in Directory(
      _cwd,
    ).list(recursive: true, followLinks: false)) {
      if (_base(entity.path).toLowerCase().contains(needle))
        found.add(_displayPath(entity.path));
    }
    found.sort();
    return CommandResult(lines: [LogLine(found.join('\n'))]);
  }

  PaneSpec filesPane({bool showAll = false}) {
    final rows = <PaneRow>[];
    if (_cwd != _homeRoot)
      rows.add(
        const PaneRow(
          title: '..',
          leading: 'up',
          action: RunCommandAction('cd ..'),
        ),
      );
    final entities =
        Directory(_cwd)
            .listSync(followLinks: false)
            .where((e) => showAll || !_base(e.path).startsWith('.'))
            .toList()
          ..sort((a, b) => _base(a.path).compareTo(_base(b.path)));
    for (final entity in entities) {
      final isDir = FileSystemEntity.isDirectorySync(entity.path);
      rows.add(
        PaneRow(
          title: _base(entity.path),
          leading: isDir ? 'folder' : 'file',
          detail: isDir ? '' : _size(entity),
          action: RunCommandAction(
            '${isDir ? 'cd' : 'open'} ${_base(entity.path)}',
          ),
        ),
      );
    }
    return PaneSpec(kind: PaneKind.files, title: promptDir, rows: rows);
  }

  List<String> complete(String partial, {bool dirsOnly = false}) {
    final slash = partial.lastIndexOf('/');
    final dirPart = slash < 0 ? '' : partial.substring(0, slash + 1);
    final namePart = slash < 0 ? partial : partial.substring(slash + 1);
    final directory = _resolve(dirPart.isEmpty ? '.' : dirPart);
    final dir = Directory(directory);
    if (!dir.existsSync()) return const [];
    final results = <String>[];
    for (final entity in dir.listSync(followLinks: false)) {
      final name = _base(entity.path);
      if (!name.startsWith(namePart) ||
          (dirsOnly && !FileSystemEntity.isDirectorySync(entity.path)))
        continue;
      results.add(
        '$dirPart$name${FileSystemEntity.isDirectorySync(entity.path) ? '/' : ''}',
      );
    }
    results.sort();
    return results;
  }

  Future<List<FileSystemEntity>> _entries(String path, bool all) async =>
      (await Directory(path).list(followLinks: false).toList())
        ..removeWhere((e) => !all && _base(e.path).startsWith('.'))
        ..sort((a, b) => _base(a.path).compareTo(_base(b.path)));

  String _formatEntry(FileSystemEntity e, bool long) {
    final name =
        _base(e.path) + (FileSystemEntity.isDirectorySync(e.path) ? '/' : '');
    if (!long) return name;
    final stat = e.statSync();
    final date = stat.modified
        .toIso8601String()
        .replaceFirst('T', ' ')
        .substring(0, 16);
    return '${stat.size.toString().padLeft(10)} $date $name';
  }

  Future<void> _copyDirectory(
    Directory source,
    Directory target,
    bool force,
  ) async {
    await target.create(recursive: true);
    await for (final entity in source.list(followLinks: false)) {
      final destination = _join(target.path, _base(entity.path));
      if (await Directory(entity.path).exists()) {
        await _copyDirectory(
          Directory(entity.path),
          Directory(destination),
          force,
        );
      } else {
        if (await File(destination).exists() && !force)
          throw FileSystemException('already exists', destination);
        await File(entity.path).copy(destination);
      }
    }
  }

  String _resolve(String input) {
    if (input == '/' || input == '~' || input.isEmpty) return _homeRoot;
    if (input == '~/sdcard' || input.startsWith('~/sdcard/')) {
      if (_sdCardRoot == null) return '/__terminal_launcher_unavailable__';
      return _join(_sdCardRoot!, input.substring('~/sdcard'.length));
    }
    if (input.startsWith('~/')) {
      final resolved = _normalise(_join(_homeRoot, input.substring(2)));
      return _insideAllowed(resolved)
          ? resolved
          : '/__terminal_launcher_outside__';
    }
    final resolved = input.startsWith('/')
        ? _normalise(input)
        : _normalise(_join(_cwd, input));
    return _insideAllowed(resolved)
        ? resolved
        : '/__terminal_launcher_outside__';
  }

  bool _insideAllowed(String path) =>
      _inside(path, _homeRoot) ||
      (_sdCardRoot != null && _inside(path, _sdCardRoot!));
  bool _inside(String child, String parent) =>
      child == parent || child.startsWith('$parent/');
  bool _samePath(String a, String b) => _normalise(a) == _normalise(b);
  String _displayPath(String path) => path == _cwd
      ? '.'
      : path.startsWith('$_cwd/')
      ? path.substring(_cwd.length + 1)
      : path;
  static String _base(String path) => path.split('/').last;
  static String _join(String a, String b) =>
      _normalise('$a/${b.replaceFirst(RegExp(r'^/+'), '')}');
  static String _normalise(String path) {
    final parts = <String>[];
    for (final part in path.split('/')) {
      if (part.isEmpty || part == '.') continue;
      if (part == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else
        parts.add(part);
    }
    return '/${parts.join('/')}';
  }

  static String _cleanRoot(String path) => _normalise(path);
  static String _size(FileSystemEntity e) => e.statSync().size.toString();
}
