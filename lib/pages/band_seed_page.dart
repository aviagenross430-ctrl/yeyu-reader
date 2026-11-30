import 'dart:async';

import 'package:flutter/material.dart';

import '../services/band_rpk/band_rpk_service.dart';
import '../services/band_rpk/rpk_repack.dart';
import '../services/band_seed/seed_books.dart';
import '../services/band_seed/seed_injector.dart';
import '../services/book_txt_export.dart' show ExportTarget, ExportWriteException;
import '../services/imported_book_store.dart';

/// 内置书安装包：把书架里的本地书塞进手环 rpk，装完打开就有书。
///
/// 任意手环 rpk 都行，官方正式包也可以：出包时把原入口（app.js / app.jsc）删掉，
/// 换成一个手写的明文入口，书数据内联在里面，页面字节码一个字节不动。
/// 写入发生在手环首次启动、首帧渲染之后，已写过的不会重复写。
class BandSeedPage extends StatefulWidget {
  const BandSeedPage({super.key, this.store, this.service});

  /// 测试注入用；缺省走真实实现。
  final ImportedBookStore? store;
  final BandRpkService? service;

  @override
  State<BandSeedPage> createState() => _BandSeedPageState();
}

class _BandSeedPageState extends State<BandSeedPage> {
  late final ImportedBookStore _store = widget.store ?? ImportedBookStore.instance;
  late final BandRpkService _service = widget.service ?? BandRpkService.shared;
  final TextEditingController _packageController = TextEditingController();

  RpkSource? _source;
  RpkManifest? _manifest;
  SeedEntryKind _entryKind = SeedEntryKind.unknown;

  List<ImportedBook> _books = const <ImportedBook>[];
  final Set<String> _selected = <String>{};
  bool _loadingBooks = true;
  String? _booksError;

  bool _rename = true;
  bool _busy = false;
  String? _stage;
  String? _error;
  String? _packageError;
  RpkArtifact? _artifact;

  @override
  void initState() {
    super.initState();
    unawaited(_loadBooks());
  }

  @override
  void dispose() {
    _packageController.dispose();
    super.dispose();
  }

  Future<void> _loadBooks() async {
    try {
      final books = await _store.books();
      if (!mounted) return;
      setState(() {
        _books = books;
        _loadingBooks = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _booksError = '$error';
        _loadingBooks = false;
      });
    }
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
      final kind = detectEntryKind(rpkEntryNames(picked.bytes));
      if (!mounted) return;
      setState(() {
        _source = picked;
        _manifest = manifest;
        _entryKind = kind;
        _packageController.text = _defaultPackage(manifest.package);
        _packageError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = error is FormatException ? error.message : '$error');
    }
  }

  String _defaultPackage(String original) {
    if (original.isEmpty) return 'com.yeyu.reader.seed';
    return original.endsWith('.seed') ? original : '$original.seed';
  }

  void _toggle(String bookId, bool selected) {
    setState(() {
      _artifact = null;
      if (selected) {
        _selected.add(bookId);
      } else {
        _selected.remove(bookId);
      }
    });
  }

