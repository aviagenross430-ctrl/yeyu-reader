import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/band_book/band_auto_connect.dart';
import '../services/band_book/band_book_catalog.dart';
import '../services/band_book/band_book_remote.dart';
import '../services/band_book/band_book_transfer.dart';
import '../services/band_book/band_book_link.dart';
import '../services/band_direct/band_direct_adapters.dart';
import '../services/band_direct/band_direct_authkey.dart';
import '../services/band_direct/band_direct_bridge.dart';
import '../services/band_direct/band_direct_key_store.dart';
import '../services/band_book/band_reading_sync.dart';
import '../services/book_update_service.dart';
import '../theme/md3.dart';
import 'band_rpk_tool_page.dart';
import 'band_transfer_page.dart';

/// 设置项键：连上手环后是否自动同步一次阅读数据。
const String _autoSyncKey = 'band_book_auto_sync';

/// 手环传书：设备、存储、书单、传书、阅读数据双向同步。
class BandBookPage extends StatefulWidget {
  const BandBookPage({super.key, this.focus});

  /// 从书籍详情页「一键传书」进来时带上的条目：页面打开后自动连接并开始传。
  final BandBookEntry? focus;

  @override
  State<BandBookPage> createState() => _BandBookPageState();
}

class _BandBookPageState extends State<BandBookPage> {
  final BandBookTransfer _transfer = BandBookTransfer.shared;
  late final BandBookRemote _remote = BandBookRemote(_transfer);
  late final BandReadingSync _sync = BandReadingSync(_remote);

  final Map<String, BandBookStatus> _bandStatus = <String, BandBookStatus>{};
  final Map<String, BandReadingData> _bandReading = <String, BandReadingData>{};

  List<BandBookEntry> _books = const <BandBookEntry>[];
  BandStorageInfo _storage = BandStorageInfo.empty;

