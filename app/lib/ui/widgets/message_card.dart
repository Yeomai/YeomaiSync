import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../model/message.dart';
import '../ui_helpers.dart';
import 'image_preview_dialog.dart';

class MessageCard extends StatefulWidget {
  const MessageCard({
    super.key,
    required this.message,
    required this.onOpenAttachment,
    required this.onPreviewImage,
    required this.onDelete,
    required this.imageUrl,
    required this.imageHeaders,
    required this.downloadProgressFor,
    required this.isDownloaded,
  });

  final Message message;
  final ValueChanged<Attachment> onOpenAttachment;
  final Future<Uint8List> Function(Attachment) onPreviewImage;
  final VoidCallback onDelete;
  final String Function(Attachment) imageUrl;
  final Map<String, String> imageHeaders;
  final double? Function(String) downloadProgressFor;
  final bool Function(String) isDownloaded;

  @override
  State<MessageCard> createState() => _MessageCardState();
}

class _MessageCardState extends State<MessageCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          constraints: const BoxConstraints(maxWidth: 680),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(14, 11, 8, 10),
          decoration: BoxDecoration(
            color: _hovered
                ? Color.alphaBlend(
                    scheme.primary.withValues(alpha: 0.07),
                    scheme.surface,
                  )
                : scheme.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: _hovered
                  ? scheme.primary.withValues(alpha: 0.55)
                  : scheme.outlineVariant,
            ),
            boxShadow: _hovered
                ? [
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.11),
                      blurRadius: 18,
                      spreadRadius: 1,
                    ),
                  ]
                : const [],
          ),
          child: SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.message.text.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8, right: 6),
                    child: _TextCard(
                      text: widget.message.text,
                      showBorder: widget.message.attachments.isNotEmpty,
                    ),
                  ),
                ...widget.message.attachments.map(
                  (attachment) => Padding(
                    padding: const EdgeInsets.only(bottom: 8, right: 6),
                    child: _AttachmentCard(
                      attachment: attachment,
                      thumbnailUrl: attachment.mime.startsWith('image/')
                          ? widget.imageUrl(attachment)
                          : null,
                      thumbnailHeaders: widget.imageHeaders,
                      progress: widget.downloadProgressFor(attachment.id),
                      downloaded: widget.isDownloaded(attachment.id),
                      onOpen: () => widget.onOpenAttachment(attachment),
                      onPreview: () => widget.onPreviewImage(attachment),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Text(
                      DateFormat('MM-dd HH:mm')
                          .format(widget.message.createdAt),
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                    const Spacer(),
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: IconButton(
                        tooltip: '删除记录',
                        onPressed: widget.onDelete,
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          size: 20,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TextCard extends StatefulWidget {
  const _TextCard({required this.text, required this.showBorder});

  final String text;
  final bool showBorder;

  @override
  State<_TextCard> createState() => _TextCardState();
}

class _TextCardState extends State<_TextCard> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          width: snackBarWidth(context),
          content: const Text('已复制文字', textAlign: TextAlign.center),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Stack(
      children: [
        Container(
          width: double.infinity,
          constraints: const BoxConstraints(maxHeight: 180),
          padding: const EdgeInsets.fromLTRB(8, 8, 54, 8),
          decoration: BoxDecoration(
            color: widget.showBorder
                ? scheme.surfaceContainerLowest
                : Colors.transparent,
            borderRadius: BorderRadius.circular(13),
            border: widget.showBorder
                ? Border.all(color: scheme.outlineVariant)
                : null,
          ),
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
            child: Text(
              widget.text,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ),
        Positioned(
          right: 2,
          top: 0,
          bottom: 0,
          child: Center(
            child: IconButton(
              tooltip: '复制文字',
              onPressed: _copy,
              icon: const Icon(Icons.copy_rounded, size: 20),
            ),
          ),
        ),
      ],
    );
  }
}

class _AttachmentCard extends StatelessWidget {
  const _AttachmentCard({
    required this.attachment,
    required this.thumbnailUrl,
    required this.thumbnailHeaders,
    required this.progress,
    required this.downloaded,
    required this.onOpen,
    required this.onPreview,
  });

  final Attachment attachment;
  final String? thumbnailUrl;
  final Map<String, String> thumbnailHeaders;
  final double? progress;
  final bool downloaded;
  final VoidCallback onOpen;
  final Future<Uint8List> Function() onPreview;

  void _previewImage(BuildContext context) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black,
      builder: (context) =>
          ImagePreviewDialog(name: attachment.name, load: onPreview),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final video = attachment.mime.startsWith('video/');
    final image = attachment.mime.startsWith('image/');
    final icon = image
        ? Icons.image_outlined
        : video
        ? Icons.movie_outlined
        : Icons.insert_drive_file_outlined;
    final label = image
        ? '图片'
        : video
        ? '视频'
        : '文件';
    final desktop =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux);
    final actionLabel = downloaded ? (desktop ? '打开文件所在文件夹' : '查看文件') : '下载原文件';
    return Stack(
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(8, 8, 54, 8),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Row(
            children: [
              Semantics(
                button: image && thumbnailUrl != null,
                label: image && thumbnailUrl != null
                    ? '预览图片 ${attachment.name}'
                    : null,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: image && thumbnailUrl != null
                      ? () => _previewImage(context)
                      : null,
                  child: Tooltip(
                    message: image && thumbnailUrl != null ? '预览图片' : label,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox.square(
                        dimension: 54,
                        child: thumbnailUrl == null
                            ? ColoredBox(
                                color: scheme.primaryContainer,
                                child: Icon(
                                  icon,
                                  color: scheme.onPrimaryContainer,
                                ),
                              )
                            : Image.network(
                                thumbnailUrl!,
                                headers: thumbnailHeaders,
                                fit: BoxFit.cover,
                                cacheWidth: 160,
                                semanticLabel: attachment.name,
                                errorBuilder: (context, error, stackTrace) =>
                                    ColoredBox(
                                      color: scheme.primaryContainer,
                                      child: Icon(
                                        Icons.image_outlined,
                                        color: scheme.onPrimaryContainer,
                                      ),
                                    ),
                              ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      attachment.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      '$label · ${formatBytes(attachment.size)}',
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Positioned(
          right: 2,
          top: 0,
          bottom: 0,
          child: Center(
            child: IconButton(
              tooltip: actionLabel,
              onPressed: progress == null ? onOpen : null,
              icon: progress == null
                  ? Icon(
                      downloaded
                          ? Icons.visibility_outlined
                          : Icons.download_rounded,
                    )
                  : SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        value: progress,
                        strokeWidth: 2,
                      ),
                    ),
            ),
          ),
        ),
      ],
    );
  }
}
