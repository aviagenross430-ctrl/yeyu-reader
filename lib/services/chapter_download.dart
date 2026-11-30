import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/media_item.dart';
import 'chapter_cache_store.dart';
import 'chapter_text_formatter.dart';

/// Progress of one chapter batch, in the shape both surfaces render: the
/// reader's cache panel and the detail page's download action.
@immutable
class ChapterDownloadState {
  const ChapterDownloadState({
    this.running = false,
    this.completed = 0,
    this.total = 0,
    this.incompleteImages = 0,
    this.message,
  });

  final bool running;
  final int completed;
  final int total;

  /// Saved without fresh illustrations: one online view still refreshes them.
  final int incompleteImages;

  /// Final report, or the stop notice. Null before the first batch and while
  /// one is still running.
  final String? message;

  double get fraction => total == 0 ? 0 : completed / total;
}

/// One batch of chapters written through [cache].
///
/// Extracted from the cache sheet so the detail page can download a whole book
/// without it; both now run this loop instead of keeping two copies. The rules
/// the sheet established stay: text already on disk is reused, chapters whose
/// illustrations expired are refreshed, and each chapter reaches
/// [onContentAvailable] before its own disk write (a failed save still leaves
/// the downloaded chapter available to an open reader).
///
/// Note: 详情页「下载」直接下全本，批次与面板共用同一实现 — 见
/// .agents/notes/implemented/feature/2026-09-20-offline-whole-book-download.md
class ChapterDownload extends ValueNotifier<ChapterDownloadState> {
  ChapterDownload({
    required this.cache,
    required this.book,
    required this.loader,
    this.batchLoader,
    this.onContentAvailable,
  }) : super(const ChapterDownloadState());

  final ChapterCache cache;
  final CachedBook book;
  final Future<String> Function(Chapter chapter) loader;

  /// Fetches many chapters in one request, keyed by `itemId`.
  ///
  /// The `full` endpoint decrypts a whole book in about two seconds, so a
  /// 400-chapter download stops being 400 round trips. A chapter missing from
  /// the returned map (expired, locked, failed to decrypt) falls back to
  /// [loader] for that one chapter, which keeps per-chapter error reporting and
  /// the illustration refresh path intact.
  final Future<Map<String, String>> Function(List<String> itemIds)? batchLoader;

  /// Chapters per batch request. Well under the upstream's 3000-id cap: a
  /// failed batch is bisected on the retry path, and a smaller batch keeps one
  /// slow book from stalling the whole download.
  static const batchSize = 80;

  final void Function(Chapter chapter, String text)? onContentAvailable;

  int _job = 0;
  bool _disposed = false;

  /// Downloads up to [count] chapters starting at [startIndex]. Ignored while a
  /// batch runs, so a double tap cannot interleave two of them.
  ///
  /// [pin] marks the batch as the user's own download: those chapters are
  /// written outside the cache's automatic budget and are never evicted, so a
  /// whole-book batch is not truncated by [ChapterCache.chapterCapacity].
  Future<void> start({
    required int startIndex,
    required int count,
    bool pin = false,
  }) async {
    if (_disposed || value.running) return;
    final job = ++_job;
    final chapters = book.chapters
        .skip(startIndex.clamp(0, book.chapters.length))
        .take(count <= 0 ? 0 : count)
        .toList(growable: false);
    var completed = 0;
    var incompleteImages = 0;
    value = ChapterDownloadState(running: true, total: chapters.length);
    try {
      await cache.saveBook(book);
      // Chapters already in hand for the current batch, keyed by itemId. A
      // chapter that is cached or missing from here is still handled one at a
      // time below, so a partially-failed batch costs nothing but a retry.
      var prefetched = const <String, String>{};
      var prefetchFrom = -1;
      for (var i = 0; i < chapters.length; i++) {
        final chapter = chapters[i];
        if (!_alive(job)) return;
        // Earlier writes may evict a chapter that was cached when we started.
        final cached = await cache.read(
          bookId: book.id,
          chapterId: chapter.itemId,
        );
        if (!_alive(job)) return;
        var content = _readCachedChapter(cached, chapter.title);
        var shouldWrite = false;
        if (content == null || content.needsImageRefresh()) {
          final fetcher = batchLoader;
          if (fetcher != null &&
              !prefetched.containsKey(chapter.itemId) &&
              (prefetchFrom < 0 || i >= prefetchFrom + batchSize)) {
            prefetchFrom = i;
            prefetched = await _prefetch(fetcher, chapters, i);
            if (!_alive(job)) return;
          }
          final ready = prefetched[chapter.itemId];
          final text = ready ??
              await loader(chapter).timeout(const Duration(seconds: 30));
          if (!_alive(job)) return;
          final fetched = ChapterContent.isStructuredCache(text)
              ? ChapterContent.fromCacheText(text)
              : ChapterContent.fromPlainText(text, illustrationsChecked: false);
          if (fetched.withoutLeadingTitle(chapter.title).isEmpty) {
            throw StateError('챕터 본문이 비어 있습니다');
          }
          // A reader refresh may have completed while the batch was fetching.
          final latest = await cache.read(
            bookId: book.id,
            chapterId: chapter.itemId,
          );
          if (!_alive(job)) return;
          final previous = _readCachedChapter(latest, chapter.title);
          content = fetched.preferCompleteCache(previous);
          shouldWrite = !identical(content, previous);
        }
        final cachedText = content.toCacheText();
        // Publish before queuing the disk write so older reader requests can
        // no longer queue a stale write behind it.
        onContentAvailable?.call(chapter, cachedText);
        if (shouldWrite || pin) {
          await cache.write(
            bookId: book.id,
            chapterId: chapter.itemId,
            title: chapter.title,
            text: cachedText,
            pinned: pin,
          );
        }
        if (!_alive(job)) return;
        completed++;
        if (content.needsImageRefresh()) incompleteImages++;
        value = ChapterDownloadState(
          running: true,
          completed: completed,
          total: chapters.length,
          incompleteImages: incompleteImages,
        );
      }
      if (!_alive(job)) return;
      value = ChapterDownloadState(
        completed: completed,
        total: chapters.length,
        incompleteImages: incompleteImages,
        message: incompleteImages == 0
            ? '캐시가 완료되었습니다. 책장의 오프라인 캐시에서 계속 읽을 수 있습니다'
            : '$completed/${chapters.length} 챕터를 저장했으며 그중 $incompleteImages 챕터의 삽화는 업데이트되지 않았습니다. 인터넷에 연결한 후 다시 시도할 수 있습니다',
      );
    } catch (_) {
      if (_alive(job)) {
        value = ChapterDownloadState(
          completed: completed,
          total: chapters.length,
          message: '캐시가 완료되지 않았으며 $completed/${chapters.length} 챕터를 저장했습니다. 네트워크를 확인한 후 다시 시도할 수 있습니다',
        );
      }
    }
  }

