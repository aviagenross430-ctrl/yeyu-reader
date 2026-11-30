import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/band_rpk/band_rpk_service.dart';
import 'band_seed_page.dart';
import '../services/band_rpk/rpk_repack.dart';
import '../services/book_txt_export.dart' show ExportTarget, ExportWriteException;

/// 手环安装包工具：导入官方 rpk，改包名重签，另存或分享。
///
/// 手环上的快应用由「包名 + 签名」定位，两个包同名就只能留一个。内置书版本
/// 一旦覆盖安装，官方的传书入口就找不到它了；把包名改掉再重签，两个包可以
/// 同时在手环里存在，互不影响。
class BandRpkToolPage extends StatefulWidget {
  const BandRpkToolPage({super.key});

  @override
  State<BandRpkToolPage> createState() => _BandRpkToolPageState();
}

class _BandRpkToolPageState extends State<BandRpkToolPage> {
  final BandRpkService _service = BandRpkService.shared;
  final TextEditingController _packageController = TextEditingController();

  RpkSource? _source;
  RpkManifest? _manifest;
  RpkArtifact? _artifact;

  bool _rename = true;
  bool _busy = false;
  bool _packageEdited = false;
  String? _stage;
  String? _error;
  String? _packageError;

  @override
  void dispose() {
    _packageController.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() {
      _error = null;
      _artifact = null;
    });
    try {
      final picked = await _service.pick();
      if (picked == null) return;
      final manifest = _service.inspect(picked);
      if (!mounted) return;
      setState(() {
        _source = picked;
        _manifest = manifest;
        _packageEdited = false;
        _packageController.text = _defaultPackage(manifest.package);
        _packageError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    }
  }

  String _defaultPackage(String original) {
    // 官方包名一般以 .reader 收尾，加 .seed 一眼能看出是「内置书版」。
    return original.endsWith('.seed') ? original : '$original.seed';
  }

  void _onPackageChanged(String value) {
    _packageEdited = true;
    setState(() => _packageError = validatePackageName(value.trim()));
  }

  Future<void> _build() async {
    final source = _source;
    if (source == null) return;
    final target = _packageController.text.trim();
    if (_rename) {
      final error = validatePackageName(target);
      if (error != null) {
        setState(() => _packageError = error);
        return;
      }
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _artifact = null;
      _stage = _rename ? '서명 키 준비' : '설치 패키지 읽기';
    });
    try {
      final artifact = _rename
          ? await _service.build(
              source: source,
              newPackage: target,
              onStage: (stage) {
                if (mounted) setState(() => _stage = stage);
              },
            )
          : _service.passthrough(source);
      if (!mounted) return;
      setState(() {
        _artifact = artifact;
        _busy = false;
        _stage = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _stage = null;
        _error = '$error';
      });
    }
  }

  Future<void> _save() async {
    final artifact = _artifact;
    if (artifact == null) return;
    try {
      final target = await _service.saveToDownloads(artifact);
      if (!mounted) return;
      _toast(_targetMessage(target));
    } catch (error) {
      if (!mounted) return;
      _toast(error is ExportWriteException ? error.message : '$error');
    }
  }

  Future<void> _share() async {
    final artifact = _artifact;
    if (artifact == null) return;
    final ok = await _service.shareFile(artifact);
    if (!mounted) return;
    if (!ok) _toast('설치 패키지를 받을 수 있는 앱이 없습니다');
  }

