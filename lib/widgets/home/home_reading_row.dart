import 'package:flutter/material.dart';

import '../../models/media_item.dart';
import '../../services/library_store.dart';
import '../../services/media_history_store.dart';
import '../../theme/md3.dart';
import 'home_archive.dart';
import 'home_design.dart';

// 「继续阅读」——推荐页顶上的一张档案条，不是卡片。
//
// 用户 2026-10-30 拍板首屏密度优先、主视觉大图整个去掉；2026-11 重做时
// 这条保留，只是换成档案版式：等宽编号行 + 书名 + 2dp 进度线 + 百分比。

/// 阅读史里的「在读」一本书，这一条要用的文案在这里一次算好。
class ReadingNow {
  final MediaItem item;

  /// 「继续阅读」/「继续收听」。
  final String verb;

  /// 「读到 第32章」/「已读 78%」/「上次阅读」。
  final String detail;

  final double progress;

  const ReadingNow({
    required this.item,
    required this.verb,
    required this.detail,
    required this.progress,
  });

  factory ReadingNow.fromHistory(Map<String, dynamic> entry) {
    final audio = entry['kind']?.toString() == 'audio';
    final value = ((entry['progress'] as num?)?.toDouble() ?? 0.0).clamp(
      0.0,
      1.0,
    );
    final chapter =
        (entry['lastChapterTitle'] ?? entry['chapterTitle'])?.toString() ?? '';
    final String detail;
    if (chapter.isNotEmpty) {
      detail = '${audio ? '듣던 곳' : '읽던 곳'} $chapter';
    } else if (value > 0) {
      detail = '${audio ? '들음' : '읽음'} ${(value * 100).toInt()}%';
    } else {
      detail = audio ? '마지막으로 들음' : '마지막으로 읽음';
    }
    return ReadingNow(
      item: MediaItem(
        id: historyContentId(entry),
        title: entry['title']?.toString() ?? '알 수 없는 작품',
        cover: entry['cover']?.toString() ?? '',
        author: entry['author']?.toString() ?? '',
        badge: '',
        ep: entry['ep']?.toString() ?? '',
        kind: entry['kind']?.toString() ?? 'book',
        seriesId: entry['seriesId']?.toString(),
        episodeId: entry['episodeId']?.toString(),
      ),
      verb: audio ? '이어서 듣기' : '이어서 읽기',
      detail: detail,
      progress: value,
    );
  }
}

/// The most recent book (or audiobook) in history. 推荐页以书为主，最近看过
/// 的短剧不会顶掉这一条——直接跳过，取下一本书。
Map<String, dynamic>? latestHistoryBook() {
  final store = LibraryStore.instance;
  if (!store.isInitialized) return null;
  for (final entry in store.historySnapshot()) {
    final kind = entry['kind']?.toString() ?? 'book';
    if (kind == 'book' || kind == 'audio') return entry;
  }
  return null;
}

/// The book to put on the continue row, or null when there is none.
ReadingNow? latestReadingNow() {
  final entry = latestHistoryBook();
  return entry == null ? null : ReadingNow.fromHistory(entry);
}

/// 一张档案条：编号行（`CONTINUE / 读到 第32章`）、书名 + 作者、进度线、
/// 右端百分比与关闭。
///
/// 右端的关闭只关掉「这一本」：点它不再显示这一条，换书后重新出现。
class HomeContinueRow extends StatelessWidget {
  final ReadingNow now;
  final VoidCallback onOpen;
  final VoidCallback onDismiss;

  const HomeContinueRow({
    super.key,
    required this.now,
    required this.onOpen,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final percent = (now.progress * 100).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: Md3Shape.extraSmallRadius,
        ),
        child: Row(
          children: [
            Expanded(
              child: HomePressable(
                onTap: onOpen,
                borderRadius: Md3Shape.extraSmallRadius,
                semanticLabel: '${now.verb} ${now.item.title}',
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 11, 8, 11),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      HomeCode('CONTINUE / ${now.detail}'),
                      const SizedBox(height: 5),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Flexible(
                            child: Text(
                              now.item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleSmall?.copyWith(
                                color: palette.ink,
                              ),
                            ),
                          ),
                          if (now.item.author.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                now.item.author,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                  color: palette.muted,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 9),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(Md3Shape.full),
                        child: LinearProgressIndicator(
                          value: now.progress,
                          minHeight: 4,
                          backgroundColor: Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest,
                          valueColor: AlwaysStoppedAnimation(
                            Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (percent > 0)
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: Text(
                  '$percent%',
                  style: homeCodeStyle(palette, size: 12, color: palette.ink)
                      .copyWith(
                        letterSpacing: 0,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                ),
              ),
            // 32dp 命中区：图标只有 15dp，但点在图标周围也算。
            HomePressable(
              onTap: onDismiss,
              child: SizedBox(
                width: 34,
                height: 44,
                child: Icon(
                  Icons.close,
                  size: 15,
                  color: palette.muted,
                  semanticLabel: '이어 읽기 숨기기',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
