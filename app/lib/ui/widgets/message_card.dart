import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../model/message.dart';
import '../../model/direct_transfer.dart';
import '../../platform/local_file_image.dart';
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
    this.onOpenDirectFile,
    this.directFilePath,
    this.onPreviewDirectFile,
    this.currentDeviceId,
    this.isFavorite = false,
    this.onFavorite,
    this.onUnfavorite,
  });

  final Message message;
  final ValueChanged<Attachment> onOpenAttachment;
  final Future<Uint8List> Function(Attachment) onPreviewImage;
  final VoidCallback onDelete;
  final String Function(Attachment) imageUrl;
  final Map<String, String> imageHeaders;
  final double? Function(String) downloadProgressFor;
  final bool Function(String) isDownloaded;
  final ValueChanged<DirectTransferFile>? onOpenDirectFile;
  final String? Function(String)? directFilePath;
  final Future<Uint8List> Function(DirectTransferFile)? onPreviewDirectFile;
  final String? currentDeviceId;
  final bool isFavorite;
  final Future<void> Function()? onFavorite;
  final VoidCallback? onUnfavorite;

  @override
  State<MessageCard> createState() => _MessageCardState();
}

class _MessageCardState extends State<MessageCard>
    with SingleTickerProviderStateMixin {
  bool _hovered = false;
  bool _menuOpen = false;
  late final AnimationController _glow;

  @override
  void initState() {
    super.initState();
    _glow = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    );
    _syncGlow();
  }

  @override
  void didUpdateWidget(covariant MessageCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isFavorite != widget.isFavorite) _syncGlow();
  }

  void _syncGlow() {
    if (widget.isFavorite) {
      if (!_glow.isAnimating) _glow.repeat();
    } else {
      _glow.stop();
      _glow.value = 0;
    }
  }

  @override
  void dispose() {
    _glow.dispose();
    super.dispose();
  }

  Future<void> _showContextMenu(Offset position) async {
    if (_menuOpen) return;
    _menuOpen = true;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: [
        PopupMenuItem<String>(
          value: widget.isFavorite ? 'remove' : 'favorite',
          child: Row(
            children: [
              Icon(
                widget.isFavorite
                    ? Icons.star_rounded
                    : Icons.star_border_rounded,
                size: 18,
              ),
              const SizedBox(width: 10),
              Text(widget.isFavorite ? '取消收藏' : '收藏'),
            ],
          ),
        ),
      ],
    );
    _menuOpen = false;
    if (!mounted || action == null) return;
    if (action == 'favorite') {
      await widget.onFavorite?.call();
    } else if (action == 'remove') {
      widget.onUnfavorite?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: AnimatedBuilder(
            animation: _glow,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              width: double.infinity,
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
                contextMenuBuilder: (context, _) => const SizedBox.shrink(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.isFavorite)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: const Icon(
                          Icons.star_rounded,
                          size: 18,
                          color: Color(0xFFF5B942),
                          semanticLabel: '已收藏',
                        ),
                      ),
                    if (widget.message.isDirectTransfer &&
                        widget.message.directTransfer!.text.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8, right: 6),
                        child: _TextCard(
                          text: widget.message.directTransfer!.text,
                          showBorder:
                              widget.message.directTransfer!.files.isNotEmpty,
                        ),
                      )
                    else if (!widget.message.isDirectTransfer &&
                        widget.message.text.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8, right: 6),
                        child: _TextCard(
                          text: widget.message.text,
                          showBorder: widget.message.attachments.isNotEmpty,
                        ),
                      ),
                    ...(widget.message.isDirectTransfer
                            ? widget.message.directTransfer!.files
                                  .map(
                                    (file) => Attachment(
                                      id: file.id,
                                      name: file.name,
                                      mime: file.mime,
                                      size: file.size,
                                    ),
                                  )
                                  .toList(growable: false)
                            : widget.message.attachments)
                        .map(
                          (attachment) => Padding(
                            padding: const EdgeInsets.only(bottom: 8, right: 6),
                            child: _AttachmentCard(
                              attachment: attachment,
                              localPath: widget.message.isDirectTransfer
                                  ? widget.directFilePath?.call(attachment.id)
                                  : null,
                              thumbnailUrl:
                                  !widget.message.isDirectTransfer &&
                                      attachment.mime.startsWith('image/')
                                  ? widget.imageUrl(attachment)
                                  : null,
                              thumbnailHeaders: widget.imageHeaders,
                              progress: widget.message.isDirectTransfer
                                  ? null
                                  : widget.downloadProgressFor(attachment.id),
                              downloaded: widget.message.isDirectTransfer
                                  ? widget.directFilePath?.call(
                                          attachment.id,
                                        ) !=
                                        null
                                  : widget.isDownloaded(attachment.id),
                              showAction:
                                  !widget.message.isDirectTransfer ||
                                  widget.directFilePath?.call(attachment.id) !=
                                      null,
                              onOpen: () {
                                if (widget.message.isDirectTransfer) {
                                  final file = widget
                                      .message
                                      .directTransfer!
                                      .files
                                      .firstWhere(
                                        (file) => file.id == attachment.id,
                                      );
                                  widget.onOpenDirectFile?.call(file);
                                } else {
                                  widget.onOpenAttachment(attachment);
                                }
                              },
                              onPreview: () {
                                if (widget.message.isDirectTransfer) {
                                  final file = widget
                                      .message
                                      .directTransfer!
                                      .files
                                      .firstWhere(
                                        (file) => file.id == attachment.id,
                                      );
                                  return widget.onPreviewDirectFile?.call(
                                        file,
                                      ) ??
                                      Future<Uint8List>.value(Uint8List(0));
                                }
                                return widget.onPreviewImage(attachment);
                              },
                            ),
                          ),
                        ),
                    Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Text(
                                DateFormat('MM-dd HH:mm')
                                    .format(widget.message.createdAt),
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant,
                                  fontSize: 11,
                                ),
                              ),
                              if (widget.message.directTransfer != null) ...[
                                const SizedBox(width: 10),
                                Flexible(
                                  child: _DirectPeerLabel(
                                    name:
                                        widget
                                                .message
                                                .directTransfer!
                                                .sender
                                                .id ==
                                            widget.currentDeviceId
                                        ? widget
                                              .message
                                              .directTransfer!
                                              .recipient
                                              .name
                                        : widget
                                              .message
                                              .directTransfer!
                                              .sender
                                              .name,
                                    peerReceives:
                                        widget
                                            .message
                                            .directTransfer!
                                            .sender
                                            .id ==
                                        widget.currentDeviceId,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        Builder(
                          builder: (buttonContext) => IconButton(
                            tooltip: '更多操作',
                            onPressed: () {
                              final box =
                                  buttonContext.findRenderObject() as RenderBox;
                              final topLeft = box.localToGlobal(Offset.zero);
                              unawaited(
                                _showContextMenu(
                                  topLeft + box.size.center(Offset.zero),
                                ),
                              );
                            },
                            icon: const Icon(
                              Icons.more_horiz_rounded,
                              size: 20,
                            ),
                          ),
                        ),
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
            builder: (context, child) {
              if (!widget.isFavorite) return child!;
              return CustomPaint(
                key: const ValueKey('favorite-card-glow'),
                foregroundPainter: _FavoriteGlowPainter(
                  progress: _glow.value,
                  color: scheme.primary,
                ),
                child: child,
              );
            },
          ),
        ),
      ),
    );
  }
}

