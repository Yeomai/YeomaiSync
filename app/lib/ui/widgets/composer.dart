import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart' as drag;
import 'package:super_clipboard/super_clipboard.dart' show DataReader;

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
    required this.onPaste,
    required this.onDropFiles,
    required this.onDropText,
    required this.onDropError,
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
  final Future<void> Function() onPaste;
  final ValueChanged<List<PickedFile>> onDropFiles;
  final ValueChanged<String> onDropText;
  final ValueChanged<String> onDropError;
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
        onDropText: onDropText,
        onDropError: onDropError,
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
              child: Shortcuts(
                shortcuts: const <ShortcutActivator, Intent>{
                  SingleActivator(LogicalKeyboardKey.keyV, control: true):
                      _ClipboardPasteIntent(),
                  SingleActivator(LogicalKeyboardKey.keyV, meta: true):
                      _ClipboardPasteIntent(),
                },
                child: Actions(
                  actions: <Type, Action<Intent>>{
                    _ClipboardPasteIntent:
                        CallbackAction<_ClipboardPasteIntent>(
                          onInvoke: (_) {
                            unawaited(onPaste());
                            return null;
                          },
                        ),
                    PasteTextIntent: CallbackAction<PasteTextIntent>(
                      onInvoke: (_) {
                        unawaited(onPaste());
                        return null;
                      },
                    ),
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
    required this.onDropText,
    required this.onDropError,
    required this.builder,
  });

  final bool enabled;
  final ValueChanged<List<PickedFile>> onDropFiles;
  final ValueChanged<String> onDropText;
  final ValueChanged<String> onDropError;
  final Widget Function(bool dragging) builder;

  @override
  State<_DesktopDropEditor> createState() => _DesktopDropEditorState();
}

class _DesktopDropEditorState extends State<_DesktopDropEditor> {
  static const _maxDroppedFileBytes = 50 * 1024 * 1024;

  bool _dragging = false;

  void _setDragging(bool value) {
    if (_dragging == value) return;
    setState(() => _dragging = value);
  }

  @override
  Widget build(BuildContext context) {
    return drag.DropRegion(
      formats: drag.Formats.standardFormats,
      hitTestBehavior: HitTestBehavior.opaque,
      onDropOver: (event) {
        return event.session.allowedOperations.contains(drag.DropOperation.copy)
            ? drag.DropOperation.copy
            : drag.DropOperation.none;
      },
      onDropEnter: (_) => _setDragging(true),
      onDropLeave: (_) => _setDragging(false),
      onDropEnded: (_) => _setDragging(false),
      onPerformDrop: (event) async {
        _setDragging(false);
        final files = <PickedFile>[];
        final text = <String>[];
        var failed = false;
        for (final item in event.session.items) {
          final reader = item.dataReader;
          if (reader == null) continue;
          final fileCandidate = _canReadFile(reader);
          if (fileCandidate) {
            try {
              final file = await _readDroppedFile(reader);
              if (file != null) files.add(file);
            } catch (error, stackTrace) {
              failed = true;
              debugPrint('Failed to read dropped file: $error\n$stackTrace');
            }
          } else if (reader.canProvide(drag.Formats.plainText)) {
            try {
              final value = await _readDroppedText(reader);
              if (value != null && value.isNotEmpty) text.add(value);
            } catch (error, stackTrace) {
              failed = true;
              debugPrint('Failed to read dropped text: $error\n$stackTrace');
            }
          }
        }
        if (failed) {
          widget.onDropError('无法读取部分拖入内容');
        }
        if (files.isNotEmpty) {
          debugPrint('Desktop file drop: ${files.length} file(s)');
          widget.onDropFiles(files);
        }
        if (text.isNotEmpty) {
          debugPrint('Desktop text drop: ${text.length} item(s)');
          widget.onDropText(text.join('\n'));
        }
      },
      child: widget.builder(_dragging),
    );
  }

  bool _canReadFile(DataReader reader) {
    if (reader.canProvide(drag.Formats.fileUri)) return true;
    return drag.Formats.standardFormats.whereType<drag.FileFormat>().any(
      reader.canProvide,
    );
  }

  Future<PickedFile?> _readDroppedFile(DataReader reader) async {
    final completer = Completer<PickedFile?>();
    final progress = reader.getFile(null, (file) async {
      try {
        final declaredSize = file.fileSize;
        if (declaredSize != null && declaredSize > _maxDroppedFileBytes) {
          widget.onDropError('拖入文件不能超过 50 MB');
          completer.complete(null);
          return;
        }
        final bytes = BytesBuilder(copy: false);
        var total = 0;
        await for (final chunk in file.getStream()) {
          total += chunk.length;
          if (total > _maxDroppedFileBytes) {
            file.close();
            widget.onDropError('拖入文件不能超过 50 MB');
            completer.complete(null);
            return;
          }
          bytes.add(chunk);
        }
        final data = bytes.takeBytes();
        if (data.isEmpty) {
          completer.complete(null);
          return;
        }
        final fileName = file.fileName;
          final suggestedName = await reader.getSuggestedName();
        final name = fileName?.trim().isNotEmpty == true
            ? fileName!.trim()
            : suggestedName?.trim().isNotEmpty == true
            ? suggestedName!.trim()
            : '拖入文件';
        completer.complete(
          PickedFile(name: name, size: data.length, bytes: data),
        );
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    }, onError: completer.completeError);
    if (progress == null) return null;
    return completer.future;
  }

  Future<String?> _readDroppedText(DataReader reader) {
    final completer = Completer<String?>();
    final progress = reader.getValue<String>(
      drag.Formats.plainText,
      (value) => completer.complete(value),
      onError: completer.completeError,
    );
    if (progress == null) return Future.value(null);
    return completer.future;
  }
}

class _ClipboardPasteIntent extends Intent {
  const _ClipboardPasteIntent();
}
