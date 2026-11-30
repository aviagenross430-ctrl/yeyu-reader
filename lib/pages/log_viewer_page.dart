// 日志查看页（fqapp 专有功能，上游没有对应页面）。
//
// The page shell follows the ported Wenku8 settings vocabulary from revision
// ebcd7f1 (`lib/pages.dart` SettingsPage / `lib/feature_pages.dart`
// ArchiveFeaturePage): ArchiveFeaturePage header + GlassIconButton actions and
// ContentNotice empty states. The fqapp log toolbar, filter sheet, export
// pipeline and the frozen-list/follow behaviour are kept as-is.
//
// Mechanical substitutions:
// - `SettingsScaffold` + Material AppBar action -> `ArchiveFeaturePage` +
//   `GlassIconButton` (tooltip/label「日志操作」unchanged). The body reserves
//   the floating header height because it used to sit under an AppBar.
// - `HomeStateView` -> `ContentNotice` (same title/message).
// - The action sheet keeps `showHomeSheet` + `SettingsRow`: it is an
//   fqapp-specific menu that other tests address by row type.

import 'dart:async';
import 'dart:collection';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/app_log.dart';
import '../services/book_txt_export.dart';
import '../services/playlet_share.dart';
import '../theme/md3.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_sheet.dart';
import '../widgets/logs/log_entry_card.dart';
import '../widgets/logs/log_filter_sheet.dart';
import '../widgets/logs/log_viewer_chrome.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/wenku/wenku_ui.dart';

enum _LogAction { copy, exportVisible, exportAll, exportBoth, share, clear }

typedef _EntrySignature = (DateTime, LogLevel, String, String);

// Note: 查看历史时冻结列表，导出复用 TXT 通道；见本地
// .agents/notes/implemented/feature/2026-10-12-log-viewer-redesign.md。
class LogViewerPage extends StatefulWidget {
  const LogViewerPage({super.key, this.exportSink = const PlatformTxtSink()});

  final TxtSink exportSink;
  static const Duration rustRefresh = Duration(seconds: 2);

  @override
  State<LogViewerPage> createState() => _LogViewerPageState();
}