  String _targetMessage(ExportTarget target) {
    if (!target.isPublic) {
      return '시스템 버전이 낮아 앱 폴더에 저장했습니다: ${target.path}';
    }
    return '다운로드 폴더에 저장했습니다: ${target.path}';
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = _source;
    final manifest = _manifest;
    return Scaffold(
      appBar: AppBar(
        title: const Text('밴드 설치 패키지 도구'),
        actions: <Widget>[
          IconButton(
            tooltip: '내장 도서 설치 패키지',
            icon: const Icon(Icons.library_add_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const BandSeedPage()),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: <Widget>[
          _intro(theme),
          const SizedBox(height: 12),
          _fileCard(theme, source, manifest),
          if (manifest != null) ...<Widget>[
            const SizedBox(height: 12),
            _renameCard(theme, manifest),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : _build,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(_rename ? Icons.auto_fix_high : Icons.inventory_2_outlined),
              label: Text(_busy
                  ? (_stage ?? '처리 중')
                  : (_rename ? '공존 버전 설치 패키지 만들기' : '원본 패키지 준비')),
            ),
          ],
          if (_error != null) ...<Widget>[
            const SizedBox(height: 12),
            _errorCard(theme, _error!),
          ],
          if (_artifact != null) ...<Widget>[
            const SizedBox(height: 12),
            _resultCard(theme, _artifact!),
          ],
        ],
      ),
    );
  }

  Widget _intro(ThemeData theme) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('두 버전을 동시에 설치할 수 있습니다', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              '밴드는 "패키지명 + 서명"으로 퀵앱을 구분하므로 같은 이름은 하나만 설치할 수 있습니다.'
              '패키지명을 바꾸고 다시 서명하면 이 패키지가 밴드에 이미 있는 예위를 덮어쓰지 않으며,'
              '두 쪽의 데이터는 각자 독립됩니다.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            Text(
              '서명은 이 기기에서 생성한 키를 사용하며, 처음에는 몇 초 기다려야 합니다.'
              '패키지명을 바꾼 버전은 휴대폰 앱과 서로 인식하지 않으므로, 책 전송과 실행에는 원래 패키지명 쪽을 써야 합니다.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fileCard(ThemeData theme, RpkSource? source, RpkManifest? manifest) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        children: <Widget>[
          ListTile(
            leading: const Icon(Icons.folder_zip_outlined),
            title: Text(source?.name ?? '설치 패키지를 아직 선택하지 않았습니다'),
            subtitle: Text(
              source == null
                  ? '밴드용 rpk 선택 (공식 패키지나 내장 도서 버전 모두 가능)'
                  : _formatSize(source.bytes.length),
            ),
            trailing: TextButton(
              onPressed: _busy ? null : _pick,
              child: Text(source == null ? '선택' : '다시 선택'),
            ),
          ),
          if (manifest != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(
                children: <Widget>[
                  _row(theme, '앱 이름', manifest.name),
                  _row(theme, '원본 패키지명', manifest.package),
                  _row(
                    theme,
                    '버전',
                    '${manifest.versionName} (${manifest.versionCode})',
                  ),
                  _row(theme, '페이지', '${manifest.pageCount}개'),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _renameCard(ThemeData theme, RpkManifest manifest) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        children: <Widget>[
          SwitchListTile(
            value: _rename,
            onChanged: _busy
                ? null
                : (value) => setState(() => _rename = value),
            title: const Text('패키지명 변경으로 공존'),
            subtitle: const Text('끄면 원본 패키지를 그대로 사용하며 다시 서명하지 않습니다'),
          ),
          if (_rename)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: TextField(
                controller: _packageController,
                enabled: !_busy,
                autocorrect: false,
                keyboardType: TextInputType.url,
                inputFormatters: <TextInputFormatter>[
                  FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_.]')),
                ],
                decoration: InputDecoration(
                  labelText: '새 패키지명',
                  helperText: '영문, 숫자, 밑줄만 사용할 수 있고 점으로 구분합니다',
                  errorText: _packageError,
                  suffixIcon: _packageEdited
                      ? IconButton(
                          tooltip: '기본값 복원',
                          icon: const Icon(Icons.restart_alt),
                          onPressed: _busy
                              ? null
                              : () => setState(() {
                                    _packageController.text =
                                        _defaultPackage(manifest.package);
                                    _packageEdited = false;
                                    _packageError = null;
                                  }),
                        )
                      : null,
                ),
                onChanged: _onPackageChanged,
              ),
            ),
        ],
      ),
    );
  }

  Widget _resultCard(ThemeData theme, RpkArtifact artifact) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('생성됨', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(artifact.fileName, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 4),
            Text(
              artifact.renamed
                  ? '${artifact.oldPackage} → ${artifact.newPackage}'
                  : '패키지명이 변경되지 않았습니다: ${artifact.newPackage}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              artifact.renamed
                  ? '파일 ${artifact.fileCount}개 · ${_formatSize(artifact.sizeBytes)}'
                  : _formatSize(artifact.sizeBytes),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _save,
                    icon: const Icon(Icons.download_outlined),
                    label: const Text('다운로드에 저장'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _share,
                    icon: const Icon(Icons.ios_share),
                    label: const Text('공유'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorCard(ThemeData theme, String message) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(Icons.error_outline, color: theme.colorScheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(ThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 64,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(value, style: theme.textTheme.bodySmall),
          ),
        ],
      ),
    );
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
