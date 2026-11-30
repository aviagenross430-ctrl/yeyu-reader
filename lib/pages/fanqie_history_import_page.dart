// Upstream source: Wenku8_Flutter rev ebcd7f1
//   lib/legacy_import_page.dart (ArchiveFeaturePage shell, intro copy,
//     FeatureEntry choose action, LoadedContentSequence preview panel,
//     GlassTextButton merge)
//   lib/offline_widgets.dart (ContentPanel list rhythm)
// Mechanical substitutions:
// - fqapp's 番茄 login / capture / preview / merge services and error mapping
//   are unchanged; only the page chrome is ported. The upstream legacy-save
//   directory picker has no fqapp counterpart because fqapp imports 番茄 data.
// - The bottom action bar becomes in-panel upstream-style buttons; busy state
//   is an inline progress row with the same cancel action.
// - `AppText`/`ContentPanel`/`ArchiveSection`/`FeatureEntry`/`FeatureError`
//   come from the vendored shared layer. `appText` is unnecessary (one locale).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/fanqie_library_capture.dart';
import '../services/backend_transport.dart';
import '../services/fanqie_history_import_service.dart';
import '../services/fanqie_library_capture_service.dart';
import '../services/fanqie_library_import_service.dart';
import '../theme/md3.dart';
import '../widgets/home/home_design.dart';
import '../widgets/wenku/wenku_ui.dart';

class FanqieHistoryImportPage extends StatefulWidget {
  const FanqieHistoryImportPage({super.key});

  @override
  State<FanqieHistoryImportPage> createState() =>
      _FanqieHistoryImportPageState();
}