  Future<void> _build() async {
    final source = _source;
    if (source == null) return;
    if (_selected.isEmpty) {
      _toast('먼저 책을 한 권 이상 선택하세요');
      return;
    }
    final target = _rename ? _packageController.text.trim() : null;
    if (_rename) {
      final problem = validatePackageName(target!);
      if (problem != null) {
        setState(() => _packageError = problem);
        return;
      }
    }
    setState(() {
      _busy = true;
      _error = null;
      _packageError = null;
      _artifact = null;
      _stage = '원고 읽기';
    });
    try {
      final chosen = _books.where((b) => _selected.contains(b.id)).toList();
      final sources = <SeedSourceBook>[];
      for (var i = 0; i < chosen.length; i++) {
        final book = chosen[i];
        if (mounted) {
          setState(() => _stage = '《${book.title}》 읽는 중 (${i + 1}/${chosen.length})');
        }
        final chapters = <SeedSourceChapter>[];
        for (final chapter in book.chapters) {
          final text = await _store.chapterText(book.id, chapter.itemId);
          chapters.add(SeedSourceChapter(title: chapter.title, text: text));
        }
        sources.add(SeedSourceBook(
          title: book.title,
          author: book.author,
          chapters: chapters,
        ));
      }
      if (!mounted) return;
      final artifact = await _service.buildSeeded(
        source: source,
        books: sources,
        newPackage: target,
        onStage: (stage) {
          if (mounted) setState(() => _stage = stage);
        },
      );
      if (!mounted) return;
      setState(() {
        _artifact = artifact;
        _busy = false;
        _stage = null;
      });
    } on SeedInjectException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.detail;
        _busy = false;
        _stage = null;
      });
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _busy = false;
        _stage = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _busy = false;
        _stage = null;
      });
    }
  }

  Future<void> _save() async {
    final artifact = _artifact;
    if (artifact == null) return;
    try {
      final target = await _service.saveToDownloads(artifact);
      if (!mounted) return;
      _toast('${_describe(target)}에 저장했습니다');
    } on ExportWriteException catch (error) {
      if (!mounted) return;
      _toast(error.message);
    }
  }

  Future<void> _share() async {
    final artifact = _artifact;
    if (artifact == null) return;
    final ok = await _service.shareFile(artifact);
    if (!mounted || ok) return;
    _toast('사용할 수 있는 공유 대상이 없습니다');
  }

  String _describe(ExportTarget target) =>
      target.isPublic ? '다운로드 폴더: ${target.path}' : target.path;

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final manifest = _manifest;
    return Scaffold(
      appBar: AppBar(title: const Text('내장 도서 설치 패키지')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: <Widget>[
          _intro(theme),
          const SizedBox(height: 12),
          _fileCard(theme),
          if (_entryKind == SeedEntryKind.bytecode) ...<Widget>[
            const SizedBox(height: 12),
            _notice(
              theme,
              Icons.swap_horiz,
              '진입점은 컴파일된 app.jsc입니다',
              '괜찮습니다. 패키지를 만들 때 app.jsc를 도서 데이터가 들어간 평문 진입점으로 바꾸고 페이지 바이트코드는 그대로 두므로,'
              '책장, 읽기, 설정은 모두 그대로입니다.',
            ),
          ],
          const SizedBox(height: 12),
          _booksCard(theme),
          if (manifest != null) ...<Widget>[
            const SizedBox(height: 12),
            _renameCard(theme, manifest),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy || _entryKind == SeedEntryKind.unknown
                  ? null
                  : _build,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.playlist_add_check),
              label: Text(_busy ? (_stage ?? '처리 중') : '내장 도서 설치 패키지 만들기'),
            ),
          ],
          if (_error != null) ...<Widget>[
            const SizedBox(height: 12),
            _notice(theme, Icons.error_outline, '생성하지 못했습니다', _error!),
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
            Text('설치 후 열면 바로 책이 있습니다', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              '로컬 책을 밴드 설치 패키지에 넣으면 설치 후 처음 열 때 자동으로 기록되므로,'
              '다시 휴대폰에서 책을 전송할 필요가 없습니다. 이미 있는 책은 덮어쓰지 않습니다.',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 8),
            Text(
              '공식 패키지에도 넣을 수 있습니다. 진입점을 내장 도서 진입점으로 바꾸며 페이지는 그대로입니다.'
              '대신 책 전송 경로가 없어서 책은 패키지를 다시 만들어 설치해야만 바꿀 수 있습니다. 패키지 하나당 14만 자 이내를 권장하며, 더 많으면 밴드 메모리가 부족해집니다.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fileCard(ThemeData theme) {
    final source = _source;
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        children: <Widget>[
          ListTile(
            leading: const Icon(Icons.folder_zip_outlined),
            title: Text(source?.name ?? '기본 패키지를 아직 선택하지 않았습니다'),
            subtitle: Text(
              source == null
                  ? '밴드용 rpk 선택 (공식 패키지도 가능)'
                  : '진입점: ${_entryKind == SeedEntryKind.plainJs ? 'app.js 평문' : 'app.jsc 바이트코드'}, 패키지 생성 시 교체',
            ),
            trailing: TextButton(
              onPressed: _busy ? null : _pick,
              child: Text(source == null ? '선택' : '바꾸기'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _booksCard(ThemeData theme) {
    if (_loadingBooks) {
      return Card(
        elevation: 0,
        color: theme.colorScheme.surfaceContainerLow,
        child: const Padding(
          padding: EdgeInsets.all(20),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (_booksError != null) {
      return _notice(theme, Icons.error_outline, '로컬 책을 읽을 수 없습니다', _booksError!);
    }
    if (_books.isEmpty) {
      return _notice(
        theme,
        Icons.library_books_outlined,
        '책장에 로컬 책이 아직 없습니다',
        '내장 도서는 로컬에서 가져온 책(TXT / EPUB)만 패키지에 넣습니다. 먼저 책장에서 가져온 뒤 돌아와서 설치 패키지를 만드세요.',
      );
    }
    final chapters = _selected
        .map((id) => _books.firstWhere((b) => b.id == id))
        .fold<int>(0, (sum, book) => sum + book.chapters.length);
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        children: <Widget>[
          ListTile(
            leading: const Icon(Icons.library_books_outlined),
            title: const Text('패키지에 넣을 책 선택'),
            subtitle: Text(_selected.isEmpty
                ? '선택 가능 ${_books.length}권'
                : '${_selected.length}권 선택 / $chapters 챕터'),
          ),
          for (final book in _books)
            CheckboxListTile(
              value: _selected.contains(book.id),
              onChanged: _busy
                  ? null
                  : (value) => _toggle(book.id, value ?? false),
              title: Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                '${book.author.isEmpty ? '작자 미상' : book.author} · ${book.chapters.length} 챕터',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              dense: true,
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
            title: const Text('패키지명 변경으로 원본과 공존'),
            subtitle: const Text('변경하지 않으면 밴드의 원본 예위를 덮어쓰게 됩니다'),
          ),
          if (_rename)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: TextField(
                controller: _packageController,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: '패키지명',
                  errorText: _packageError,
                  helperText: '기본값은 원본 패키지명 뒤에 .seed를 붙입니다',
                ),
                onChanged: (value) {
                  final problem = validatePackageName(value.trim());
                  setState(() => _packageError = problem);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _resultCard(ThemeData theme, RpkArtifact artifact) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.check_circle_outline, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('패키징 완료', style: theme.textTheme.titleMedium),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _row(theme, '파일', artifact.fileName),
            _row(theme, '크기', _formatSize(artifact.sizeBytes)),
            _row(theme, '패키지명', artifact.renamed
                ? '${artifact.oldPackage} → ${artifact.newPackage}'
                : artifact.newPackage),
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
                  child: OutlinedButton.icon(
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

  Widget _notice(
    ThemeData theme,
    IconData icon,
    String title,
    String body,
  ) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(icon, color: theme.colorScheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    body,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(ThemeData theme, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 56,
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

  static String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
