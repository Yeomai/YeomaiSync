import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

class ImagePreviewDialog extends StatefulWidget {
  const ImagePreviewDialog({super.key, required this.name, required this.load});

  final String name;
  final Future<Uint8List> Function() load;

  @override
  State<ImagePreviewDialog> createState() => _ImagePreviewDialogState();
}

class _ImagePreviewDialogState extends State<ImagePreviewDialog> {
  MemoryImage? _provider;
  late final Future<MemoryImage> _image;

  @override
  void initState() {
    super.initState();
    _image = widget.load().then((bytes) {
      final provider = MemoryImage(bytes);
      if (mounted) _provider = provider;
      return provider;
    });
  }

  @override
  void dispose() {
    final provider = _provider;
    if (provider != null) {
      PaintingBinding.instance.imageCache.evict(provider);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(
            child: FutureBuilder<MemoryImage>(
              future: _image,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(
                    child: CircularProgressIndicator(color: Colors.white),
                  );
                }
                if (snapshot.hasError || snapshot.data == null) {
                  return const Center(
                    child: Text(
                      '图片加载失败',
                      style: TextStyle(color: Colors.white),
                    ),
                  );
                }
                return InteractiveViewer(
                  minScale: 0.5,
                  maxScale: 4,
                  child: Center(
                    child: Image(
                      image: snapshot.data!,
                      fit: BoxFit.contain,
                      semanticLabel: widget.name,
                    ),
                  ),
                );
              },
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: IconButton(
                  tooltip: '关闭预览',
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black54,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