  bool _loading = true;
  bool _autoStarted = false;
  bool _connecting = false;
  bool _autoSync = true;
  bool _autoConnect = true;
  bool _syncing = false;
  bool _probingAll = false;
  bool _storageLoading = false;
  BandConnectionMode _connectionMode = BandConnectionMode.xiaomi;
  bool _directScanning = false;
  List<BandDirectDevice> _directDevices = const <BandDirectDevice>[];
  bool _directConnecting = false;
  String? _directConnectedAddress;
  String? _directTransport;
  String? _directDiagnostic;
  List<dynamic> _directServices = const <dynamic>[];
  StreamSubscription<Map<String, dynamic>>? _directEventSubscription;
  final TextEditingController _directAuthKey = TextEditingController();
  bool _directRememberKey = true;
  bool _directAuthenticated = false;
  BandDirectBridge? _directBridgeInstance;
  BandDirectKeyStore? _directKeyStoreInstance;
  String? _pushing;
  String? _probing;
  String? _syncHint;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    unawaited(_loadPrefs());
    _transfer.addListener(_onTransferChanged);
    _directEventSubscription = BandBookLink().directEvents.listen(_onDirectEvent, onError: (_) {});
  }

  @override
  void dispose() {
    _transfer.removeListener(_onTransferChanged);
    _directEventSubscription?.cancel();
    final bridge = _directBridgeInstance;
    if (bridge != null) unawaited(bridge.close());
    _directAuthKey.dispose();
    super.dispose();
  }

  /// 처음 쓸 때 만든다. 직접 연결을 쓰지 않는 사용자의 화면에는 아무 영향이 없다.
  BandDirectBridge get _directBridge => _directBridgeInstance ??= BandDirectBridge(
        transport: BandBookLinkTransport(),
        engine: const RustBandDirectEngine(),
        onLinkLost: _onDirectLinkLost,
      );

  BandDirectKeyStore get _directKeyStore => _directKeyStoreInstance ??= BandDirectKeyStore();

  void _onDirectLinkLost() {
    if (!mounted) return;
    setState(() {
      _directAuthenticated = false;
      _directConnectedAddress = null;
      _directTransport = null;
      _directServices = const <dynamic>[];
      _directDiagnostic = '시계와의 연결이 끊어졌습니다. 다시 연결해 주세요.';
    });
  }

  void _onDirectEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    final type = event['type']?.toString();
    if (type == 'disconnected' || type == 'transportError') {
      setState(() {
        _directAuthenticated = false;
        _directConnectedAddress = null;
        _directTransport = null;
        _directServices = const <dynamic>[];
        _directDiagnostic = type == 'transportError'
            ? '직접 연결 오류: ${event['message'] ?? '알 수 없는 오류'}'
            : '워치와의 직접 연결이 종료되었습니다.';
      });
    }
  }

  void _onTransferChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadPrefs() async {
    final sp = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _autoSync = sp.getBool(_autoSyncKey) ?? true;
    });
    try {
      _connectionMode = await BandBookLink().getConnectionMode();
    } catch (_) {}
    _autoConnect = await BandAutoConnect.instance.enabled();
    if (mounted) setState(() {});
  }

  Future<void> _setAutoSync(bool value) async {
    setState(() => _autoSync = value);
    final sp = await SharedPreferences.getInstance();
    await sp.setBool(_autoSyncKey, value);
  }

  Future<void> _setAutoConnect(bool value) async {
    if (value && _connectionMode == BandConnectionMode.direct) {
      md3ShowSnackBar(context, 'Direct Bluetooth 인증 통합 전까지 자동 연결은 Xiaomi SDK 모드에서만 사용할 수 있습니다');
      return;
    }
    setState(() => _autoConnect = value);
    await BandAutoConnect.instance.setEnabled(value);
  }

  Future<void> _setConnectionMode(BandConnectionMode mode) async {
    if (_connected || _connecting || _directConnectedAddress != null) {
      md3ShowSnackBar(context, '연결을 해제한 뒤 연결 방식을 변경해 주세요');
      return;
    }
    try {
      await BandBookLink().setConnectionMode(mode);
      if (mode == BandConnectionMode.direct && _autoConnect) {
        await BandAutoConnect.instance.setEnabled(false);
      }
      if (!mounted) return;
      setState(() {
        _connectionMode = mode;
        if (mode == BandConnectionMode.direct) _autoConnect = false;
      });
      md3ShowSnackBar(
        context,
        mode == BandConnectionMode.xiaomi
            ? 'Xiaomi SDK 연결을 선택했습니다'
            : '직접 연결 진단 모드를 선택했습니다. 인증 통합 전까지 전송은 Xiaomi SDK 모드에서만 가능합니다.',
      );
    } catch (error) {
      if (mounted) md3ShowSnackBar(context, '연결 방식 변경 실패: $error');
    }
  }

  Future<void> _scanDirectDevices() async {
    setState(() => _directScanning = true);
    try {
      final devices = await BandBookLink().scanDirectDevices();
      if (!mounted) return;
      setState(() => _directDevices = devices);
      md3ShowSnackBar(context, devices.isEmpty ? '주변 BLE 기기를 찾지 못했습니다' : '${devices.length}개 BLE 기기를 찾았습니다');
    } catch (error) {
      if (mounted) md3ShowSnackBar(context, 'BLE 검색 실패: $error');
    } finally {
      if (mounted) setState(() => _directScanning = false);
    }
  }

  /// AuthKey가 있으면(입력했거나 이 기기에 저장돼 있으면) 전송 연결 뒤 Xiaomi 인증까지 진행하고,
  /// 없으면 예전처럼 전송 계층과 서비스 구조만 확인한다.
  Future<void> _connectDirectDevice(BandDirectDevice device, String transport) async {
    if (_directConnecting) return;
    final typed = _directAuthKey.text.trim();
    String? stored;
    if (typed.isEmpty) {
      try {
        stored = await _directKeyStore.read(device.address);
      } catch (_) {}
    }
    final keyInput = typed.isNotEmpty ? typed : (stored ?? '');
    if (keyInput.isEmpty) {
      await _connectDirectDiagnostics(device, transport);
      return;
    }
    if (!mounted) return;
    setState(() {
      _directConnecting = true;
      _directAuthenticated = false;
      _directDiagnostic = null;
    });
    try {
      final result = await _directBridge.authenticate(
        device: device,
        transportKind: transport,
        authKeyInput: keyInput,
      );
      if (!mounted) return;
      if (result.ok) {
        final normalized = normalizeAuthKey(keyInput);
        if (typed.isNotEmpty && _directRememberKey && normalized != null) {
          try {
            await _directKeyStore.save(device.address, normalized);
          } catch (_) {
            if (mounted) md3ShowSnackBar(context, 'AuthKey를 저장하지 못했습니다. 다음에는 다시 입력해야 합니다.');
          }
        }
        if (!mounted) return;
        setState(() {
          _directAuthenticated = true;
          _directConnectedAddress = device.address;
          _directTransport = transport;
          _directServices = const <dynamic>[];
          _directDiagnostic = typed.isEmpty ? '저장된 AuthKey로 인증했습니다.' : result.userMessage;
        });
        md3ShowSnackBar(context, result.userMessage);
      } else {
        setState(() {
          _directAuthenticated = false;
          _directConnectedAddress = null;
          _directTransport = null;
          _directServices = const <dynamic>[];
          _directDiagnostic = result.userMessage;
        });
        md3ShowSnackBar(context, result.userMessage);
      }
    } catch (error) {
      if (mounted) md3ShowSnackBar(context, '직접 연결 실패: $error');
    } finally {
      if (mounted) setState(() => _directConnecting = false);
    }
  }

  Future<void> _connectDirectDiagnostics(BandDirectDevice device, String transport) async {
    if (_directConnecting) return;
    setState(() {
      _directConnecting = true;
      _directDiagnostic = null;
    });
    try {
      final connection = await BandBookLink().connectDirectDevice(device, transport: transport);
      if (!mounted) return;
      setState(() {
        _directConnectedAddress = connection.address;
        _directTransport = connection.transport;
        _directServices = connection.services;
        _directDiagnostic = connection.note;
      });
      md3ShowSnackBar(context, connection.protocolMatched
          ? 'Xiaomi GATT 특성 구조를 확인했습니다. 인증은 아직 필요합니다.'
          : '전송 계층 연결 성공. Xiaomi 인증은 아직 완료되지 않았습니다.');
    } catch (error) {
      if (mounted) md3ShowSnackBar(context, '직접 연결 실패: $error');
    } finally {
      if (mounted) setState(() => _directConnecting = false);
    }
  }

  Future<void> _disconnectDirectDevice() async {
    try {
      await _directBridge.close();
      await BandBookLink().disconnectDirectDevice();
      if (!mounted) return;
      setState(() {
        _directAuthenticated = false;
        _directConnectedAddress = null;
        _directTransport = null;
        _directServices = const <dynamic>[];
        _directDiagnostic = '직접 연결을 해제했습니다.';
      });
    } catch (error) {
      if (mounted) md3ShowSnackBar(context, '직접 연결 해제 실패: $error');
    }
  }

  Future<void> _load() async {
    try {
      final catalog = BandBookCatalog();
      final books = await catalog.load();
      if (!mounted) return;
      final focus = widget.focus;
      setState(() {
        _books = focus != null && !books.any((b) => b.id == focus.id)
            ? [focus, ...books]
            : books;
        _loading = false;
      });
      if (focus != null) unawaited(_autoStart());
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      md3ShowSnackBar(context, '도서 목록 읽기 실패: $error');
    }
  }

  bool get _connected => _transfer.state.connected;

  /// 详情页一键传书：连上就传，不额外跑阅读数据同步，避免抢时间。
  Future<void> _autoStart() async {
    final entry = widget.focus;
    if (entry == null || _autoStarted) return;
    _autoStarted = true;
    if (!_connected) await _connect(syncAfter: false);
    if (!mounted || !_connected) return;
    await _refreshDevice();
    if (!mounted || !_connected) return;
    await _push(entry);
  }

  Future<void> _connect({bool syncAfter = true}) async {
    setState(() => _connecting = true);
    await _transfer.connect(reuse: true);
    if (!mounted) return;
    setState(() => _connecting = false);

    final state = _transfer.state;
    if (!state.connected) {
      if (state.error != null) md3ShowSnackBar(context, state.error!);
      return;
    }
    await _refreshDevice();
    if (syncAfter && _autoSync) await _syncAll(silent: true);
  }

  Future<void> _disconnect() async {
    await _transfer.disconnect();
    if (!mounted) return;
    setState(() {
      _bandStatus.clear();
      _bandReading.clear();
      _storage = BandStorageInfo.empty;
    });
  }

  /// 连接后拉一次设备侧全量状态：存储 + 每本书的章节/进度/时长。
  Future<void> _refreshDevice() async {
    setState(() => _storageLoading = true);
    BandStorageInfo storage = BandStorageInfo.empty;
    try {
      // 外层 15s 硬超时 + catch-all：任何异常都不允许把「读取中」永久挂住。
      storage = await _remote
          .storage()
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      storage = BandStorageInfo.empty;
    }
    if (!mounted) return;
    setState(() {
      _storage = storage;
      _storageLoading = false;
    });
    await _probeAll();
  }

  Future<void> _probeAll() async {
    if (_probingAll || !_connected) return;
    setState(() => _probingAll = true);
    for (final entry in _books) {
      if (!mounted || !_connected) break;
      await _probe(entry, silent: true);
    }
    if (mounted) setState(() => _probingAll = false);
  }

  Future<void> _probe(BandBookEntry entry, {bool silent = false}) async {
    if (!_connected) return;
    setState(() => _probing = entry.id);
    try {
      final status = await _remote.status(entry.title);
      final reading = await _remote.readingData(entry.title);
      if (!mounted) return;
      setState(() {
        _bandStatus[entry.id] = status;
        _bandReading[entry.id] = reading;
      });
    } finally {
      if (mounted) setState(() => _probing = null);
    }
    if (!silent && mounted) {
      md3ShowSnackBar(context, '${entry.title}: 밴드 상태를 새로고침했습니다');
    }
  }

  /// 传书入口：先看手环上已有多少章，再决定增量还是整本。
  Future<void> _push(BandBookEntry entry) async {
    if (!_connected) {
      md3ShowSnackBar(context, '먼저 밴드를 연결하세요');
      return;
    }
    if (_pushing != null || _transfer.state.busy) return;

    // 「更新部分」先落到手机：网络目录比缓存目录新时先把新章节补进本地
    // （目录随之刷新），再走缺章增量传书，手环才能拿到更新的章节。
    // 更新检查失败（离线）不阻塞传书——局域网连手环不需要互联网。
    try {
      final info = await BookUpdateService().check(
        entry.id,
        title: entry.title,
      );
      if (!mounted) return;
      if (info.hasPending) {
        final choice = await _askUpdateFirst(info);
        if (!mounted || choice == null) return;
        if (choice == _UpdateFirstChoice.download) {
          setState(() => _pushing = entry.id);
          try {
            await BookUpdateService().downloadPending(info);
          } finally {
            if (mounted) setState(() => _pushing = null);
          }
          // 目录刷新后重取条目：loadChapter 闭包绑定的是旧目录下标。
          await _load();
          if (!mounted) return;
          entry =
              _books.where((b) => b.id == entry.id).firstOrNull ?? entry;
        }
      }
    } catch (_) {
      // 保持原条目继续传书。
    }

    final status =
        _bandStatus[entry.id] ?? await _remote.status(entry.title);
    if (!mounted) return;
    _bandStatus[entry.id] = status;
    final missing = status.missingFrom(entry.chapters.length);
    List<int>? chapters;

    if (status.syncedChapters.isNotEmpty) {
      if (missing.isEmpty) {
        md3ShowSnackBar(context, '밴드에 이미 최신 상태라 다시 전송할 필요가 없습니다');
        return;
      }
      final choice = await _askIncrement(
        title: entry.title,
        synced: status.syncedChapters.length,
        missing: missing.length,
        total: entry.chapters.length,
      );
      if (choice == null) return;
      if (choice == _PushChoice.increment) chapters = missing;
    }

    setState(() => _pushing = entry.id);
    try {
      final ok = await _transfer.sendBook(
        title: entry.title,
        chapterTitles: entry.chapterTitles,
        loadChapter: entry.loadChapter,
        chapters: chapters,
        totalChapters: entry.chapters.length,
        author: entry.author,
      );
      if (!mounted) return;
      if (ok) {
        await _probe(entry, silent: true);
        if (!mounted) return;
        md3ShowSnackBar(context, '${entry.title}: ${chapters == null ? '전체' : '누락 챕터'} 전송 완료');
      } else {
        md3ShowSnackBar(context, _transfer.state.error ?? '전송 실패');
      }
    } finally {
      if (mounted) setState(() => _pushing = null);
    }
  }

  Future<void> _cancelPush() => _transfer.cancel();

  /// 打开独立传输页（多选书目 / 设置 / 实时进度），返回后刷新手环状态。
  Future<void> _openTransferPage() async {
    await Navigator.push<void>(
      context,
      Md3SharedAxisPageRoute(
        builder: (_) => BandTransferPage(
          initialSelection: _books,
          initialBandStatus: _bandStatus,
        ),
      ),
    );
    if (!mounted) return;
    if (_connected) unawaited(_probeAll());
  }

  Future<void> _deleteOnBand(BandBookEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: const RoundedRectangleBorder(borderRadius: Md3Shape.extraLargeRadius),
        title: const Text('밴드 사본 삭제'),
        content: Text('밴드에서 《${entry.title}》의 모든 챕터, 표지, 읽기 진행 기록을 삭제합니다. 휴대폰에는 영향이 없습니다.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!mounted) return;
    final ok = await _remote.deleteBook(entry.title);
    if (!mounted) return;
    if (ok) {
      setState(() {
        _bandStatus[entry.id] = BandBookStatus.empty;
        _bandReading.remove(entry.id);
      });
      md3ShowSnackBar(context, '밴드에서 《${entry.title}》을(를) 삭제했습니다');
    } else {
      md3ShowSnackBar(context, '삭제에 실패했습니다. 다시 시도하세요');
    }
  }

  Future<void> _syncOne(BandBookEntry entry) async {
    if (!_connected || _syncing) return;
    setState(() {
      _syncing = true;
      _syncHint = '《${entry.title}》 동기화 중…';
    });
    final outcome = await _sync.syncBook(
      title: entry.title,
      bookId: entry.id,
      chapterCount: entry.chapters.length,
      item: entry.toMediaItem(),
    );
    if (!mounted) return;
    setState(() {
      _syncing = false;
      _syncHint = null;
    });
    await _probe(entry, silent: true);
    if (!mounted) return;
    md3ShowSnackBar(context, outcome.summary);
  }

  Future<void> _syncAll({bool silent = false}) async {
    if (!_connected || _syncing) return;
    final targets = [
      for (final entry in _books)
        BandSyncTarget(
          title: entry.title,
          bookId: entry.id,
          chapterCount: entry.chapters.length,
          item: entry.toMediaItem(),
        ),
    ];
    if (targets.isEmpty) return;

    setState(() {
      _syncing = true;
      _syncHint = '읽기 데이터 동기화 0/${targets.length}';
    });

    final results = await _sync.syncAll(
      targets,
      onProgress: (done, total, outcome) {
        if (!mounted) return;
        setState(() => _syncHint = '읽기 데이터 동기화 $done/$total · ${outcome.title}');
      },
    );

    if (!mounted) return;
    setState(() {
      _syncing = false;
      _syncHint = null;
    });
    await _probeAll();
    if (!mounted || silent) return;

    final touched = results.where((r) => r.chapterIndex != null).length;
    final seconds = results.fold<int>(0, (sum, r) => sum + r.secondsMerged);
    final minutes = (seconds / 60).round();
    md3ShowSnackBar(
      context,
      minutes > 0 ? '$touched권 동기화, $minutes분 반영' : '$touched권 동기화됨',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = _transfer.state;

    return Scaffold(
      appBar: AppBar(
        title: const Text('밴드 책 전송'),
        actions: [
          IconButton(
            tooltip: '설치 패키지 도구',
            icon: const Icon(Icons.inventory_2_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const BandRpkToolPage()),
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () async {
                await _load();
                if (_connected) await _refreshDevice();
              },
              child: ListView(
                padding: const EdgeInsets.fromLTRB(
                  Md3Dimens.compactMargin,
                  Md3Dimens.gutter,
                  Md3Dimens.compactMargin,
                  Md3Dimens.compactMargin + 24,
                ),
                children: [
                  _DeviceCard(
                    state: state,
                    storage: _storage,
                    storageLoading: _storageLoading,
                    connecting: _connecting,
                    onConnect: () => _connect(),
                    onDisconnect: _disconnect,
                    onRefresh: _refreshDevice,
                  ),
                  const SizedBox(height: Md3Dimens.gutter),
                  _ConnectionModeCard(
                    mode: _connectionMode,
                    scanning: _directScanning,
                    devices: _directDevices,
                    connecting: _directConnecting,
                    connectedAddress: _directConnectedAddress,
                    connectedTransport: _directTransport,
                    diagnostic: _directDiagnostic,
                    services: _directServices,
                    authKeyController: _directAuthKey,
                    rememberKey: _directRememberKey,
                    authenticated: _directAuthenticated,
                    onRememberKeyChanged: (value) => setState(() => _directRememberKey = value),
                    onModeChanged: _setConnectionMode,
                    onScan: _scanDirectDevices,
                    onConnect: _connectDirectDevice,
                    onDisconnect: _disconnectDirectDevice,
                  ),
                  const SizedBox(height: Md3Dimens.gutter * 2),
                  _SyncCard(
                    autoSync: _autoSync,
                    autoConnect: _autoConnect,
                    syncing: _syncing,
                    hint: _syncHint,
                    connected: _connected,
                    onAutoSyncChanged: _setAutoSync,
                    onAutoConnectChanged: _setAutoConnect,
                    onSyncAll: () => _syncAll(),
                  ),
                  const SizedBox(height: Md3Dimens.gutter * 2),
                  Card.outlined(
                    margin: EdgeInsets.zero,
                    child: ListTile(
                      leading: const Icon(Icons.swap_vert_circle_outlined),
                      title: const Text('책 전송 화면'),
                      subtitle: const Text('도서 다중 선택, 전송 설정, 실시간 진행 상황'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _openTransferPage,
                    ),
                  ),
                  if (state.busy) ...[
                    const SizedBox(height: Md3Dimens.gutter * 2),
                    _TransferCard(
                      state: state,
                      onCancel: _cancelPush,
                      onView: _openTransferPage,
                    ),
                  ],
                  const SizedBox(height: Md3Dimens.gutter * 2),
                  md3SectionHeader(
                    context,
                    '전송 가능한 도서',
                    trailing: Text(
                      '${_books.length}권',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(height: Md3Dimens.gutter),
                  if (_books.isEmpty)
                    _EmptyHint(
                      text: '전송할 수 있는 책이 아직 없습니다.\n먼저 소설 상세 화면에서 챕터를 다운로드하거나 로컬 TXT / EPUB을 가져오세요.',
                    )
                  else
                    for (final entry in _books)
                      Padding(
                        padding: const EdgeInsets.only(bottom: Md3Dimens.gutter * 2),
                        child: _BookCard(
                          entry: entry,
                          status: _bandStatus[entry.id],
                          reading: _bandReading[entry.id],
                          connected: _connected,
                          probing:
                              _probing == entry.id ||
                              (_probingAll && !_bandStatus.containsKey(entry.id)),
                          pushing: _pushing == entry.id,
                          busy: state.busy,
                          onPush: () => _push(entry),
                          onSync: () => _syncOne(entry),
                          onRefresh: () => _probe(entry),
                          onDelete: () => _deleteOnBand(entry),
                        ),
                      ),
                  const SizedBox(height: Md3Dimens.gutter),
                  _Footnote(connected: _connected),
                ],
              ),
            ),
    );
  }

  /// 传书前发现网络目录有新章节：先补到手机再传，还是只传手上现有的。
  Future<_UpdateFirstChoice?> _askUpdateFirst(BookUpdateInfo info) {
    return md3ShowModalSheet<_UpdateFirstChoice>(
      context: context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              Md3Dimens.compactMargin,
              0,
              Md3Dimens.compactMargin,
              Md3Dimens.compactMargin,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '《${info.title}》은(는) ${info.pending.length}개 챕터가 아직 휴대폰에 없습니다'
                  '${info.fresh.isNotEmpty ? '(새 업데이트 ${info.fresh.length} 챕터)' : ''}',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  '먼저 휴대폰에 다운로드한 뒤 전송해야 밴드가 이 챕터들을 받을 수 있습니다. '
                  '건너뛰면 밴드에 없는 기존 챕터만 전송합니다.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () =>
                      Navigator.pop(sheetContext, _UpdateFirstChoice.download),
                  icon: const Icon(Icons.download_for_offline_outlined),
                  label: Text('${info.pending.length}개 챕터를 다운로드하고 밴드로 전송'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () =>
                      Navigator.pop(sheetContext, _UpdateFirstChoice.skip),
                  icon: const Icon(Icons.skip_next),
                  label: const Text('업데이트 건너뛰고 기존 챕터만 전송'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<_PushChoice?> _askIncrement({
    required String title,
    required int synced,
    required int missing,
    required int total,
  }) {
    return md3ShowModalSheet<_PushChoice>(
      context: context,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              Md3Dimens.compactMargin,
              0,
              Md3Dimens.compactMargin,
              Md3Dimens.compactMargin,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('《$title》', style: theme.textTheme.titleLarge),
                const SizedBox(height: Md3Dimens.gutter),
                Text(
                  '밴드에 $synced/$total 챕터가 있고 $missing 챕터가 없습니다.',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: Md3Dimens.gutter * 2),
                FilledButton.icon(
                  onPressed: () =>
                      Navigator.pop(sheetContext, _PushChoice.increment),
                  icon: const Icon(Icons.playlist_add_check),
                  label: Text('없는 $missing 챕터만 보충'),
                ),
                const SizedBox(height: Md3Dimens.gutter),
                OutlinedButton.icon(
                  onPressed: () =>
                      Navigator.pop(sheetContext, _PushChoice.full),
                  icon: const Icon(Icons.refresh),
                  label: const Text('전체 다시 전송'),
                ),
                const SizedBox(height: Md3Dimens.gutter),
                TextButton(
                  onPressed: () => Navigator.pop(sheetContext),
                  child: const Text('취소'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

enum _PushChoice { increment, full }

/// 传书前发现网络目录有新章节时，用户对「先补到手机」的选择。
enum _UpdateFirstChoice { download, skip }

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({
    required this.state,
    required this.storage,
    required this.storageLoading,
    required this.connecting,
    required this.onConnect,
    required this.onDisconnect,
    required this.onRefresh,
  });

  final BandTransferState state;
  final BandStorageInfo storage;
  final bool storageLoading;
  final bool connecting;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final connected = state.connected;
    final device = state.device;

    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(Md3Dimens.compactMargin),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: connected
                        ? scheme.primaryContainer
                        : scheme.surfaceContainerHighest,
                    borderRadius: Md3Shape.mediumRadius,
                  ),
                  child: Icon(
                    Icons.watch,
                    color: connected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: Md3Dimens.compactMargin),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        device?.name ?? '샤오미 스마트밴드',
                        style: theme.textTheme.titleMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        connected
                            ? '연결됨${state.bandVersion != null ? ' · 펌웨어 ${state.bandVersion}' : ''}'
                            : (connecting
                                  ? (state.label.isNotEmpty
                                        ? state.label
                                        : '연결하는 중…')
                                  : (state.error ?? '연결 안 됨')),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: connected
                              ? scheme.primary
                              : (state.error != null && !connecting
                                    ? scheme.error
                                    : scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  ),
                ),
                if (connected)
                  IconButton(
                    onPressed: onRefresh,
                    tooltip: '기기 상태 새로고침',
                    icon: const Icon(Icons.refresh),
                  ),
              ],
            ),
            if (connected) ...[
              const SizedBox(height: Md3Dimens.compactMargin),
              _StorageBar(storage: storage, loading: storageLoading),
            ],
            const SizedBox(height: Md3Dimens.compactMargin),
            SizedBox(
              width: double.infinity,
              child: connected
                  ? OutlinedButton.icon(
                      onPressed: onDisconnect,
                      icon: const Icon(Icons.link_off),
                      label: const Text('연결 해제'),
                    )
                  : FilledButton.icon(
                      onPressed: connecting ? null : onConnect,
                      icon: connecting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.bluetooth_searching),
                      label: Text(connecting ? '연결 중…' : '밴드 연결'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StorageBar extends StatelessWidget {
  const _StorageBar({required this.storage, required this.loading});

  final BandStorageInfo storage;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasData = storage.totalStorage > 0;
    // 读取中 / 读取失败（超时回空）/ 已读到数据 三态区分：
    // 旧实现 totalStorage==0 一律显示「读取中…」，手环端不回包时永远挂着。
    final String statusText;
    if (hasData) {
      statusText =
          '${BandStorageInfo.formatBytes(storage.availableStorage)} 사용 가능 / ${BandStorageInfo.formatBytes(storage.totalStorage)}';
    } else if (loading) {
      statusText = '읽는 중…';
    } else {
      statusText = '읽기 실패';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.sd_storage_outlined, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Text('밴드 저장공간', style: theme.textTheme.labelLarge),
            const Spacer(),
            Text(
              statusText,
              style: theme.textTheme.bodySmall?.copyWith(
                color: hasData
                    ? scheme.onSurfaceVariant
                    : (loading ? scheme.onSurfaceVariant : scheme.error),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(Md3Shape.full)),
          child: LinearProgressIndicator(
            value: hasData
                ? storage.usedFraction
                : (loading ? null : 0),
            minHeight: 6,
            backgroundColor: scheme.surfaceContainerHighest,
          ),
        ),
        if (hasData) ...[
          const SizedBox(height: 6),
          Text(
            '사용 중 ${BandStorageInfo.formatBytes(storage.usedStorage)}'
            '${storage.product != null ? ' · ${storage.product}' : ''}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

class _SyncCard extends StatelessWidget {
  const _SyncCard({
    required this.autoSync,
    required this.autoConnect,
    required this.syncing,
    required this.hint,
    required this.connected,
    required this.onAutoSyncChanged,
    required this.onAutoConnectChanged,
    required this.onSyncAll,
  });

  final bool autoSync;
  final bool autoConnect;
  final bool syncing;
  final String? hint;
  final bool connected;
  final ValueChanged<bool> onAutoSyncChanged;
  final ValueChanged<bool> onAutoConnectChanged;
  final VoidCallback onSyncAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card.outlined(
      margin: EdgeInsets.zero,
        child: Column(
          children: [
            SwitchListTile(
              value: autoConnect,
              onChanged: onAutoConnectChanged,
              secondary: const Icon(Icons.watch_outlined),
              title: const Text('시작 시 밴드 자동 연결'),
              subtitle: const Text('앱을 열면 조용히 연결을 시도하며, 실패해도 알리지 않습니다'),
            ),
            const Divider(height: 1),
            SwitchListTile(
              value: autoSync,
              onChanged: onAutoSyncChanged,
              secondary: const Icon(Icons.sync),
              title: const Text('연결 후 읽기 데이터 자동 동기화'),
              subtitle: const Text('전체 도서: 진행률은 더 최신 쪽을 따르고, 시간은 일 단위로 합칩니다'),
            ),
          const Divider(height: 1),
          ListTile(
            enabled: connected && !syncing,
            leading: syncing
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync_alt),
            title: Text(syncing ? (hint ?? '동기화 중…') : '지금 전체 동기화'),
            subtitle: Text(
              connected ? '진행률은 더 최신 쪽을 따르고, 시간은 일 단위로 합칩니다' : '밴드를 연결하면 사용할 수 있습니다',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: connected && !syncing ? onSyncAll : null,
          ),
        ],
      ),
    );
  }
}

class _TransferCard extends StatelessWidget {
  const _TransferCard({
    required this.state,
    required this.onCancel,
    required this.onView,
  });

  final BandTransferState state;
  final VoidCallback onCancel;
  final VoidCallback onView;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card.filled(
      margin: EdgeInsets.zero,
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(Md3Dimens.compactMargin),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  state.downloading ? Icons.cloud_download_outlined : Icons.upload,
                  color: scheme.onSecondaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.label.isEmpty ? '전송 중' : state.label,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(onPressed: onView, child: const Text('보기')),
                TextButton(onPressed: onCancel, child: const Text('취소')),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: const BorderRadius.all(Radius.circular(Md3Shape.full)),
              child: LinearProgressIndicator(
                value: state.fraction.clamp(0, 1),
                minHeight: 8,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  '제 ${state.sentChapters}/${state.totalChapters} 장',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSecondaryContainer,
                  ),
                ),
                const Spacer(),
                if (state.speed.isNotEmpty)
                  Text(
                    state.speed,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                if (state.retries > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    '재시도 ${state.retries}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BookCard extends StatelessWidget {
  const _BookCard({
    required this.entry,
    required this.status,
    required this.reading,
    required this.connected,
    required this.probing,
    required this.pushing,
    required this.busy,
    required this.onPush,
    required this.onSync,
    required this.onRefresh,
    required this.onDelete,
  });

  final BandBookEntry entry;
  final BandBookStatus? status;
  final BandReadingData? reading;
  final bool connected;
  final bool probing;
  final bool pushing;
  final bool busy;
  final VoidCallback onPush;
  final VoidCallback onSync;
  final VoidCallback onRefresh;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final total = entry.chapters.length;
    final synced = status?.syncedChapters.length;
    final progress = (synced != null && total > 0) ? synced / total : 0.0;
    final minutes = ((reading?.totalSeconds ?? 0) / 60).round();

    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Md3Dimens.compactMargin,
          Md3Dimens.compactMargin,
          Md3Dimens.compactMargin,
          Md3Dimens.gutter,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.title,
                        style: theme.textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        [
                          if (entry.author.isNotEmpty) entry.author,
                          entry.sourceLabel,
                          '$total 챕터',
                        ].join(' · '),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: connected && !probing ? onRefresh : null,
                  tooltip: '밴드 진행률 새로고침',
                  icon: probing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                ),
              ],
            ),
            if (connected) ...[
              const SizedBox(height: Md3Dimens.gutter),
              Row(
                children: [
                  Icon(Icons.menu_book_outlined, size: 16, color: scheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      synced == null
                          ? '밴드 상태를 읽는 중…'
                          : synced == 0
                          ? '밴드에 아직 이 책이 없습니다'
                          : '밴드에 $synced/$total 챕터 있음',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: synced == null ? scheme.onSurfaceVariant : scheme.onSurface,
                      ),
                    ),
                  ),
                  if (reading?.chapterIndex != null)
                    Text(
                      '제 ${reading!.chapterIndex! + 1} 장까지 읽음',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.primary,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: const BorderRadius.all(Radius.circular(Md3Shape.full)),
                child: LinearProgressIndicator(
                  value: synced == null ? null : progress,
                  minHeight: 4,
                  backgroundColor: scheme.surfaceContainerHighest,
                ),
              ),
              if (minutes > 0) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.schedule, size: 16, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Text(
                      '밴드 누적 읽기 ${minutes >= 60 ? '${minutes ~/ 60}시간 ${minutes % 60}분' : '$minutes분'}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ],
            ],
            const SizedBox(height: Md3Dimens.compactMargin),
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: connected && !busy && !pushing ? onPush : null,
                  icon: pushing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send),
                  label: Text(pushing ? '전송 중' : '책 전송'),
                ),
                const SizedBox(width: Md3Dimens.gutter),
                IconButton(
                  onPressed: connected && !busy ? onSync : null,
                  tooltip: '읽기 데이터 동기화',
                  icon: const Icon(Icons.sync_alt),
                ),
                IconButton(
                  onPressed: connected && !busy ? onDelete : null,
                  tooltip: '밴드 사본 삭제',
                  icon: const Icon(Icons.delete_outline),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          Icon(
            Icons.import_contacts_outlined,
            size: 48,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: Md3Dimens.compactMargin),
          Text(
            text,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _Footnote extends StatelessWidget {
  const _Footnote({required this.connected});

  final bool connected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        md3SectionHeader(context, '설명'),
        const SizedBox(height: Md3Dimens.gutter),
        Text(
          '· 전송 중 휴대폰이 아직 다운로드 중이면 받으면서 전송하므로 책 전체가 끝날 때까지 기다릴 필요가 없습니다.\n'
          '· 증분 동기화는 밴드에 없는 챕터만 보충하며, 이미 있는 챕터는 다시 전송하지 않습니다.\n'
          '· 진행률은 더 많이 읽은 쪽을 기준으로 하고, 시간은 일 단위로 큰 값을 합치므로 중복 누적되지 않습니다.\n'
          '· 밴드에는 짝이 맞는 "弦电子书" rpk(같은 패키지명 + 같은 서명)가 설치되어 있어야 합니다.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
            height: 1.6,
          ),
        ),
        if (!connected) ...[
          const SizedBox(height: Md3Dimens.gutter),
          Text(
            '현재 연결되지 않았습니다. 먼저 밴드에서 "전자책" 앱을 열고 위의 "밴드 연결"을 누르세요.',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
      ],
    );
  }
}


class _ConnectionModeCard extends StatelessWidget {
  const _ConnectionModeCard({
    required this.mode,
    required this.scanning,
    required this.devices,
    required this.connecting,
    required this.connectedAddress,
    required this.connectedTransport,
    required this.diagnostic,
    required this.services,
    required this.authKeyController,
    required this.rememberKey,
    required this.authenticated,
    required this.onRememberKeyChanged,
    required this.onModeChanged,
    required this.onScan,
    required this.onConnect,
    required this.onDisconnect,
  });

  final BandConnectionMode mode;
  final bool scanning;
  final List<BandDirectDevice> devices;
  final bool connecting;
  final String? connectedAddress;
  final String? connectedTransport;
  final String? diagnostic;
  final List<dynamic> services;
  final TextEditingController authKeyController;
  final bool rememberKey;
  final bool authenticated;
  final ValueChanged<bool> onRememberKeyChanged;
  final ValueChanged<BandConnectionMode> onModeChanged;
  final VoidCallback onScan;
  final void Function(BandDirectDevice device, String transport) onConnect;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('연결 방식', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            RadioListTile<BandConnectionMode>(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: BandConnectionMode.xiaomi,
              groupValue: mode,
              onChanged: (value) { if (value != null) onModeChanged(value); },
              title: const Text('Xiaomi SDK 연결'),
              subtitle: const Text('Mi Fitness를 통한 기존 연결 · 현재 전송 가능'),
            ),
            RadioListTile<BandConnectionMode>(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: BandConnectionMode.direct,
              groupValue: mode,
              onChanged: (value) { if (value != null) onModeChanged(value); },
              title: const Text('Direct Bluetooth'),
              subtitle: const Text('BLE GATT / Classic SPP 직접 연결 · AuthKey 수동 입력으로 Xiaomi 인증'),
            ),
            if (mode == BandConnectionMode.direct) ...[
              const SizedBox(height: 8),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: authKeyController,
                builder: (context, value, _) {
                  final (_, issue) = checkAuthKey(value.text);
                  final problem = describeAuthKeyIssue(issue, digitCount: authKeyDigitCount(value.text));
                  return TextField(
                    controller: authKeyController,
                    enabled: !connecting && connectedAddress == null,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      isDense: true,
                      border: const OutlineInputBorder(),
                      labelText: 'AuthKey (16진수 32자리)',
                      errorText: problem,
                      helperText: value.text.trim().isEmpty
                          ? '입력하면 연결 후 Xiaomi 인증까지 진행하고, 비워 두면 전송 계층만 확인합니다. 이 기기에 저장된 키가 있으면 자동으로 사용합니다.'
                          : (issue == null ? '형식이 올바릅니다' : null),
                      helperMaxLines: 3,
                    ),
                  );
                },
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                value: rememberKey,
                onChanged: connecting ? null : (value) => onRememberKeyChanged(value ?? true),
                title: const Text('인증에 성공하면 이 기기의 AuthKey를 안전하게 저장'),
              ),
              const SizedBox(height: 4),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: scanning ? null : onScan,
                  icon: scanning
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.bluetooth_searching),
                  label: Text(scanning ? '주변 기기 검색 중 (약 8초)' : '주변 BLE 기기 검색'),
                ),
              ),
              if (devices.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final device in devices.take(8))
                  Card.outlined(
                    margin: const EdgeInsets.only(bottom: 6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.watch_outlined, color: colors.primary),
                            title: Text(device.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                            subtitle: Text('${device.address} · RSSI ${device.rssi} dBm'),
                          ),
                          if (device.serviceUuids.isNotEmpty)
                            Text('광고 UUID: ${device.serviceUuids.join(', ')}', style: Theme.of(context).textTheme.bodySmall),
                          Wrap(
                            spacing: 8,
                            children: [
                              OutlinedButton.icon(
                                onPressed: connecting ? null : () => onConnect(device, 'ble'),
                                icon: const Icon(Icons.bluetooth, size: 16),
                                label: const Text('BLE GATT 연결'),
                              ),
                              OutlinedButton.icon(
                                onPressed: connecting ? null : () => onConnect(device, 'spp'),
                                icon: const Icon(Icons.bluetooth_connected, size: 16),
                                label: const Text('Classic SPP 연결'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
              if (connecting) const LinearProgressIndicator(),
              if (connectedAddress != null) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(color: colors.primaryContainer.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(12)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${authenticated ? '인증 완료' : '전송 계층 연결됨'} · ${connectedTransport?.toUpperCase() ?? ''}', style: Theme.of(context).textTheme.titleSmall),
                      Text(connectedAddress!, style: Theme.of(context).textTheme.bodySmall),
                      if (diagnostic != null) Text(diagnostic!, style: Theme.of(context).textTheme.bodySmall),
                      if (services.isNotEmpty) ...[
                        Text('발견한 GATT 서비스: ${services.length}개', style: Theme.of(context).textTheme.bodySmall),
                        const SizedBox(height: 4),
                        for (final service in services.take(8))
                          if (service is Map)
                            Padding(
                              padding: const EdgeInsets.only(top: 3),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${service['uuid']}  ·  ${(service['characteristics'] as List? ?? const []).length} characteristics', style: Theme.of(context).textTheme.labelSmall),
                                  for (final characteristic in (service['characteristics'] as List? ?? const []).take(6))
                                    if (characteristic is Map)
                                      Text('  ${characteristic['uuid']}  [${characteristic['properties']}]', style: Theme.of(context).textTheme.labelSmall?.copyWith(color: colors.onSurfaceVariant)),
                                ],
                              ),
                            ),
                      ],
                      Align(alignment: Alignment.centerRight, child: TextButton.icon(onPressed: onDisconnect, icon: const Icon(Icons.link_off), label: const Text('직접 연결 해제'))),
                    ],
                  ),
                ),
              ] else if (diagnostic != null) ...[
                const SizedBox(height: 6),
                Text(diagnostic!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
              ],
              const SizedBox(height: 4),
              Text(
                'AuthKey를 입력하면 BLE GATT/Classic SPP 연결 뒤 Xiaomi 인증까지 진행합니다. 인증 이후의 퀵앱 연동과 전자책 전송은 아직 연결되지 않았습니다.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
