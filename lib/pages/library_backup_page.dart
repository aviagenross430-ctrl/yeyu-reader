// Upstream source: Wenku8_Flutter rev ebcd7f1
//   lib/backup_page.dart (ArchiveFeaturePage shell, intro copy block,
//     ContentPanel action stack, LoadedContentSequence preview panel,
//     GlassTextButton confirm, featurePadding)
// Mechanical substitutions:
// - fqapp's `LibraryBackupService` / `LibraryBackup` model / snackbar feedback
//   stay unchanged; only presentation moves to the archive vocabulary.
// - Upstream clipboard export and preference toggles are not present in
//   fqapp's backup contract, so they are not rendered.
// - The 番茄 import entry keeps its own route (`FanqieHistoryImportPage`),
//   presented as an upstream `FeatureEntry`.
// - Busy progress uses a linear indicator because fqapp's export/restore
//   reports no per-item totals.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/library_backup.dart';
import '../services/library_backup_service.dart';
import '../services/shelf_group_store.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'fanqie_history_import_page.dart';

class LibraryBackupPage extends StatefulWidget {
  const LibraryBackupPage({super.key});

  @override
  State<LibraryBackupPage> createState() => _LibraryBackupPageState();
}

class _LibraryBackupPageState extends State<LibraryBackupPage> {
  final _service = LibraryBackupService();
  LibraryBackup? _preview;
  String? _busy;
  String? _message;
  bool _error = false;
  final _previewKey = GlobalKey();
  final _messageKey = GlobalKey();

