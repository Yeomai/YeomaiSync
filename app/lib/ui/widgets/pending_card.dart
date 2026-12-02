import 'package:material_ui/material_ui.dart';

import '../../model/pending_message.dart';

class PendingCard extends StatelessWidget {
  const PendingCard({
    super.key,
    required this.pending,
    required this.status,
    required this.error,
    required this.onRetry,
    required this.onRemove,
  });

  final PendingMessage pending;
  final PendingStatus status;
  final String? error;
  final VoidCallback onRetry;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = switch (status) {
      PendingStatus.queued => '待发送',
      PendingStatus.uploading => '同步中',
      PendingStatus.failed => '发送失败',
      PendingStatus.skipped => '已跳过',
    };
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 680),
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: scheme.primaryContainer.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: scheme.primary.withValues(alpha: 0.18)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pending.text.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: SelectableText(pending.text),
              ),
            if (pending.attachments.isNotEmpty)
              Text(
                pending.attachments.map((item) => item.name).join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
              ),
            const SizedBox(height: 7),
            Row(
              children: [
                if (status == PendingStatus.uploading)
                  const Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: SizedBox.square(
                      dimension: 13,
                      child: CircularProgressIndicator(strokeWidth: 1.5),
                    ),
                  ),
                Text(
                  error ?? label,
                  style: TextStyle(
                    color:
                        status == PendingStatus.failed ||
                            status == PendingStatus.skipped
                        ? scheme.error
                        : scheme.onPrimaryContainer,
                    fontSize: 12,
                  ),
                ),
                const Spacer(),
                if (status == PendingStatus.failed ||
                    status == PendingStatus.skipped)
                  TextButton(onPressed: onRetry, child: const Text('重试')),
                IconButton(
                  tooltip: '删除待发送内容',
                  onPressed: onRemove,
                  icon: const Icon(Icons.close_rounded, size: 19),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
