part of 'library_page.dart';

/// 书架页的页头部分：档案 masthead + 搜索 / 导入 / 更多三动作、一级 tab
/// 分段、L2 工具条，以及编辑态的顶栏与底栏。
mixin _LibraryShelfChrome on _LibraryPageActions {
  /// 档案页头：masthead + 搜索 / 导入 / 手环 / 更多。四个动作在 360dp、1.4x
  /// 字号下仍与 masthead 同行（masthead 内部 FittedBox 缩放）。
  Widget _header(BuildContext context) => Row(
    children: [
      const Expanded(
        child: ArchiveMasthead(title: '책장', code: '01 / LIBRARY ARCHIVE'),
      ),
      IconButton(
        key: const Key('library-search-button'),
        icon: const Icon(Icons.search),
        tooltip: '검색',
        onPressed: _openSearch,
      ),
      IconButton(
        key: const Key('library-import-button'),
        icon: const Icon(Icons.file_download),
        tooltip: '도서 가져오기',
        onPressed: _importLocalBook,
      ),
      IconButton(
        key: const Key('library-band-button'),
        icon: const Icon(Icons.watch_outlined),
        tooltip: '밴드 책 전송',
        onPressed: () => Navigator.push(
          context,
          Md3SharedAxisPageRoute<void>(
            builder: (_) => const BandBookPage(),
          ),
        ),
      ),
      GlassMenuAnchor(
        child: Builder(
          builder: (anchor) => IconButton(
            key: const Key('library-more-button'),
            icon: const Icon(Icons.more_horiz),
            tooltip: '더보기',
            onPressed: () => _openMoreMenu(anchor),
          ),
        ),
      ),
    ],
  );

  /// 一级 tab：上游 `WenkuControls.segments` 三段（书架 / 浏览历史 / 收藏）。
  Widget _tabSegments(BuildContext context) => SegmentedButton<int>(
    key: const Key('library-tabs'),
    segments: const <ButtonSegment<int>>[
      ButtonSegment<int>(value: 0, label: Text('책장')),
      ButtonSegment<int>(value: 1, label: Text('시청 기록')),
      ButtonSegment<int>(value: 2, label: Text('收藏')),
    ],
    selected: <int>{_tab},
    onSelectionChanged: (selection) {
      if (selection.isNotEmpty) _selectTab(selection.first);
    },
  );

  /// L2 工具条：分类 / 计数 / 筛选 / 视图。书架 tab 额外带今日已读胶囊；
  /// 浏览历史不排序不筛来源（design #6），只保留分类；收藏 tab 在工具条
  /// 下方加 video/manju 类型筛选。
  Widget _toolbar(int count) {
    final category = ShelfGroupStore.instance.nameOf(_category);
    final active = _activeFilters;
    if (_tab == 2) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ShelfToolbar(
            category: category,
            count: count,
            activeFilters: active,
            onCategory: _openCategorySheet,
            onFilter: _openFilterSheet,
            onView: () => _openViewSheet(target: ShelfViewTarget.collection),
            categoryKey: const Key('shelf-category'),
            filterKey: const Key('shelf-filter'),
            viewKey: const Key('shelf-view'),
          ),
          const SizedBox(height: 10),
          _CollectionTypeFilter(
            selected: _collectionFilter,
            onChanged: (value) => setState(() => _collectionFilter = value),
          ),
          _cacheStatus(),
        ],
      );
    }
    // 360dp 下今日已读胶囊 + 分类 + 计数 + 筛选 + 视图放不进一行；把胶囊
    // 移到工具条上方，工具条本身仍保持上游的窄屏计数换行规则。
    final narrow = MediaQuery.sizeOf(context).width < 420;
    final toolbar = ShelfToolbar(
      category: category,
      count: count,
      activeFilters: active,
      leading: _tab == 0 && !narrow
          ? ShelfTodayReadingPill(minutes: _todayMinutes)
          : null,
      onCategory: _openCategorySheet,
      onFilter: _tab == 0 ? _openFilterSheet : null,
      onView: _tab == 0 ? () => _openViewSheet() : null,
      showFilter: _tab == 0,
      showView: _tab == 0,
      categoryKey: const Key('shelf-category'),
      filterKey: const Key('shelf-filter'),
      viewKey: const Key('shelf-view'),
    );
    // 浏览历史不筛来源，不需要缓存扫描状态。
    if (_tab != 0) return toolbar;
    if (!narrow) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [toolbar, _cacheStatus()],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: ShelfTodayReadingPill(minutes: _todayMinutes),
        ),
        const SizedBox(height: 8),
        toolbar,
        _cacheStatus(),
      ],
    );
  }

  /// 离线缓存扫描状态：完成前提示正在检查，失败时说明筛选暂不可用。
  /// 只有带「来源」筛选的书架 / 收藏 tab 需要它（design §3.5/§7.2）。
  Widget _cacheStatus() {
    if (_cacheScanComplete) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: AppText(
          _cacheScanFailed ? '오프라인 캐시를 지금은 사용할 수 없습니다' : '오프라인 캐시 확인 중…',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  /// 编辑态顶部操作栏：全选 / 已选择 N 本 / 完成。
  Widget _editBar(BuildContext context) => SizedBox(
    height: Md3Dimens.minTouchTarget + 8,
    child: Row(
      children: [
        TextButton(
          key: const Key('shelf-select-all'),
          onPressed: _toggleSelectAll,
          child: const AppText('전체 선택'),
        ),
        Expanded(
          child: Center(
            child: AppText(
              '${_selected.length}${_tab == 2 ? '편' : '권'} 선택됨',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ),
        TextButton(
          key: const Key('shelf-edit-done'),
          onPressed: _exitEdit,
          child: const AppText('완료'),
        ),
      ],
    ),
  );

  /// 三个 tab 共用分类归属；移出书架可撤销，删除历史仍需确认。
  Widget _editBottomBar(BuildContext context) {
    final removing = _tab != 1;
    final scheme = Theme.of(context).colorScheme;
    return BottomAppBar(
      color: scheme.surfaceContainerLow,
      surfaceTintColor: scheme.surfaceTint,
      elevation: Md3Elevation.level2,
      padding: const EdgeInsets.symmetric(
        horizontal: Md3Dimens.mediumMargin,
        vertical: 8,
      ),
      child: Wrap(
        spacing: 16,
        runSpacing: 8,
        children: [
          FilledButton.tonal(
            key: const Key('shelf-move-category-action'),
            onPressed: _selected.isEmpty || _assigningCategory
                ? null
                : _moveToCategory,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.folder, size: 20),
                SizedBox(width: 8),
                AppText('분류로 이동'),
              ],
            ),
          ),
          FilledButton(
            key: Key(
              removing ? 'shelf-remove-action' : 'history-delete-action',
            ),
            onPressed: _selected.isEmpty || _assigningCategory
                ? null
                : () {
                    unawaited(
                      removing ? _removeFromShelf() : _deleteHistory(),
                    );
                  },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(removing ? Icons.bookmark : Icons.delete, size: 20),
                const SizedBox(width: 8),
                AppText(removing ? '책장에서 제거' : '삭제'),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