  /// Stops the running batch. Chapters already written stay on disk.
  void cancel() {
    ++_job;
    final state = value;
    value = ChapterDownloadState(
      completed: state.completed,
      total: state.total,
      incompleteImages: state.incompleteImages,
      message: '캐시를 중단했으며 저장된 챕터는 유지됩니다',
    );
  }

  @override
  void dispose() {
    _disposed = true;
    ++_job;
    super.dispose();
  }

  bool _alive(int job) => !_disposed && job == _job;

  /// One batch request, with a bisecting retry.
  ///
  /// A batch fails as a whole when a single item in it is gone upstream (the
  /// endpoint answers with an error rather than a partial payload), so the
  /// retry halves the range instead of dropping all eighty chapters. A single
  /// id that still fails returns empty and leaves that chapter to [loader].
  Future<Map<String, String>> _prefetch(
    Future<Map<String, String>> Function(List<String> itemIds) fetcher,
    List<Chapter> chapters,
    int from,
  ) async {
    final slice = chapters.skip(from).take(batchSize).toList(growable: false);
    return _fetchBisect(fetcher, [for (final chapter in slice) chapter.itemId]);
  }

  Future<Map<String, String>> _fetchBisect(
    Future<Map<String, String>> Function(List<String> itemIds) fetcher,
    List<String> ids,
  ) async {
    if (ids.isEmpty) return const {};
    try {
      return await fetcher(ids).timeout(const Duration(seconds: 90));
    } catch (_) {
      if (ids.length <= 1) return const {};
      final mid = ids.length ~/ 2;
      final left = await _fetchBisect(fetcher, ids.sublist(0, mid));
      final right = await _fetchBisect(fetcher, ids.sublist(mid));
      return {...left, ...right};
    }
  }
}

/// The whole-book batch a detail page started.
///
/// The batch outlives the page that asked for it: leaving the detail page must
/// not silently kill a download the user started with one tap. A page that
/// comes back attaches to the same batch instead of starting a second one, so
/// at most one whole-book batch is ever in flight. A finished batch is kept
/// until a page reports it or the next batch replaces it, which is what lets a
/// page that was rebuilt mid-download still show the result.
class WholeBookDownload {
  WholeBookDownload._();

  static ChapterDownload? _active;

  /// The batch in flight, or the one that finished most recently.
  static ChapterDownload? get active => _active;

  static ChapterDownload start({
    required ChapterCache cache,
    required CachedBook book,
    required Future<String> Function(Chapter chapter) loader,
    Future<Map<String, String>> Function(List<String> itemIds)? batchLoader,
    required int startIndex,
    required int count,
  }) {
    // Only one whole-book batch at a time. The previous one is cancelled, not
    // disposed: a page still listening to it (the stack keeps the book the user
    // just left) has to be told the batch ended, or it would sit on a progress
    // readout that no longer moves. Cancelling reports it through the usual
    // terminal state, and the chapters it already wrote stay on disk.
    _active?.cancel();
    final download = ChapterDownload(
      cache: cache,
      book: book,
      loader: loader,
      batchLoader: batchLoader,
    );
    _active = download;
    // The batch is fire-and-forget: its page (or the next one) reads progress
    // from the notifier instead of awaiting the future.
    // Pinned: a whole-book download is the user's own copy of the book, so the
    // cache's LRU budget must not truncate it or evict it later.
    unawaited(download.start(startIndex: startIndex, count: count, pin: true));
    return download;
  }

  /// Drops [download] once it is finished so its catalogue can be collected.
  /// A running batch is kept — the user may still come back to it.
  ///
  /// The finished batch is released, never disposed: pages call this from the
  /// notifier's own listener, and disposing a notifier while it is dispatching
  /// is an error. Nothing is left listening to a finished batch anyway.
  static void release(ChapterDownload download) {
    if (identical(_active, download) && !download.value.running) {
      _active = null;
    }
  }
}

ChapterContent? _readCachedChapter(String? text, String title) {
  if (text == null) return null;
  try {
    final content = ChapterContent.fromCacheText(text);
    return content.withoutLeadingTitle(title).isEmpty ? null : content;
  } on FormatException {
    return null;
  }
}
