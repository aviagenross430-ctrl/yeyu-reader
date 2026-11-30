import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../theme/md3.dart';
import '../home/home_chip.dart';
import '../home/home_design.dart';
import 'log_filter_sheet.dart';

/// 日志来源：应用内环形缓冲，或核心落盘文件。
enum LogSource {
  app('적용'),
  rust('코어');

  const LogSource(this.label);
  final String label;
}

/// 日志页顶部工具栏：搜索框 + 筛选入口 + 来源 / 播放诊断 / 生效筛选胶囊。
class LogToolbar extends StatelessWidget {
  const LogToolbar({
    super.key,
    required this.controller,
    required this.query,
    required this.source,
    required this.playerOnly,
    required this.filters,
    required this.onQueryChanged,
    required this.onPickFilters,
    required this.onSelectSource,
    required this.onTogglePlayerOnly,
    required this.onClearLevel,
    required this.onClearTimeWindow,
  });

  final TextEditingController controller;
  final String query;
  final LogSource source;
  final bool playerOnly;
  final LogFilterSelection filters;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onPickFilters;
  final ValueChanged<LogSource> onSelectSource;
  final ValueChanged<bool> onTogglePlayerOnly;
  final VoidCallback onClearLevel;
  final VoidCallback onClearTimeWindow;

  int get _filterCount =>
      (filters.level == null ? 0 : 1) + (filters.timeWindow == null ? 0 : 1);

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
          child: Row(
            children: [
              Expanded(child: _searchField(palette)),
              const SizedBox(width: 8),
              _filterButton(),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: _chips()),
        ),
      ],
    );
  }

  Widget _searchField(HomePalette palette) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(Md3Shape.extraLarge),
      // 墨水屏下 surface 与画布同为白：没有描边搜索框会整个消失。
      borderSide: palette.eink
          ? BorderSide(color: palette.line)
          : BorderSide.none,
    );
    return TextField(
      controller: controller,
      onChanged: onQueryChanged,
      style: TextStyle(color: palette.ink, fontSize: 14),
      decoration: InputDecoration(
        hintText: '태그 또는 내용 검색',
        hintStyle: TextStyle(color: palette.searchBarText, fontSize: 14),
        filled: true,
        fillColor: palette.searchBar,
        isDense: true,
        prefixIcon: Icon(LucideIcons.search, size: 20, color: palette.muted),
        suffixIcon: query.isEmpty
            ? null
            : IconButton(
                tooltip: '검색 지우기',
                icon: Icon(LucideIcons.x, size: 18, color: palette.muted),
                onPressed: () {
                  controller.clear();
                  onQueryChanged('');
                },
              ),
        border: border,
        enabledBorder: border,
        focusedBorder: border,
      ),
    );
  }

  Widget _filterButton() {
    return IconButton.filledTonal(
      tooltip: '로그 필터',
      onPressed: onPickFilters,
      icon: Badge(
        isLabelVisible: _filterCount > 0,
        label: Text('$_filterCount'),
        child: const Icon(LucideIcons.sliders_horizontal, size: 20),
      ),
    );
  }

  List<Widget> _chips() {
    return [
      for (final value in LogSource.values) ...[
        HomeChip(
          label: value.label,
          selected: source == value,
          onTap: () => onSelectSource(value),
        ),
        const SizedBox(width: 8),
      ],
      HomeChip(
        label: '재생 진단',
        selected: playerOnly,
        onTap: () => onTogglePlayerOnly(!playerOnly),
      ),
      if (filters.level case final level?) ...[
        const SizedBox(width: 8),
        HomeChip(
          label: level.label,
          selected: true,
          semanticLabel: '수준 필터 해제',
          onTap: onClearLevel,
        ),
      ],
      if (filters.timeWindow case final window?) ...[
        const SizedBox(width: 8),
        HomeChip(
          label: logTimeWindowLabel(window),
          selected: true,
          semanticLabel: '시간 필터 해제',
          onTap: onClearTimeWindow,
        ),
      ],
    ];
  }
}

/// 日志页底栏：条数 / 暂停状态 + 实时跟随 / 回到最新。
class LogFollowBar extends StatelessWidget {
  const LogFollowBar({
    super.key,
    required this.count,
    required this.following,
    required this.pendingCount,
    required this.onToggle,
  });

  final int count;
  final bool following;
  final int pendingCount;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return BottomAppBar(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '$count건${following ? '' : ' · 일시정지'}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: onToggle,
              icon: Icon(
                following ? Icons.pause : Icons.arrow_downward,
                size: 18,
              ),
              label: Text(
                following
                    ? '실시간 따라가기'
                    : pendingCount == 0
                    ? '최신으로 이동'
                    : '새 항목 $pendingCount건',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