  Future<void> _run(
    String label,
    Future<void> Function() action, {
    bool restoring = false,
  }) async {
    if (_busy != null) return;
    setState(() {
      _busy = label;
      _message = null;
      _error = false;
    });
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = true;
        _message = restoring
            ? '복원이 완료되지 않았으며 일부 기록이 이미 저장되었을 수 있습니다. 같은 파일을 다시 시도할 수 있고, 이미 있는 데이터는 유지됩니다.'
            : switch (error) {
                FormatException() => error.message,
                PlatformException() => error.message ?? '파일 작업에 실패했습니다. 다시 시도하세요',
                MissingPluginException() => '현재 실행 환경은 시스템 파일 선택기를 지원하지 않습니다',
                _ => '작업을 완료할 수 없습니다. 기기 데이터가 불러와졌는지, 저장 공간이 충분한지 확인한 후 다시 시도하세요',
              };
      });
    } finally {
      if (mounted) {
        setState(() => _busy = null);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final target =
              (_message != null ? _messageKey : _previewKey).currentContext;
          if (target != null) {
            unawaited(
              Scrollable.ensureVisible(
                target,
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : Durations.short4,
                alignment: .1,
              ),
            );
          }
        });
      }
    }
  }

  Future<void> _export() => _run('내보내는 중입니다. 시스템 창에서 저장 위치를 선택하세요…', () async {
    final backup = await _service.capture();
    if (!mounted) return;
    final groupsReady = ShelfGroupStore.instance.isReady;
    final saved = await _service.export(backup);
    if (!mounted) return;
    setState(() {
      _message = saved
          ? '백업 파일이 저장되었습니다: ${_counts(backup)}.\n'
                '이 파일을 새 휴대폰으로 옮긴 뒤 이 화면에서 가져오기를 선택하세요.'
                '${backup.excludedLocalRecords > 0 ? '\n로컬 도서 관련 기록 ${backup.excludedLocalRecords}건을 제외했습니다.' : ''}'
                '${groupsReady ? '' : '\n이번 백업에는 책장 그룹이 포함되어 있지 않습니다.'}'
          : '내보내기를 취소했습니다';
    });
  });

  Future<void> _pick() => _run('백업 파일을 선택하세요. 읽은 후 미리보기가 표시됩니다…', () async {
    setState(() => _preview = null);
    final backup = await _service.pick();
    if (!mounted) return;
    setState(() {
      _preview = backup;
      if (backup == null) _message = '선택이 취소되었습니다';
    });
  });

  Future<void> _restore() async {
    final backup = _preview;
    if (backup == null) return;
    await _run('복원 중입니다. 잠시만 기다려 주세요…', () async {
      final result = await _service.restore(backup);
      if (!mounted) return;
      setState(() {
        _preview = null;
        final groups = backup.groupsIncluded
            ? ', 그룹 ${result.groups}개 (분류 소속 ${result.assignments}건)'
            : '';
        _message =
            '복원 완료: 즐겨찾기 ${result.shelf}건, 진행 기록 ${result.history}건을 추가했고, '
            '시청 표시 ${result.episodes}회차$groups.\n'
            '이 기기에 이미 있던 즐겨찾기/진행 기록 '
            '${backup.shelf.length + backup.history.length - result.shelf - result.history}건은 유지했습니다.';
      });
    }, restoring: true);
  }

  static String _counts(LibraryBackup backup) =>
      '즐겨찾기 ${backup.shelf.length}건, 진행 기록 ${backup.history.length}건, '
      '시청 표시 ${backup.episodeCount}회차'
      '${backup.groupsIncluded ? ', 그룹 ${backup.groupCount}개 (분류 소속 ${backup.assignmentCount}건)' : ''}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final preview = _preview;
    final enabled = _busy == null;
    final exportedAt = preview?.createdAt.toLocal().toString().split('.').first;
    final muted =
        theme.textTheme.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
        ) ??
        const TextStyle();
    return PopScope(
      canPop: enabled,
      child: ArchiveFeaturePage(
        title: '백업 및 가져오기',
        code: 'SYSTEM / DATA TRANSFER',
        canPop: enabled,
        child: ListView(
          key: const ValueKey('backup-scroll'),
          padding: featurePadding(context),
          children: [
            AppText('책장을 어디든 가져가세요', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 12),
            AppText(
              '이 기기의 즐겨찾기와 진행 기록을 백업하거나 Fanqie에서 책장을 가져옵니다. 없는 즐겨찾기와 진행 기록만 보충하며,'
              '이 기기에 이미 있는 기록은 유지합니다.',
              style: muted,
            ),
            const SizedBox(height: 24),
            const ArchiveSection(title: '이 기기 데이터', code: 'BACKUP / LOCAL'),
            const SizedBox(height: 14),
            ContentPanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton.tonal(
                    key: const ValueKey('backup-export'),
                    onPressed: enabled ? _export : null,
                    child: const AppText('백업 내보내기'),
                  ),
                  FilledButton.tonal(
                    key: const ValueKey('backup-import'),
                    onPressed: enabled ? _pick : null,
                    child: AppText(preview == null ? '백업 파일에서 복원' : '다른 백업 파일 다시 선택'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            const ArchiveSection(title: '다른 출처', code: 'BACKUP / OTHER SOURCES'),
            const SizedBox(height: 14),
            FeatureEntry(
              key: const ValueKey('backup-fanqie'),
              title: 'Fanqie 책장 가져오기',
              subtitle: '웹 로그인, 최근 수집, 이전 버전 기록 파일',
              icon: LucideIcons.book_open,
              onTap: enabled
                  ? () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => const FanqieHistoryImportPage(),
                      ),
                    )
                  : null,
            ),
            if (preview != null) ...[
              const SizedBox(height: 28),
              ArchiveSection(
                key: _previewKey,
                title: '복원 미리보기',
                code: 'BACKUP / MERGED PREVIEW',
              ),
              const SizedBox(height: 14),
              ContentPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AppText(
                      '백업 시각 $exportedAt',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 14),
                    _PreviewCounts(backup: preview),
                    const SizedBox(height: 14),
                    AppText(
                      preview.groupsIncluded
                          ? '없는 즐겨찾기, 진행 기록, 그룹만 보충하며 이 기기에 있는 그룹과 기록은 유지합니다. 시청한 회차는 병합되며 여러 번 가져와도 됩니다.'
                          : '없는 즐겨찾기와 진행 기록만 보충하며 이 기기에 있는 기록은 유지합니다. 시청한 회차는 병합되며 여러 번 가져와도 됩니다.',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    if (preview.excludedLocalRecords > 0) ...[
                      const SizedBox(height: 8),
                      AppText(
                        '이 백업에는 로컬 도서 기록 ${preview.excludedLocalRecords}건이 포함되어 있지 않습니다.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      key: const ValueKey('backup-restore'),
                      onPressed: enabled ? _restore : null,
                      child: const AppText('이 기기로 복원 확인'),
                    ),
                  ],
                ),
              ),
            ],
            if (_busy case final busy?) ...[
              const SizedBox(height: 24),
              AppText(busy, style: muted),
              const SizedBox(height: 10),
              const LinearProgressIndicator(minHeight: 2),
            ],
            if (_message case final message?) ...[
              const SizedBox(height: 20),
              KeyedSubtree(
                key: _messageKey,
                child: _error
                    ? FeatureError(message)
                    : ContentPanel(
                        child: AppText(
                          message,
                          style: muted,
                        ),
                      ),
              ),
            ],
            const SizedBox(height: 24),
            ContentPanel(
              child: ExpansionTile(
                title: AppText(
                  '백업에는 무엇이 포함되나요?',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
                tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  AppText(
                    '온라인 소설, 오디오북, 만화, 숏드라마, 만화극의 즐겨찾기, 저장된 진행 기록,'
                    '시청한 회차, 책장 그룹이 포함됩니다.\n\n'
                    '로컬 TXT / EPUB 원본 파일, 다운로드 캐시, 읽은 시간, 밑줄, 앱 설정은 따로 보관해야 합니다.\n\n'
                    '내보내기 전에 읽기를 종료하거나 재생을 일시정지해 현재 진행 기록을 저장하세요. 휴대폰을 바꿀 때는 백업 파일을 옮긴 뒤 여기서 복원하세요.',
                    style: muted,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 预览面板里的统计，用等宽数字对齐；备份含分组时追加分组与归属两列。
class _PreviewCounts extends StatelessWidget {
  const _PreviewCounts({required this.backup});

  final LibraryBackup backup;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 14,
    runSpacing: 12,
    children: [
      _count(context, '收藏', backup.shelf.length),
      _count(context, '진행', backup.history.length),
      _count(context, '시청한 회차', backup.episodeCount),
      if (backup.groupsIncluded) ...[
        _count(context, '그룹', backup.groupCount),
        _count(context, '소속', backup.assignmentCount),
      ],
    ],
  );

  Widget _count(BuildContext context, String label, int value) => SizedBox(
    width: 72,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppText(
          label,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        AppText(
          '$value',
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    ),
  );
}
