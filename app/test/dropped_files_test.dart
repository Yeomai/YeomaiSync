import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yeomai_sync/platform/dropped_files.dart';

void main() {
  test('reads dropped files and skips directories', () async {
    final directory = await Directory.systemTemp.createTemp('dropped-files-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File(p.join(directory.path, 'note.txt'));
    await file.writeAsString('hello');

    final files = await readDroppedFiles([
      file.path,
      file.path,
      directory.path,
    ]);

    expect(files, hasLength(1));
    expect(files.single.name, 'note.txt');
    expect(files.single.size, 5);
    expect(files.single.path, file.path);
  });
}
