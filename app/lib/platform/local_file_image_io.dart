import 'dart:io';

import 'package:material_ui/material_ui.dart';

Widget localFileImage(String path, String semanticLabel) {
  return Image.file(
    File(path),
    fit: BoxFit.cover,
    cacheWidth: 160,
    semanticLabel: semanticLabel,
    errorBuilder: (context, error, stackTrace) => const Center(
      child: Icon(Icons.image_outlined),
    ),
  );
}
