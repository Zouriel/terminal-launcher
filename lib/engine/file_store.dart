import 'dart:io';

abstract class FileStore {
  Future<String?> read(String name);
  Future<void> write(String name, String data);
}

class DiskFileStore implements FileStore {
  DiskFileStore(this.dir);
  final String dir;

  @override
  Future<String?> read(String name) async {
    try {
      return await File('$dir/$name').readAsString();
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> write(String name, String data) async {
    final directory = Directory(dir);
    if (!await directory.exists()) await directory.create(recursive: true);
    await File('$dir/$name').writeAsString(data);
  }
}

class MemoryFileStore implements FileStore {
  final Map<String, String> files = {};

  @override
  Future<String?> read(String name) async => files[name];

  @override
  Future<void> write(String name, String data) async => files[name] = data;
}