String _shortDeviceName(String name) => name.split('·').last.trim();

class _DirectPeerLabel extends StatelessWidget {
  const _DirectPeerLabel({required this.name, required this.peerReceives});

  final String name;
  final bool peerReceives;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    const green = Color(0xFF16A36A);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            _shortDeviceName(name),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Container(
          key: const ValueKey('direct-direction-badge'),
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 0.5),
          decoration: BoxDecoration(
            border: Border.all(color: green, width: 0.8),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            peerReceives ? '收' : '发',
            style: const TextStyle(
              color: green,
              fontSize: 9,
              height: 1.15,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _FavoriteGlowPainter extends CustomPainter {
  const _FavoriteGlowPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final glowBorder = Path()
      ..addRRect(
        RRect.fromRectAndRadius(rect.deflate(2), const Radius.circular(16)),
      );
    final border = Path()
      ..addRRect(
        RRect.fromRectAndRadius(rect.deflate(1), const Radius.circular(17)),
      );
    final glowMetric = glowBorder.computeMetrics().first;
    final metric = border.computeMetrics().first;
    final tailLength = math.min(220.0, metric.length * 0.24);
    const pieces = 12;
    final head = metric.length * progress;
    final bright = Color.alphaBlend(
      Colors.white.withValues(alpha: 0.82),
      color,
    );

    for (var index = 0; index < pieces; index++) {
      final strength = (index + 1) / pieces;
      final start = (head - tailLength + tailLength * strength) % metric.length;
      final length = tailLength / pieces;
      final segment = _extractSegment(metric, start, length);
      final glowStart = glowMetric.length * (start / metric.length);
      final glowLength = glowMetric.length * (length / metric.length);
      final glowSegment = _extractSegment(glowMetric, glowStart, glowLength);
      canvas.drawPath(
        glowSegment,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: 0.2 * strength),
      );
      canvas.drawPath(
        segment,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..color = Color.lerp(
            color,
            bright,
            strength,
          )!.withValues(alpha: 0.92 * strength),
      );
    }
  }

  Path _extractSegment(PathMetric metric, double start, double length) {
    final remaining = metric.length - start;
    if (length <= remaining) {
      return metric.extractPath(start, start + length);
    }
    return metric.extractPath(start, metric.length)
      ..addPath(metric.extractPath(0, length - remaining), Offset.zero);
  }

  @override
  bool shouldRepaint(covariant _FavoriteGlowPainter oldDelegate) {
    return progress != oldDelegate.progress || color != oldDelegate.color;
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
    required this.localPath,
    required this.thumbnailUrl,
    required this.thumbnailHeaders,
    required this.progress,
    required this.downloaded,
    required this.showAction,
    required this.onOpen,
    required this.onPreview,
  });

