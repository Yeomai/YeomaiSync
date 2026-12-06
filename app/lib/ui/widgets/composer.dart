import 'package:desktop_drop/desktop_drop.dart' as desktop_drop;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../model/picked_file.dart';
import '../ui_helpers.dart';

class MessageComposer extends StatelessWidget {
  const MessageComposer({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.files,
    required this.picking,
    required this.sending,
    required this.online,
    required this.onPickFiles,
    required this.onDropFiles,
    required this.onRemoveFile,
    required this.onSend,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final List<PickedFile> files;
  final bool picking;
  final bool sending;
  final bool online;
  final VoidCallback onPickFiles;
  final ValueChanged<List<String>> onDropFiles;
  final ValueChanged<PickedFile> onRemoveFile;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    late final Widget editor;
    if (!kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux)) {
      editor = _DesktopDropEditor(
        enabled: !sending,
        onDropFiles: onDropFiles,
        builder: (dragging) => _buildEditor(context, scheme, dragging),
      );
    } else {
      editor = _buildEditor(context, scheme, false);
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (files.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: files
                    .map(
                      (file) => InputChip(
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 190),
                          child: Text(
                            file.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        avatar: Icon(attachmentIcon(file.name), size: 18),
                        onDeleted: () => onRemoveFile(file),
                      ),
                    )
                    .toList(),
              ),
            ),
          editor,
          const SizedBox(height: 7),
          Text(
            online ? '支持任意类型文件，最多 4 个，单文件 50 MB' : '当前离线，发送内容会保存在本机并自动重试',
            textAlign: TextAlign.center,
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildEditor(BuildContext context, ColorScheme scheme, bool dragging) {
    void insertNewline() {
      final value = controller.value;
      final selection = value.selection;
      if (!selection.isValid) {
        controller.text = '${controller.text}\n';
        return;
      }
      final text = value.text.replaceRange(
        selection.start,
        selection.end,
        '\n',
      );
      controller.value = value.copyWith(
        text: text,
        selection: TextSelection.collapsed(offset: selection.start + 1),
        composing: TextRange.empty,
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: dragging
            ? Color.alphaBlend(
                scheme.primary.withValues(alpha: 0.08),
                scheme.surface,
              )
            : scheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: dragging ? scheme.primary : scheme.outlineVariant,
          width: dragging ? 2 : 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A000000),
            blurRadius: 18,
            offset: Offset(0, 5),
          ),
        ],
      ),
      padding: const EdgeInsets.all(6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          IconButton(
            tooltip: '选择文件',
            onPressed: picking || sending ? null : onPickFiles,
            icon: picking
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.attach_file_rounded),
          ),
          Expanded(
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.enter): onSend,
                const SingleActivator(LogicalKeyboardKey.numpadEnter): onSend,
                const SingleActivator(LogicalKeyboardKey.enter, shift: true):
                    insertNewline,
                const SingleActivator(
                  LogicalKeyboardKey.numpadEnter,
                  shift: true,
                ): insertNewline,
              },
              child: TextField(
                controller: controller,
                focusNode: focusNode,
                enabled: !sending,
                minLines: 1,
                maxLines: 6,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(
                  hintText: dragging ? '松开以添加文件' : '输入文字，或粘贴文件 / 图片',
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton.filled(
            tooltip: online ? '发送' : '离线发送，联网后自动同步',
            onPressed: sending ? null : onSend,
            icon: sending
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.arrow_upward_rounded),
          ),
        ],
      ),
    );
  }
}

class _DesktopDropEditor extends StatefulWidget {
  const _DesktopDropEditor({
    required this.enabled,
    required this.onDropFiles,
    required this.builder,
  });

  final bool enabled;
  final ValueChanged<List<String>> onDropFiles;
  final Widget Function(bool dragging) builder;

  @override
  State<_DesktopDropEditor> createState() => _DesktopDropEditorState();
}

class _DesktopDropEditorState extends State<_DesktopDropEditor> {
  bool _dragging = false;

  void _setDragging(bool value) {
    if (_dragging == value) return;
    setState(() => _dragging = value);
  }

  @override
  Widget build(BuildContext context) {
    return desktop_drop.DropTarget(
      enable: widget.enabled,
      onDragEntered: (_) => _setDragging(true),
      onDragExited: (_) => _setDragging(false),
      onDragDone: (details) {
        _setDragging(false);
        final paths = details.files
            .whereType<desktop_drop.DropItemFile>()
            .map((item) => item.path)
            .where((path) => path.isNotEmpty)
            .toList(growable: false);
        if (paths.isEmpty) return;
        debugPrint('Desktop file drop: ${paths.length} file(s)');
        widget.onDropFiles(paths);
      },
      child: widget.builder(_dragging),
    );
  }
}
