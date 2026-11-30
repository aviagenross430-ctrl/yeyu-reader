import 'package:flutter/material.dart';

import '../../services/chapter_cache_store.dart' show formatCacheBytes;
import '../../services/drama_download_store.dart';
import '../../services/drama_downloader.dart';
import '../../theme/md3.dart';
import '../home/home_design.dart';
import '../settings/settings_widgets.dart';

/// 下载状态的中文标签（管理页与任务行共用）。
String dramaTaskLabel(DramaDownloadStatus status) => switch (status) {
  DramaDownloadStatus.waiting => '대기 중',
  DramaDownloadStatus.downloading => '다운로드 중',
  DramaDownloadStatus.paused => '일시정지됨',
  DramaDownloadStatus.completed => '완료됨',
  DramaDownloadStatus.failed => '실패',
};

Color _deleteColor(HomePalette palette) =>
    palette.eink ? Colors.black : palette.scheme.error;

Widget _rowDivider(HomePalette palette) => Divider(
  height: 1,
  thickness: 1,
  indent: Md3Dimens.compactMargin,
  endIndent: Md3Dimens.compactMargin,
  color: palette.line,
);

/// 任务行尾：进行中给文字状态，失败给红色「失败」+ 重试，暂停给继续。
class TaskTrailing extends StatelessWidget {
  const TaskTrailing({super.key, required this.task, required this.onRetry});

  final DramaDownloadTask task;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return switch (task.status) {
      DramaDownloadStatus.completed => const SizedBox.shrink(),
      DramaDownloadStatus.failed => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('실패', style: TextStyle(color: _deleteColor(palette))),
          IconButton(
            tooltip: '재시도',
            onPressed: onRetry,
            icon: Icon(Icons.refresh, size: 20, color: palette.ink),
          ),
        ],
      ),
      DramaDownloadStatus.paused => IconButton(
        tooltip: '다운로드 계속',
        onPressed: onRetry,
        icon: Icon(Icons.play_arrow, size: 20, color: palette.ink),
      ),
      DramaDownloadStatus.downloading || DramaDownloadStatus.waiting => Text(
        dramaTaskLabel(task.status),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: palette.muted,
        ),
      ),
    };
  }
}

Widget _progressBar(HomePalette palette, double? value) => Padding(
  padding: const EdgeInsets.fromLTRB(
    Md3Dimens.compactMargin,
    0,
    Md3Dimens.compactMargin,
    12,
  ),
  child: LinearProgressIndicator(
    value: value,
    minHeight: Md3Shape.extraSmall,
    color: palette.accentText,
    backgroundColor: palette.line,
  ),
);

/// 尚未归入剧集卡片的下载任务（目录还没落盘时单独成卡）。
class DownloadTaskCard extends StatelessWidget {
  const DownloadTaskCard({
    super.key,
    required this.task,
    required this.onRetry,
  });

  final DramaDownloadTask task;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SettingsGroupCard(
        showDividers: false,
        children: [
          SettingsRow(
            key: ValueKey('download-task-${task.itemId}'),
            icon: Icons.download,
            iconTile: true,
            title: task.title.isEmpty ? task.itemId : task.title,
            trailing: TaskTrailing(task: task, onRetry: onRetry),
          ),
          if (task.progress case final progress?)
            _progressBar(palette, progress),
        ],
      ),
    );
  }
}

/// 按剧聚合的缓存卡片：头部统计 + 展开后的集级明细与在途任务。
class CachedDramaCard extends StatefulWidget {
  const CachedDramaCard({
    super.key,
    required this.summary,
    required this.tasks,
    required this.onDeleteDrama,
    required this.onDeleteEpisode,
    required this.onRetry,
  });

  final CachedDramaSummary summary;

  /// 属于本剧、但还没有落成 [CachedEpisode] 的在途任务。
  final List<DramaDownloadTask> tasks;
  final VoidCallback onDeleteDrama;
  final ValueChanged<CachedEpisode> onDeleteEpisode;
  final ValueChanged<DramaDownloadTask> onRetry;

  @override
  State<CachedDramaCard> createState() => _CachedDramaCardState();
}

class _CachedDramaCardState extends State<CachedDramaCard> {
  bool _expanded = false;

  /// 这一集在本剧里的位置（0 起）。目录顺序才是权威的；记录里的 index
  /// 只在目录里找不到条目时兜底（理论上不会发生）。
  int _position(CachedEpisode episode) {
    final position = widget.summary.drama.episodes.indexWhere(
      (entry) => entry.itemId == episode.itemId,
    );
    return position >= 0 ? position : episode.index;
  }

  Widget _episodeRow(CachedEpisode episode, HomePalette palette) {
    return SettingsRow(
      key: ValueKey('drama-episode-${episode.itemId}'),
      icon: Icons.play_arrow,
      title:
          '제 ${_position(episode) + 1} 회'
          '${episode.title.isEmpty ? '' : ' · ${episode.title}'}',
      subtitle:
          '${formatCacheBytes(episode.bytes)} · '
          '${episode.variantName.isEmpty ? '기본 화질' : episode.variantName}',
      trailing: IconButton(
        key: ValueKey('drama-episode-delete-${episode.itemId}'),
        tooltip: '이 회차 삭제',
        onPressed: () => widget.onDeleteEpisode(episode),
        icon: Icon(Icons.delete, size: 20, color: _deleteColor(palette)),
      ),
    );
  }

  Widget _taskRow(DramaDownloadTask task, HomePalette palette) {
    return Column(
      key: ValueKey('drama-task-${task.itemId}'),
      mainAxisSize: MainAxisSize.min,
      children: [
        SettingsRow(
          icon: Icons.download,
          title: task.title,
          trailing: TaskTrailing(
            task: task,
            onRetry: () => widget.onRetry(task),
          ),
        ),
        if (task.progress case final progress?) _progressBar(palette, progress),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final summary = widget.summary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SettingsGroupCard(
        showDividers: false,
        children: [
          SettingsRow(
            icon: Icons.movie,
            iconTile: true,
            title: summary.drama.title,
            subtitle:
                '${summary.episodes.length}회'
                ' · ${formatCacheBytes(summary.bytes)}',
            onTap: () => setState(() => _expanded = !_expanded),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: '《${summary.drama.title}》 캐시 삭제',
                  onPressed: widget.onDeleteDrama,
                  icon: Icon(
                    Icons.delete,
                    size: 20,
                    color: _deleteColor(palette),
                  ),
                ),
                Icon(
                  _expanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                  size: 18,
                  color: palette.muted,
                ),
              ],
            ),
          ),
          if (_expanded) ...[
            for (final episode in summary.episodes) ...[
              _rowDivider(palette),
              _episodeRow(episode, palette),
            ],
            for (final task in widget.tasks) ...[
              _rowDivider(palette),
              _taskRow(task, palette),
            ],
          ],
        ],
      ),
    );
  }
}
