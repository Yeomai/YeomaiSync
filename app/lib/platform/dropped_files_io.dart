import 'dart:io';

import 'package:path/path.dart' as p;

import '../model/picked_file.dart';

Future<List<PickedFile>> readDroppedFiles(Iterable<String> paths) async {
  final files = <PickedFile>[];
  final seen = <String>{};
  for (final path in paths) {
    if (!seen.add(path)) continue;
    final file = File(path);
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      files.add(
        PickedFile(name: p.basename(path), size: stat.size, path: file.path),
      );
    } on FileSystemException {
      continue;
    }
  }
  return files;
}
