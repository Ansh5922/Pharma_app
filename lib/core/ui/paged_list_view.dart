import 'package:material_ui/material_ui.dart';

import '../log/app_log.dart';

/// Infinite list that loads [pageSize] rows at a time (DB offset paging),
/// so lists stay smooth with thousands of rows. Change [reloadKey] or call
/// [PagedListViewState.reload] to start again.
class PagedListView<T> extends StatefulWidget {
  const PagedListView({
    super.key,
    required this.fetch,
    required this.itemBuilder,
    this.pageSize = 40,
    this.empty,
    this.reloadKey,
    this.padding,
    this.separator = true,
  });

  final Future<List<T>> Function(int offset, int limit) fetch;
  final Widget Function(BuildContext context, T item) itemBuilder;
  final int pageSize;
  final Widget? empty;
  final Object? reloadKey;
  final EdgeInsets? padding;
  final bool separator;

  @override
  State<PagedListView<T>> createState() => PagedListViewState<T>();
}

class PagedListViewState<T> extends State<PagedListView<T>> {
  final _items = <T>[];
  bool _loading = false;
  bool _done = false;
  Object? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _loadMore();
  }

  @override
  void didUpdateWidget(covariant PagedListView<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadKey != widget.reloadKey) reload();
  }

  Future<void> reload() async {
    setState(() {
      _generation++;
      _items.clear();
      _done = false;
      _error = null;
      _loading = false;
    });
    await _loadMore();
  }

  Future<void> _loadMore() async {
    if (_loading || _done) return;
    final gen = _generation;
    setState(() => _loading = true);
    try {
      final page = await widget.fetch(_items.length, widget.pageSize);
      if (!mounted || gen != _generation) return;
      setState(() {
        _items.addAll(page);
        _done = page.length < widget.pageSize;
        _loading = false;
      });
    } catch (e, st) {
      AppLog.error('List page failed', e, st);
      if (!mounted || gen != _generation) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_items.isEmpty && _loading) return const Center(child: CircularProgressIndicator());
    if (_items.isEmpty && _error != null) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Could not load this list.'),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: reload, child: const Text('Try again')),
        ]),
      );
    }
    if (_items.isEmpty && _done) {
      return RefreshIndicator(
        onRefresh: reload,
        child: ListView(children: [
          Padding(
            padding: const EdgeInsets.all(32),
            child: Center(child: widget.empty ?? const Text('Nothing here yet.')),
          ),
        ]),
      );
    }
    return RefreshIndicator(
      onRefresh: reload,
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          if (n.metrics.pixels > n.metrics.maxScrollExtent - 600) _loadMore();
          return false;
        },
        child: ListView.separated(
          padding: widget.padding,
          itemCount: _items.length + (_done ? 0 : 1),
          separatorBuilder: (_, _) => widget.separator ? const Divider(height: 1) : const SizedBox.shrink(),
          itemBuilder: (ctx, i) {
            if (i >= _items.length) {
              if (_error != null) {
                return TextButton(onPressed: _loadMore, child: const Text('Load more'));
              }
              WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
              return const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))),
              );
            }
            return widget.itemBuilder(ctx, _items[i]);
          },
        ),
      ),
    );
  }
}