  final Attachment attachment;
  final String? localPath;
  final String? thumbnailUrl;
  final Map<String, String> thumbnailHeaders;
  final double? progress;
  final bool downloaded;
  final bool showAction;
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
    final hasThumbnail = localPath != null || thumbnailUrl != null;
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 6, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        children: [
          Semantics(
            button: image && hasThumbnail,
            label: image && hasThumbnail ? '预览图片 ${attachment.name}' : null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: image && hasThumbnail
                  ? () => _previewImage(context)
                  : null,
              child: Tooltip(
                message: image && hasThumbnail ? '预览图片' : label,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox.square(
                    dimension: 54,
                    child: !hasThumbnail
                        ? ColoredBox(
                            color: scheme.primaryContainer,
                            child: Icon(icon, color: scheme.onPrimaryContainer),
                          )
                        : localPath != null
                        ? localFileImage(localPath!, attachment.name)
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
                  showAction
                      ? '$label · ${formatBytes(attachment.size)}'
                      : '$label · ${formatBytes(attachment.size)} · 未保存在本机',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (showAction)
            IconButton.filledTonal(
              tooltip: actionLabel,
              onPressed: progress == null ? onOpen : null,
              icon: progress == null
                  ? Icon(
                      downloaded
                          ? Icons.open_in_new_rounded
                          : Icons.download_rounded,
                    )
                  : SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(
                        value: progress,
                        strokeWidth: 2,
                      ),
                    ),
            )
          else
            const Tooltip(
              message: '文件未保存在本机',
              child: SizedBox.square(
                dimension: 40,
                child: Icon(Icons.cloud_off_outlined, size: 20),
              ),
            ),
        ],
      ),
    );
  }
}
