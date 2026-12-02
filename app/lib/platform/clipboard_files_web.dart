import 'package:pasteboard/pasteboard.dart';

import '../model/picked_file.dart';

Future<List<PickedFile>> readClipboardFiles() async {
  final image = await Pasteboard.image;
  if (image == null || image.isEmpty) return const [];
  return [
    PickedFile(
      name: 'clipboard-${DateTime.now().millisecondsSinceEpoch}.png',
      size: image.length,
      bytes: image,
    ),
  ];
}
