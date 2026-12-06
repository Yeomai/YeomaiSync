import 'package:material_ui/material_ui.dart';

bool isVideoName(String name) {
  final lower = name.toLowerCase();
  return const [
    '.mp4',
    '.mov',
    '.webm',
    '.mkv',
    '.avi',
    '.m4v',
  ].any(lower.endsWith);
}

bool isImageName(String name) {
  final lower = name.toLowerCase();
  return const [
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.heic',
    '.heif',
    '.avif',
  ].any(lower.endsWith);
}

IconData attachmentIcon(String name) {
  if (isVideoName(name)) return Icons.movie_outlined;
  if (isImageName(name)) return Icons.image_outlined;
  return Icons.insert_drive_file_outlined;
}

String formatBytes(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '$bytes B';
}

double snackBarWidth(BuildContext context) {
  final availableWidth = MediaQuery.sizeOf(context).width - 32;
  return availableWidth < 360 ? availableWidth : 360;
}

String shortFavoriteText(String text, {int maxCharacters = 5}) {
  final compact = text.trim().replaceAll(RegExp(r'\s+'), ' ');
  final runes = compact.runes.toList(growable: false);
  return runes.length > maxCharacters
      ? '${String.fromCharCodes(runes.take(maxCharacters))}…'
      : compact;
}

TextEditingValue insertTextAtSelection(
  TextEditingValue value,
  String inserted,
) {
  final selection = value.selection;
  if (!selection.isValid) {
    return value.copyWith(
      text: '${value.text}$inserted',
      selection: TextSelection.collapsed(
        offset: value.text.length + inserted.length,
      ),
      composing: TextRange.empty,
    );
  }

  final text = value.text.replaceRange(
    selection.start,
    selection.end,
    inserted,
  );
  return value.copyWith(
    text: text,
    selection: TextSelection.collapsed(
      offset: selection.start + inserted.length,
    ),
    composing: TextRange.empty,
  );
}
