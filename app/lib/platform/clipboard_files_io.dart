import 'dart:io';

import 'package:pasteboard/pasteboard.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../model/picked_file.dart';

Future<List<PickedFile>> readClipboardFiles() async {
  final result = <PickedFile>[];
  for (final path in await Pasteboard.files()) {
    final file = File(path);
    if (!await file.exists()) continue;
    result.add(
      PickedFile(name: p.basename(path), size: await file.length(), path: path),
    );
  }
  if (result.isNotEmpty) return result;

  final image = await Pasteboard.image;
  if (image == null || image.isEmpty) return const [];
  final directory = await getTemporaryDirectory();
  final name = 'clipboard-${DateTime.now().millisecondsSinceEpoch}.png';
  final file = File(p.join(directory.path, name));
  await file.writeAsBytes(image, flush: true);
  return [
    PickedFile(name: name, size: image.length, path: file.path, bytes: image),
  ];
}
