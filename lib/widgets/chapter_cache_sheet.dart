import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/media_item.dart';
import '../services/chapter_cache_store.dart';
import '../services/chapter_download.dart';
import '../services/reader_preferences.dart';
import 'home/home_sheet.dart';
import 'reader/settings/reader_settings_widgets.dart';

/// 章节缓存面板的外壳：听书页用通用 HomeSheetFrame，阅读器用阅读设置面板
/// 那套 ReaderSettingsSheetFrame（配色跟随阅读背景 preset）。
enum ChapterCacheShell { home, reader }

/// Range picker for the reader, where picking a batch size still makes sense.
/// The detail page downloads the whole book without a sheet.
class ChapterCacheSheet extends StatefulWidget {
  final CachedBook book;
  final int currentIndex;
  final bool includeCurrentChapter;
  final ChapterCache cache;
  final Future<String> Function(Chapter) loader;
  final void Function(Chapter chapter, String text)? onContentAvailable;

  /// 听书页传入的「离线音频」区块。
  ///
  /// 文本缓存与音频缓存是两件事（见 issue #81），所以由调用方组装；阅读器和
  /// 详情页不传这个参数时，面板保持原来的纯文本缓存形态。
  final Widget? extraSection;

  /// 外壳样式；默认听书页的 HomeSheetFrame。
  final ChapterCacheShell shell;

  /// [ChapterCacheShell.reader] 时使用的阅读配色。
  final ReaderThemePreset readerPreset;

  const ChapterCacheSheet({
    super.key,
    required this.book,
    required this.currentIndex,
    this.includeCurrentChapter = false,
    required this.cache,
    required this.loader,
    this.extraSection,
    this.onContentAvailable,
    this.shell = ChapterCacheShell.home,
    this.readerPreset = ReaderThemePreset.light,
  });

  @override
  State<ChapterCacheSheet> createState() => _ChapterCacheSheetState();
}

class _ChapterCacheSheetState extends State<ChapterCacheSheet> {
  Set<String> _cached = {};
  String? _cacheError;
  late final ChapterDownload _batch;

  /// Stepped batch sizes offered next to the whole-book action.
  // Note: 面板只留给阅读器，详情页点「下载」直接下整本 — 见
  // .agents/notes/implemented/feature/2026-09-20-offline-whole-book-download.md
  static const _presetCounts = [20, 50, 100];

  // Detail pages have not loaded the current chapter's body yet. The reader
  // already has it and keeps its existing "following chapters" behavior.
  // Note: .agents/notes/implemented/bug-fix/2026-09-17-persistent-data-and-web-cancellation.md
  int get _startIndex =>
      (widget.currentIndex + (widget.includeCurrentChapter ? 0 : 1)).clamp(
        0,
        widget.book.chapters.length,
      );

  @override
  void initState() {
    super.initState();
    _batch = ChapterDownload(
      cache: widget.cache,
      book: widget.book,
      loader: widget.loader,
      onContentAvailable: widget.onContentAvailable,
    )..addListener(_onBatchChanged);
    _refresh();
  }

  @override
  void dispose() {
    // Closing the panel stops the batch it started; saved chapters stay.
    _batch.dispose();
    super.dispose();
  }

  void _onBatchChanged() {
    if (!mounted) return;
    if (!_batch.value.running) {
      _cacheError = null;
      _refresh();
    }
    setState(() {});
  }

  Future<void> _refresh() async {
    try {
      final cached = await widget.cache.cachedChapterIds(widget.book.id);
      if (mounted) setState(() => _cached = cached);
    } catch (_) {
      if (mounted) setState(() => _cacheError = '캐시를 읽을 수 없습니다. 다시 시도하세요');
    }
  }

  void _cancel() {
    _batch.cancel();
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final state = _batch.value;
    final remaining = widget.book.chapters.length - _startIndex;
    final validIds = widget.book.chapters
        .map((chapter) => chapter.itemId)
        .toSet();
    final cachedCount = _cached.intersection(validIds).length;
    final children = _content(
      context,
      state: state,
      remaining: remaining,
      cachedCount: cachedCount,
    );
    switch (widget.shell) {
      case ChapterCacheShell.home:
        return HomeSheetFrame(title: '챕터 캐시', children: children);
      case ChapterCacheShell.reader:
        return ReaderSettingsSheetFrame(
          preset: widget.readerPreset,
          title: '챕터 캐시',
          closeTooltip: '끄기',
          scrollKey: const ValueKey('chapter-cache-scroll'),
          children: children,
        );
    }
  }

  List<Widget> _content(
    BuildContext context, {
    required ChapterDownloadState state,
    required int remaining,
    required int cachedCount,
  }) {
    final running = state.running;
    final message = state.message ?? _cacheError;
    final capacity = widget.cache.chapterCapacity;
    // Offered once the presets leave a gap: the whole-book action downloads
    // everything left and pins it, so the cache's automatic budget can neither
    // truncate nor evict a download the user asked for.
    final offersWholeBook = remaining > _presetCounts.last;
    final choices = <int>{
      for (final count in _presetCounts)
        if (remaining > 0) remaining < count ? remaining : count,
    };
    return [
      Text(widget.book.title),
      const SizedBox(height: 6),
      Text('$cachedCount / ${widget.book.chapters.length} 챕터 캐시됨'),
      const SizedBox(height: 16),
      Text(
        widget.includeCurrentChapter
            ? '현재 챕터부터 캐시하며 이미 있는 캐시는 자동으로 재사용합니다. 삽화는 처음 볼 때 인터넷이 필요하며 표시된 후 자동으로 캐시됩니다.'
            : '읽은 챕터는 자동으로 저장되며 이후 챕터를 미리 캐시할 수도 있습니다. 삽화는 처음 볼 때 인터넷이 필요하며 표시된 후 자동으로 캐시됩니다.',
      ),
      const SizedBox(height: 16),
      if (remaining == 0)
        const Text('현재 마지막 챕터입니다')
      else ...[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final count in choices)
              OutlinedButton(
                onPressed: running
                    ? null
                    : () => unawaited(
                        _batch.start(startIndex: _startIndex, count: count),
                      ),
                child: Text(
                  widget.includeCurrentChapter ? '$count 챕터 캐시' : '이후 $count 챕터 캐시',
                ),
              ),
            // The presets already cover a short remainder, so the whole-book
            // action only appears where they leave a gap.
            if (offersWholeBook)
              FilledButton(
                key: const Key('chapter_cache_all'),
                onPressed: running
                    ? null
                    : () => unawaited(
                        _batch.start(
                          startIndex: _startIndex,
                          count: remaining,
                          pin: true,
                        ),
                      ),
                child: Text('남은 $remaining 챕터 모두 다운로드'),
              ),
          ],
        ),
      ],
      if (running) ...[
        const SizedBox(height: 16),
        LinearProgressIndicator(value: state.fraction),
        const SizedBox(height: 8),
        Text('캐시 중 ${state.completed} / ${state.total} 챕터'),
        TextButton.icon(
          onPressed: _cancel,
          icon: const Icon(LucideIcons.circle_stop),
          label: const Text('캐시 중지'),
        ),
      ],
      if (message != null) ...[const SizedBox(height: 12), Text(message)],
      const SizedBox(height: 12),
      Text(
        '이 패널을 닫으면 다운로드가 중지됩니다. "전체 다운로드"한 챕터는 계속 유지되며, 자동 캐시된 챕터는 최대 '
        '$capacity 챕터 또는 80 MB까지 유지되고 초과하면 오래 읽지 않은 것부터 정리됩니다.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      if (widget.extraSection != null) widget.extraSection!,
    ];
  }
}