class _LogViewerPageState extends State<LogViewerPage>
    with WidgetsBindingObserver {
  final _scrollController = ScrollController();
  final _searchController = TextEditingController();
  final _pendingEntries = HashSet<LogEntry>.identity();
  LogSource _source = LogSource.app;
  LogFilterSelection _filters = const LogFilterSelection();
  String _query = '';
  bool _playerOnly = false;
  bool _following = true;
  bool _active = true;
  bool _exporting = false;
  bool _rustLoading = false;
  int _sourceGeneration = 0;
  List<LogEntry> _entries = const [];
  List<LogEntry> _displayEntries = const [];
  List<LogEntry> _rustEntries = const [];
  String? _rustText;
  Timer? _rustTimer;
  Timer? _expiryTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppLog.instance.revision.addListener(_onAppChanged);
    _entries = AppLog.instance.entries;
    _displayEntries = _entries;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppLog.instance.revision.removeListener(_onAppChanged);
    _rustTimer?.cancel();
    _expiryTimer?.cancel();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    _updateRustPolling();
    if (_active) {
      _onAppChanged();
      _scheduleExpiry();
    } else {
      _expiryTimer?.cancel();
    }
  }

  bool _matches(LogEntry entry) {
    if (_filters.level != null && entry.level != _filters.level) return false;
    if (_playerOnly && entry.tag != 'player-load') return false;
    final window = _filters.timeWindow;
    if (window != null &&
        !entry.time.isAfter(DateTime.now().subtract(window))) {
      return false;
    }
    final query = _query.trim().toLowerCase();
    return query.isEmpty ||
        entry.tag.toLowerCase().contains(query) ||
        entry.message.toLowerCase().contains(query);
  }

  void _onAppChanged() {
    if (_active && _source == LogSource.app) {
      _acceptEntries(AppLog.instance.entries);
    }
  }

  void _acceptEntries(List<LogEntry> next) {
    final previous = HashSet<LogEntry>.identity()..addAll(_entries);
    setState(() {
      if (!_following) {
        // Length alone misses new entries when the ring buffer is already full.
        _pendingEntries.retainAll(next);
        _pendingEntries.removeWhere((entry) => !_matches(entry));
        _pendingEntries.addAll(
          next.where((entry) => !previous.contains(entry) && _matches(entry)),
        );
      }
      _entries = next;
      if (_following) _refreshDisplay();
    });
  }

  void _refreshDisplay() {
    _displayEntries = _entries.where(_matches).toList();
    _pendingEntries.clear();
    _scheduleExpiry();
  }

  void _scheduleExpiry() {
    _expiryTimer?.cancel();
    final window = _filters.timeWindow;
    if (!_active || !_following || window == null || _displayEntries.isEmpty) {
      return;
    }
    final oldest = _displayEntries
        .map((entry) => entry.time)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    final delay = oldest.add(window).difference(DateTime.now());
    _expiryTimer = Timer(
      delay.isNegative
          ? Duration.zero
          : delay + const Duration(milliseconds: 1),
      () {
        if (mounted) setState(_refreshDisplay);
      },
    );
  }

  void _changeFilters(VoidCallback change) {
    setState(() {
      change();
      _refreshDisplay();
    });
    _jumpToLatest();
  }

  void _selectSource(LogSource source) {
    if (_source == source) return;
    ++_sourceGeneration;
    setState(() {
      _source = source;
      if (source == LogSource.rust) _playerOnly = false;
      _entries = source == LogSource.app
          ? AppLog.instance.entries
          : _rustEntries;
      _following = true;
      _refreshDisplay();
    });
    _updateRustPolling();
    _jumpToLatest();
  }

  void _updateRustPolling() {
    _rustTimer?.cancel();
    _rustTimer = null;
    if (!_active || _source != LogSource.rust) return;
    unawaited(_loadRust());
    _rustTimer = Timer.periodic(
      LogViewerPage.rustRefresh,
      (_) => unawaited(_loadRust()),
    );
  }

  Future<void> _loadRust() async {
    if (_rustLoading) return;
    final generation = _sourceGeneration;
    _rustLoading = true;
    try {
      final text = await RustLogSource.read();
      if (!mounted || !_active || generation != _sourceGeneration) return;
      if (text == _rustText) return;
      _rustText = text;
      final lines = text?.split('\n') ?? <String>[];
      // A file terminator is not a stack-trace continuation. Keeping it would
      // change the last entry's identity when the next line arrives.
      while (lines.isNotEmpty && lines.last.isEmpty) {
        lines.removeLast();
      }
      final parsed = AppLog.parseLogLines(lines);
      // Reuse unchanged entries so polling preserves expanded rows and does not
      // report the whole file as new. Queues distinguish identical log lines.
      final previous = <_EntrySignature, Queue<LogEntry>>{};
      _EntrySignature signature(LogEntry e) =>
          (e.time, e.level, e.tag, e.message);
      for (final entry in _rustEntries) {
        previous.putIfAbsent(signature(entry), Queue.new).add(entry);
      }
      _rustEntries = [
        for (final entry in parsed)
          if (previous[signature(entry)] case final queue?
              when queue.isNotEmpty)
            queue.removeFirst()
          else
            entry,
      ];
      _acceptEntries(_rustEntries);
    } finally {
      _rustLoading = false;
    }
  }

  void _pauseFollowing() {
    if (!_following) return;
    setState(() => _following = false);
    _expiryTimer?.cancel();
  }

  void _followLatest() {
    setState(() {
      _following = true;
      _refreshDisplay();
    });
    _jumpToLatest();
  }

  void _jumpToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    });
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle &&
        notification.metrics.pixels > 24) {
      _pauseFollowing();
    }
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null &&
        notification.metrics.pixels > 24) {
      _pauseFollowing();
    }
    return false;
  }

  void _message(String message) {
    if (!mounted) return;
    md3ShowSnackBar(context, message);
  }

  Future<void> _copy(List<LogEntry> entries) async {
    if (entries.isEmpty) return;
    try {
      await Clipboard.setData(ClipboardData(text: formatLogLines(entries)));
      _message('로그 ${entries.length}건을 복사했습니다');
    } on PlatformException {
      _message('복사에 실패했습니다. 다시 시도하세요');
    }
  }

  Future<void> _export(
    List<LogEntry> entries,
    LogSource source, {
    required bool all,
  }) async {
    if (_exporting || entries.isEmpty) return;
    setState(() => _exporting = true);
    final now = DateTime.now();
    try {
      final target = await widget.exportSink.saveText(
        fileName: 'fqapp-${source.name}-logs-${now.microsecondsSinceEpoch}.txt',
        text:
            'fqapp ${source.label} 로그\n'
            '내보낸 시각: ${now.toIso8601String()}\n'
            '범위: ${all ? '현재 출처의 사용 가능한 전체 로그' : '현재 필터 결과'}\n'
            '총 ${entries.length}건\n\n${formatLogLines(entries)}',
      );
      _message(
        '${entries.length}건을 내보냈습니다${target.isPublic ? '' : ' (앱 폴더)'}: ${target.path}',
      );
    } on ExportWriteException catch (error) {
      _message('내보내기 실패: ${error.message}');
    } catch (_) {
      _message('내보내기에 실패했습니다. 다시 시도하세요');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<List<LogEntry>?> _readRustForExport() async {
    final text = await RustLogSource.read();
    if (text == null) return null;
    final lines = text.split('\n');
    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }
    return AppLog.parseLogLines(lines);
  }

  Future<void> _exportBoth(List<LogEntry> appEntries) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    final now = DateTime.now();
    try {
      // Read the core file at export time: the page may be showing the
      // application source, so the polling cache may not be warm.
      final rustEntries = await _readRustForExport();
      if (!mounted) return;
      if (appEntries.isEmpty && (rustEntries == null || rustEntries.isEmpty)) {
        _message(
          rustEntries == null ? '앱 로그가 없으며 코어 로그를 가져오지 못했습니다 (파일이 없거나 읽기 실패)' : '내보낼 앱 또는 코어 로그가 없습니다',
        );
        return;
      }
      final coreSummary = rustEntries == null
          ? '가져오지 못함 (파일이 없거나 읽기 실패)'
          : '${rustEntries.length}건';
      final text =
          'fqapp 앱 + 코어 로그\n'
          '내보낸 시각: ${now.toIso8601String()}\n'
          '범위: 앱과 코어의 사용 가능한 전체 로그이며 필터의 영향을 받지 않습니다\n'
          '앱 로그: ${appEntries.length}건\n'
          '코어 로그: $coreSummary\n\n'
          '===== 应用日志 =====\n'
          '${formatLogLines(appEntries)}\n\n'
          '===== 核心日志 =====\n'
          '${rustEntries == null ? coreSummary : formatLogLines(rustEntries)}\n';
      final target = await widget.exportSink.saveText(
        fileName: 'fqapp-all-logs-${now.microsecondsSinceEpoch}.txt',
        text: text,
      );
      _message(
        '앱 ${appEntries.length}건 + 코어 $coreSummary을(를) 내보냈습니다'
        '${target.isPublic ? '' : '앱 폴더: '}${target.path}',
      );
    } on ExportWriteException catch (error) {
      _message('내보내기 실패: ${error.message}');
    } catch (_) {
      _message('내보내기에 실패했습니다. 다시 시도하세요');
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _share(List<LogEntry> entries, LogSource source) async {
    final text = formatLogLines(entries, maxLines: 500);
    // Large stacks can exceed Android's Intent size even below the entry cap.
    if (text.length > 100000) {
      _message('로그 내용이 많으니 TXT로 내보내세요');
      return;
    }
    final outcome = await SharePlusLite.share(
      title: '${source.label} 로그',
      text: text,
    );
    _message(outcome == ShareLaunchOutcome.launched ? '공유를 실행했습니다' : '사용할 수 있는 공유 앱이 없습니다');
  }

  Future<void> _showActions() async {
    FocusManager.instance.primaryFocus?.unfocus();
    // Freeze both the count and payload when opening the menu, so incoming logs
    // cannot silently change what the user chose to copy/export.
    final visible = List<LogEntry>.of(_displayEntries);
    final all = List<LogEntry>.of(_entries);
    final appAll = List<LogEntry>.of(AppLog.instance.entries);
    final source = _source;
    final action = await showHomeSheet<_LogAction>(
      context: context,
      title: '${source.label} 로그',
      children: [
        _sheetHint('TXT 파일로 내보내며 전체 내용을 유지합니다'),
        _actionRow(
          _LogAction.copy,
          LucideIcons.copy,
          '필터 결과 복사',
          '${visible.length}건 · 현재 보고 있는 결과',
          enabled: visible.isNotEmpty,
        ),
        _actionRow(
          _LogAction.exportVisible,
          LucideIcons.download,
          '필터 결과 내보내기',
          '${visible.length}건 · TXT로 저장',
          enabled: visible.isNotEmpty && !_exporting,
        ),
        _actionRow(
          _LogAction.exportAll,
          LucideIcons.file_down,
          '전체 내보내기',
          '${all.length}건 · 현재 출처 기준이며 필터의 영향을 받지 않습니다',
          enabled: all.isNotEmpty && !_exporting,
        ),
        _actionRow(
          _LogAction.exportBoth,
          LucideIcons.files,
          '앱 + 코어 내보내기',
          '앱 ${appAll.length}건 + 코어 로그 · 내보내기 전에 최신 내용을 읽습니다',
          // The core may have logs even if its tab has never been opened.
          enabled: !_exporting,
        ),
        _actionRow(
          _LogAction.share,
          LucideIcons.share_2,
          '필터 결과 공유',
          visible.length > 500
              ? '최근 500건만 공유하며 전체 내용은 TXT로 내보내세요'
              : '${visible.length}건 · 시스템 공유',
          enabled: visible.isNotEmpty,
        ),
        Divider(height: 17, color: Theme.of(context).colorScheme.outlineVariant),
        _actionRow(
          _LogAction.clear,
          LucideIcons.trash,
          '현재 보기 비우기',
          source == LogSource.app ? '저장된 로그 파일은 유지됩니다' : '코어 로그는 서비스가 관리하므로 비울 수 없습니다',
          enabled: source == LogSource.app && all.isNotEmpty,
        ),
      ],
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _LogAction.copy:
        await _copy(visible);
      case _LogAction.exportVisible:
        await _export(visible, source, all: false);
      case _LogAction.exportAll:
        await _export(all, source, all: true);
      case _LogAction.exportBoth:
        await _exportBoth(appAll);
      case _LogAction.share:
        await _share(visible, source);
      case _LogAction.clear:
        await _confirmClear();
    }
  }

  Widget _sheetHint(String text) {
    final palette = HomePalette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(text, style: TextStyle(fontSize: 12.5, color: palette.muted)),
    );
  }

  Widget _actionRow(
    _LogAction action,
    IconData icon,
    String title,
    String subtitle, {
    required bool enabled,
  }) => SettingsRow(
    icon: icon,
    title: title,
    subtitle: subtitle,
    enabled: enabled,
    showChevron: false,
    onTap: enabled ? () => Navigator.pop(context, action) : null,
  );

  Future<void> _confirmClear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: Md3Shape.dialogShape,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
        surfaceTintColor: Colors.transparent,
        title: const Text('현재 보기 비우기'),
        content: const Text('현재 볼 수 있는 앱 로그를 비우며 저장된 로그 파일은 유지합니다. 다시 시작하면 기록이 다시 표시될 수 있습니다.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('취소'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('비우기'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    AppLog.instance.clear();
    // Clearing is explicit even while the list is paused.
    setState(_refreshDisplay);
  }

  Future<void> _pickFilters() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final result = await showHomeSheet<LogFilterSelection>(
      context: context,
      title: '로그 필터',
      children: [LogFilterSheet(initial: _filters)],
    );
    if (!mounted || result == null) return;
    _changeFilters(() => _filters = result);
  }

  void _togglePlayerOnly(bool selected) {
    if (selected) _selectSource(LogSource.app);
    _changeFilters(() => _playerOnly = selected);
  }

  void _clearLevel() => _changeFilters(
    () => _filters = LogFilterSelection(timeWindow: _filters.timeWindow),
  );

  void _clearTimeWindow() => _changeFilters(
    () => _filters = LogFilterSelection(level: _filters.level),
  );

  @override
  Widget build(BuildContext context) {
    final indices = <Key, int>{
      for (var i = 0; i < _displayEntries.length; i++)
        ObjectKey(_displayEntries[i]): _displayEntries.length - 1 - i,
    };
    return ArchiveFeaturePage(
      title: '로그',
      code: 'SYSTEM / LOGS',
      actions: [
        GlassIconButton(
          icon: CupertinoIcons.ellipsis,
          label: '로그 작업',
          onPressed: _exporting ? null : _showActions,
        ),
      ],
      child: Padding(
        // The archive header floats above the body; the log toolbar is the
        // page's first row, so reserve its height (fqapp used an AppBar here).
        padding: EdgeInsets.only(
          top: MediaQuery.paddingOf(context).top + FrostedHeader.toolbarHeight,
        ),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              LogToolbar(
                controller: _searchController,
                query: _query,
                source: _source,
                playerOnly: _playerOnly,
                filters: _filters,
                onQueryChanged: (value) => _changeFilters(() => _query = value),
                onPickFilters: _pickFilters,
                onSelectSource: _selectSource,
                onTogglePlayerOnly: _togglePlayerOnly,
                onClearLevel: _clearLevel,
                onClearTimeWindow: _clearTimeWindow,
              ),
              if (_exporting) const LinearProgressIndicator(minHeight: 2),
              Expanded(
                child: _displayEntries.isEmpty
                    ? _buildEmpty()
                    : NotificationListener<ScrollNotification>(
                        onNotification: _onScroll,
                        child: ListView.builder(
                          key: const ValueKey('log-list'),
                          controller: _scrollController,
                          reverse: true,
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          itemCount: _displayEntries.length,
                          findChildIndexCallback: (key) => indices[key],
                          itemBuilder: (context, index) {
                            final entry =
                                _displayEntries[_displayEntries.length -
                                    1 -
                                    index];
                            return LogEntryCard(
                              key: ObjectKey(entry),
                              entry: entry,
                              onCopy: () => _copy([entry]),
                            );
                          },
                        ),
                      ),
              ),
              LogFollowBar(
                count: _displayEntries.length,
                following: _following,
                pendingCount: _pendingEntries.length,
                onToggle: _following ? _pauseFollowing : _followLatest,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmpty() {
    final filtered =
        _query.trim().isNotEmpty ||
        _playerOnly ||
        _filters.level != null ||
        _filters.timeWindow != null;
    return ContentNotice(
      icon: filtered ? CupertinoIcons.search : CupertinoIcons.doc_plaintext,
      title: filtered
          ? '일치하는 로그가 없습니다'
          : _source == LogSource.app
          ? '로그가 없습니다'
          : '코어 로그가 없습니다',
      message: filtered ? '다른 키워드를 입력하거나 필터 조건을 바꿔 보세요' : '앱을 실행하면 로그가 여기에 표시됩니다',
    );
  }
}