class _FanqieHistoryImportPageState extends State<FanqieHistoryImportPage> {
  final _service = FanqieHistoryImportService();
  final _collector = FanqieLibraryCaptureService();
  FanqieLibraryCapture? _capture;
  final _libraryImporter = FanqieLibraryImportService();
  FanqieImportPreview? _libraryPreview;
  String? _captureProgress;
  BackendRequest? _request;
  bool _error = false;
  bool _loadingLatest = true;
  String _previewSource = '최근 수집';
  bool _busy = false;
  String? _message;
  final _previewKey = GlobalKey();
  final _messageKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    unawaited(_loadLatest());
  }

  @override
  void dispose() {
    _cancelRead();
    super.dispose();
  }

  void _cancelRead() {
    if (_request == null) return;
    _request!.cancel();
    unawaited(_service.cancelLogin());
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _error = false;
    });
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = true;
        _message = switch (error) {
          FormatException() => error.message,
          BackendRequestAborted() => '읽기가 취소되어 이 기기에 가져오지 않았습니다',
          MissingPluginException() => '현재 환경에서는 이 작업을 지원하지 않습니다. Android 앱을 사용하세요',
          // Never display raw platform/network exceptions containing account data.
          PlatformException() => '로그인 또는 파일 작업이 완료되지 않았습니다. 다시 시도하세요',
          _ => '작업이 완료되지 않았습니다. 네트워크를 확인한 후 다시 시도하세요. 병합 중이었다면 일부 기록이 이미 저장되었을 수 있으며 다시 가져와도 됩니다.',
        };
      });
    } finally {
      _request = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _captureProgress = null;
        });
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
                    : Md3Motion.short4,
                alignment: .1,
              ),
            );
          }
        });
      }
    }
  }

  Future<void> _collect() => _run(() async {
    setState(() {
      _libraryPreview = null;
      _captureProgress = '공식 페이지에서 로그인을 마치기를 기다리는 중';
    });
    final request = BackendRequest();
    _request = request;
    final scheme = Theme.of(context).colorScheme;
    final capture = await _collector.collect(
      request,
      (message) {
        if (mounted) setState(() => _captureProgress = message);
      },
      dark: scheme.brightness == Brightness.dark,
      // Read the app-level e-ink flag, not the page's WenkuAppearance: this
      // State sits above the ArchiveFeaturePage/WenkuScope that registers the
      // extension, and the native login page needs the real global setting.
      eink: HomePalette.of(context).eink,
    );
    if (mounted) {
      setState(() {
        if (capture != null) _capture = capture;
        _captureProgress = null;
      });
    }
    if (capture == null || capture.sources.isEmpty) {
      if (mounted) setState(() => _message = '수집이 취소되어 새 파일이 저장되지 않았습니다');
      return;
    }
    // Keep the in-memory result available for export even if private storage
    // fails. A partial capture is useful evidence and never merges itself.
    try {
      final saved = await _collector.save(capture);
      if (mounted) {
        setState(
          () => _message = saved ? '책장 데이터가 저장되었습니다. 분석하면 미리 보고 가져올 수 있습니다' : '이 기기에 대한 저장이 완료되지 않았지만 현재 데이터는 내보낼 수 있습니다',
        );
      }
    } on PlatformException {
      if (mounted) setState(() => _message = '이 기기에 대한 저장에 실패했지만 현재 데이터는 내보낼 수 있습니다');
    }
  });

  Future<void> _pick() => _run(() async {
    setState(() => _libraryPreview = null);
    final preview = await _service.pickFile();
    if (!mounted) return;
    setState(() {
      if (preview == null) {
        _message = '선택이 취소되었습니다';
      } else {
        _previewSource = '기록 파일';
        _libraryPreview = FanqieImportPreview(
          [
            for (final record in preview.validated.history)
              {
                ...record,
                'author': record['author'] ?? '',
                'fanqieImported': true,
              },
          ],
          0,
          0,
          preview.sourceCount - preview.validated.history.length,
        );
      }
    });
  });

  Future<void> _resumeMetadata() => _run(() async {
    final seed = _capture;
    if (seed == null) return;
    setState(() => _libraryPreview = null);
    final request = BackendRequest();
    _request = request;
    final capture = await _collector.completeMetadata(seed, request, (message) {
      if (mounted) setState(() => _captureProgress = message);
    });
    if (mounted) setState(() => _capture = capture);
    final saved = await _collector.save(capture);
    if (mounted) {
      setState(
        () => _message = saved ? '보충 결과가 저장되었습니다. 전체 분할 패키지를 내보낼 수 있으며, 이 기기의 책장은 수정되지 않았습니다' : '저장이 완료되지 않았습니다. 먼저 현재 결과를 내보내세요',
      );
    }
  });

  Future<void> _prepareLibrary() => _run(() async {
    final capture = _capture;
    if (capture == null) return;
    setState(() => _libraryPreview = null);
    final request = BackendRequest();
    _request = request;
    final preview = await _libraryImporter.prepare(capture, request, (message) {
      if (mounted) setState(() => _captureProgress = message);
    });
    if (mounted) {
      setState(() {
        _libraryPreview = preview;
        _previewSource = 'Fanqie 책장';
      });
    }
  });

  Future<void> _mergeLibrary() => _run(() async {
    final preview = _libraryPreview;
    if (preview == null) return;
    final result = await _libraryImporter.merge(preview);
    if (mounted) {
      setState(() {
        _libraryPreview = null;
        _message =
            '책장 ${result.shelf}권, 기록 ${result.history}권을 병합했습니다. '
            '더 최신인 이 기기의 읽기 위치를 유지하며, 다시 가져와도 중복된 책이 생기지 않습니다.';
      });
    }
  });

  Future<void> _loadLatest() async {
    try {
      final capture = await _collector.latest();
      if (mounted) setState(() => _capture = capture);
    } on Exception {
      // The online and file paths stay available if no private capture exists.
    } finally {
      if (mounted) setState(() => _loadingLatest = false);
    }
  }

  Future<void> _logout() => _run(() async {
    await _service.clearSession();
    if (mounted) setState(() => _message = '앱 내 Fanqie 웹 로그인을 종료했으며, 수집한 데이터는 그대로 유지됩니다');
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final parsed = _libraryPreview;
    final capture = _capture;
    final enabled = !_busy && !_loadingLatest;
    // 辅助文案：官方 bodyMedium / bodySmall，不再逐处写裸字号。
    final muted = (textTheme.bodyMedium ?? const TextStyle(fontSize: 14))
        .copyWith(height: 1.7, color: scheme.onSurfaceVariant);
    final small = (textTheme.bodySmall ?? const TextStyle(fontSize: 12))
        .copyWith(height: 1.7, color: scheme.onSurfaceVariant);
    return PopScope(
      canPop: !_busy,
      child: ArchiveFeaturePage(
        title: 'Fanqie 책장 가져오기',
        code: 'MIGRATION / FANQIE',
        canPop: !_busy,
        actions: [_loginActions(enabled)],
        child: ListView(
          key: const ValueKey('fanqie-import-scroll'),
          padding: featurePadding(context),
          children: [
            AppText(
              '책장과 진행 기록을 함께 가져오세요',
              style: textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 12),
            AppText('Fanqie에서 소설을 읽어 와 이 기기의 책장과 기록에 추가합니다. 챕터 기록이 있는 책은 이어서 읽을 수 있습니다.', style: muted),
            const SizedBox(height: 24),
            const ArchiveSection(title: '가져올 출처 선택', code: 'MIGRATION / SOURCE'),
            const SizedBox(height: 14),
            ContentPanel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GlassTextButton(
                    key: const ValueKey('fanqie-collect'),
                    onPressed: enabled ? _collect : null,
                    child: const AppText('Fanqie 계정에서 읽기'),
                  ),
                  GlassTextButton(
                    key: const ValueKey('fanqie-pick'),
                    onPressed: enabled ? _pick : null,
                    child: const AppText('기록 파일에서 가져오기'),
                  ),
                ],
              ),
            ),
            if (_loadingLatest)
              const Padding(
                padding: EdgeInsets.only(top: 20),
                child: LinearProgressIndicator(minHeight: 2),
              ),
            if (_busy) ...[
              const SizedBox(height: 20),
              ContentPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: AppText(
                        _captureProgress ?? '처리 중입니다. 잠시만 기다려 주세요…',
                        style: muted,
                      ),
                    ),
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(minHeight: 2),
                    if (_request != null)
                      GlassTextButton(
                        onPressed: _cancelRead,
                        child: const AppText('읽기 취소'),
                      ),
                  ],
                ),
              ),
            ],
            if (capture != null) ...[
              const SizedBox(height: 28),
              const ArchiveSection(
                title: '최근 수집',
                code: 'MIGRATION / CAPTURED',
              ),
              const SizedBox(height: 14),
              ContentPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AppText(
                      '응답 ${capture.received}개 저장됨 · 다시 로그인할 필요 없음'
                      '${capture.stopReason.isNotEmpty ? ' · 일부 수집' : ''}',
                      style: muted,
                    ),
                    const SizedBox(height: 14),
                    GlassTextButton(
                      key: const ValueKey('fanqie-use-capture'),
                      onPressed: enabled ? _prepareLibrary : null,
                      child: const AppText('저장된 책장 데이터 사용'),
                    ),
                    ExpansionTile(
                      title: AppText(
                        '수집 상세 및 파일',
                        style: textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: EdgeInsets.zero,
                      children: [
                        if (capture.stopReason.isNotEmpty)
                          FeatureError(capture.stopReason),
                        AppText(
                          '분할 파일 ${capture.parts.length}개가 저장되었고 응답 ${capture.failed}개가 실패했습니다. 응답 수는 책의 수가 아닙니다.',
                          style: small,
                        ),
                        for (final group in _captureSummary(capture).entries)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Row(
                              children: [
                                Expanded(
                                  child: AppText(
                                    group.key,
                                    style: textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                ),
                                Flexible(
                                  child: AppText(
                                    group.value,
                                    style: textTheme.labelSmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            GlassTextButton(
                              compact: true,
                              onPressed: enabled ? _resumeMetadata : null,
                              child: const AppText('도서 정보 보충'),
                            ),
                            GlassTextButton(
                              compact: true,
                              onPressed: enabled
                                  ? () => _run(() async {
                                      final saved = await _collector.export(
                                        capture,
                                      );
                                      if (mounted) {
                                        setState(
                                          () => _message = saved
                                              ? '원본 데이터 파일을 내보냈습니다'
                                              : '내보내기를 취소했습니다',
                                        );
                                      }
                                    })
                                  : null,
                              child: const AppText('원본 데이터 내보내기'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
            if (parsed != null) ...[
              const SizedBox(height: 28),
              ArchiveSection(
                key: _previewKey,
                title: '가져오기 미리보기 · $_previewSource',
                code: 'MIGRATION / PREVIEW',
                subtitle: parsed.records.isEmpty
                    ? ''
                    : '총 ${parsed.records.length}권',
              ),
              const SizedBox(height: 14),
              ContentPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        _previewCount(context, '小说', parsed.records.length),
                        const SizedBox(width: 14),
                        _previewCount(context, '챕터 위치 확인됨', parsed.matched),
                        const SizedBox(width: 14),
                        _previewCount(context, '재시도 대기', parsed.unresolved),
                      ],
                    ),
                    const SizedBox(height: 14),
                    AppText('책장과 기록에 함께 추가하며, 더 최신인 이 기기의 읽기 위치를 유지합니다.', style: muted),
                    const SizedBox(height: 8),
                    AppText('챕터를 찾지 못한 작품은 처음부터 시작하고, 위치를 찾은 작품은 해당 챕터의 처음부터 이어서 읽습니다.', style: small),
                    const SizedBox(height: 16),
                    for (final record in parsed.records.take(6))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Row(
                          children: [
                            _cover(record, scheme),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AppText(
                                    (record['title'] as String).isEmpty
                                        ? '제목 미표기'
                                        : record['title'] as String,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.bodyMedium?.copyWith(
                                      color: scheme.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  AppText(
                                    record['ep'] as String? ??
                                        (record['chapterId'] == null
                                            ? '읽은 챕터를 찾지 못함'
                                            : '열 때 챕터를 다시 매칭'),
                                    style: textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (parsed.records.length > 6)
                      AppText(
                        '처음 6권만 표시하며, 가져오기에는 소설 ${parsed.records.length}권이 모두 포함됩니다',
                        style: small,
                      ),
                    const SizedBox(height: 8),
                    GlassTextButton(
                      key: const ValueKey('fanqie-merge'),
                      onPressed: enabled && parsed.records.isNotEmpty
                          ? _mergeLibrary
                          : null,
                      child: AppText('${parsed.records.length}권을 책장과 기록으로 가져오기'),
                    ),
                  ],
                ),
              ),
            ],
            if (_message case final message?) ...[
              const SizedBox(height: 20),
              KeyedSubtree(
                key: _messageKey,
                child: _error
                    ? FeatureError(message)
                    : ContentPanel(child: AppText(message, style: muted)),
              ),
            ],
            const SizedBox(height: 24),
            AppText(
              'Fanqie 데이터만 읽으며 계정에는 쓰지 않습니다. 웹 로그인 상태는 이 앱에 저장되며 오른쪽 위에서 로그아웃할 수 있습니다. '
              '내보낸 파일에는 로그인 정보가 포함되지 않습니다.',
              style: small,
            ),
          ],
        ),
      ),
    );
  }

  Widget _previewCount(BuildContext context, String label, int value) =>
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AppText(
              label,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                height: 1.4,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            AppText(
              '$value',
              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                height: 1.1,
                letterSpacing: -.6,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      );

  Widget _loginActions(bool enabled) => PopupMenuButton<String>(
    enabled: enabled,
    tooltip: '로그인 관리',
    onSelected: (_) => _logout(),
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'logout', child: Text('웹 로그인 종료')),
    ],
  );

  Widget _cover(Map<String, dynamic> record, ColorScheme scheme) => ClipRRect(
    borderRadius: BorderRadius.circular(5),
    child: SizedBox(
      width: 34,
      height: 46,
      child: (record['cover'] as String? ?? '').isEmpty
          ? ColoredBox(
              color: scheme.surfaceContainerHighest,
              child: Icon(
                LucideIcons.book_open,
                color: scheme.onSurfaceVariant,
                size: 18,
              ),
            )
          : Image.network(
              record['cover'] as String,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => ColoredBox(
                color: scheme.surfaceContainerHighest,
                child: Icon(
                  LucideIcons.book_open,
                  color: scheme.onSurfaceVariant,
                  size: 18,
                ),
              ),
            ),
    ),
  );

  Map<String, String> _captureSummary(FanqieLibraryCapture capture) {
    const labels = {
      'shelf_list': '책장 목록',
      'shelf_info': '책장 전체 정보',
      'history': '읽기 기록',
      'progress_list': '진행 목록',
      'progress_batch': '작품별 진행 조회',
      'folder_list': '폴더 목록',
      'folder_detail': '폴더 내용',
      'topping': '상단 고정 정보',
      'tabs': '책장 태그',
      'book_detail': '도서 상세',
    };
    return {
      for (final entry in labels.entries)
        entry.value: [
          for (final status in ['received', 'failed', 'incomplete'])
            '${{'received': '수신', 'failed': '실패', 'incomplete': '페이지 나누기가 완료되지 않았습니다'}[status]} '
                '${capture.sources.where((s) => s['resource'] == entry.key && s['status'] == status).length}',
        ].join(' / '),
    };
  }
}
