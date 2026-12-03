import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/api_client.dart';
import '../../model/message.dart';
import '../../sync/sync_controller.dart';
import 'message_card.dart';

class SearchDialog extends ConsumerStatefulWidget {
  const SearchDialog({super.key});

  @override
  ConsumerState<SearchDialog> createState() => _SearchDialogState();
}

class _SearchDialogState extends ConsumerState<SearchDialog> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;
  List<Message> _results = const [];
  bool _loading = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  String? _error;
  String _query = '';
  int _requestId = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scroll.hasClients &&
        _scroll.position.pixels >= _scroll.position.maxScrollExtent - 160) {
      unawaited(_loadMore());
    }
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    final query = value.trim();
    if (query.isEmpty) {
      _requestId++;
      setState(() {
        _query = '';
        _results = const [];
        _loading = false;
        _hasMore = false;
        _error = null;
      });
      return;
    }
    setState(() {});
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(query));
  }

  Future<void> _search(String query) async {
    final requestId = ++_requestId;
    setState(() {
      _query = query;
      _loading = true;
      _loadingMore = false;
      _error = null;
    });
    try {
      final page = await ref
          .read(syncControllerProvider.notifier)
          .searchMessages(query);
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _results = page.items;
        _hasMore = page.hasMore;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _results = const [];
        _hasMore = false;
        _loading = false;
        _error = _messageFor(error);
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore || _results.isEmpty) return;
    final requestId = _requestId;
    setState(() => _loadingMore = true);
    try {
      final page = await ref
          .read(syncControllerProvider.notifier)
          .searchMessages(_query, before: _results.first.seq);
      if (!mounted || requestId != _requestId) return;
      final existing = {for (final item in _results) item.id};
      setState(() {
        _results = [
          ...page.items.where((item) => !existing.contains(item.id)),
          ..._results,
        ];
        _hasMore = page.hasMore;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() => _loadingMore = false);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(_messageFor(error), textAlign: TextAlign.center),
          ),
        );
    }
  }

  Future<void> _delete(Message message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这条记录？'),
        content: const Text('记录会从所有设备移除，附件原文件也会从服务器删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!(confirmed ?? false)) return;
    await ref.read(syncControllerProvider.notifier).deleteMessage(message.id);
    if (!mounted) return;
    setState(() {
      _results = _results
          .where((item) => item.id != message.id)
          .toList(growable: false);
    });
  }

  String _messageFor(Object error) =>
      error is ApiException ? error.message : '搜索失败，请稍后重试';

  Future<void> _favoriteMessage(Message message) async {
    final error = await ref
        .read(syncControllerProvider.notifier)
        .favoriteMessage(message.id);
    if (mounted && error != null) _showError(error);
  }

  Future<void> _unfavoriteMessage(Message message) async {
    final error = await ref
        .read(syncControllerProvider.notifier)
        .removeMessageFavorite(message.id);
    if (mounted && error != null) _showError(error);
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message, textAlign: TextAlign.center)),
      );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(syncControllerProvider);
    final scheme = Theme.of(context).colorScheme;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.82;
    final hasQuery = _query.isNotEmpty;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 760, maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '搜索历史',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _controller,
                autofocus: true,
                maxLength: 100,
                textInputAction: TextInputAction.search,
                onChanged: _onChanged,
                onSubmitted: (value) {
                  _debounce?.cancel();
                  final query = value.trim();
                  if (query.isNotEmpty) unawaited(_search(query));
                },
                decoration: InputDecoration(
                  hintText: '搜索消息文字或附件名',
                  counterText: '',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _controller.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空',
                          onPressed: () {
                            _controller.clear();
                            _onChanged('');
                          },
                          icon: const Icon(Icons.clear_rounded),
                        ),
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : !hasQuery
                    ? _SearchHint(
                        icon: Icons.manage_search_rounded,
                        title: '查找全部历史',
                        detail: '支持消息文字和附件文件名',
                      )
                    : _error != null
                    ? _SearchHint(
                        icon: Icons.error_outline_rounded,
                        title: '搜索失败',
                        detail: _error!,
                      )
                    : _results.isEmpty
                    ? const _SearchHint(
                        icon: Icons.search_off_rounded,
                        title: '没有匹配结果',
                        detail: '换一个关键词试试',
                      )
                    : ListView.builder(
                        controller: _scroll,
                        itemCount: _results.length + (_hasMore ? 1 : 0),
                        itemBuilder: (context, index) {
                          if (index == _results.length) {
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: _loadingMore
                                    ? const SizedBox.square(
                                        dimension: 22,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : TextButton(
                                        onPressed: _loadMore,
                                        child: const Text('加载更多结果'),
                                      ),
                              ),
                            );
                          }
                          final message = _results[_results.length - index - 1];
                          return MessageCard(
                            key: ValueKey('search-${message.id}'),
                            message: message,
                            onOpenAttachment: (attachment) => ref
                                .read(syncControllerProvider.notifier)
                                .openAttachment(attachment),
                            onPreviewImage: (attachment) => ref
                                .read(syncControllerProvider.notifier)
                                .previewImage(attachment),
                            onDelete: () => _delete(message),
                            imageUrl: ref
                                .read(syncControllerProvider.notifier)
                                .fileUrl,
                            imageHeaders: ref
                                .read(syncControllerProvider.notifier)
                                .mediaHeaders,
                            downloadProgressFor: (id) =>
                                state.downloadProgress[id],
                            isDownloaded: (id) =>
                                state.downloadedAttachments.contains(id),
                            isFavorite: state.isMessageFavorite(message.id),
                            onFavorite: () => _favoriteMessage(message),
                            onUnfavorite: () =>
                                unawaited(_unfavoriteMessage(message)),
                          );
                        },
                      ),
              ),
              if (hasQuery && !_loading && _error == null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '共找到 ${_results.length}${_hasMore ? '+' : ''} 条结果',
                      style: TextStyle(
                        color: scheme.onSurfaceVariant,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchHint extends StatelessWidget {
  const _SearchHint({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 46, color: scheme.outline),
            const SizedBox(height: 10),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}
