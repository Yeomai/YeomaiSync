import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:yeomai_sync/model/pending_message.dart';
import 'package:yeomai_sync/storage/queue_store_io.dart';

void main() {
  test('stages an attachment that only has in-memory bytes', () async {
    final directory = await Directory.systemTemp.createTemp('queue-stage-');
    addTearDown(() => directory.delete(recursive: true));
    final destination = p.join(directory.path, 'staged.png');
    final bytes = Uint8List.fromList([1, 2, 3, 4]);

    final staged = await stageAttachmentFile(
      PendingAttachment(
        id: 'image',
        name: 'clipboard.png',
        mime: 'image/png',
        size: bytes.length,
        bytes: bytes,
      ),
      destination,
    );

    expect(staged.path, destination);
    expect(await File(destination).readAsBytes(), bytes);
  });

  test(
    'falls back to bytes when the source path is no longer available',
    () async {
      final directory = await Directory.systemTemp.createTemp('queue-stage-');
      addTearDown(() => directory.delete(recursive: true));
      final destination = p.join(directory.path, 'staged.txt');
      final bytes = Uint8List.fromList([5, 6, 7]);

      final staged = await stageAttachmentFile(
        PendingAttachment(
          id: 'text',
          name: 'note.txt',
          mime: 'text/plain',
          size: bytes.length,
          path: p.join(directory.path, 'missing.txt'),
          bytes: bytes,
        ),
        destination,
      );

      expect(staged.path, destination);
      expect(await File(destination).readAsBytes(), bytes);
    },
  );
}
