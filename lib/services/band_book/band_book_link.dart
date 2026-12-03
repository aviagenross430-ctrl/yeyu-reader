import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';

/// 一只已连接的手环。
class BandDevice {
  const BandDevice({required this.id, required this.name});

  final String id;
  final String name;
}

/// 连接路径。Direct 模式提供原生 BLE GATT / Classic SPP 传输诊断，尚未启用 Xiaomi 认证和书籍协议。
enum BandConnectionMode { xiaomi, direct }

class BandDirectDevice {
  const BandDirectDevice({
    required this.name,
    required this.address,
    required this.rssi,
    this.serviceUuids = const <String>[],
    this.manufacturerData = const <String, String>{},
  });

  final String name;
  final String address;
  final int rssi;
  final List<String> serviceUuids;
  final Map<String, String> manufacturerData;

  factory BandDirectDevice.fromMap(Map<dynamic, dynamic> value) => BandDirectDevice(
    name: value['name']?.toString() ?? '알 수 없는 기기',
    address: value['address']?.toString() ?? '',
    rssi: (value['rssi'] as num?)?.toInt() ?? -127,
    serviceUuids: (value['serviceUuids'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? const <String>[],
    manufacturerData: (value['manufacturerData'] as Map<dynamic, dynamic>?)?.map(
      (key, value) => MapEntry(key.toString(), value.toString()),
    ) ?? const <String, String>{},
  );
}

class BandDirectConnection {
  const BandDirectConnection({
    required this.transport,
    required this.address,
    required this.protocolMatched,
    required this.services,
    this.note = '',
    this.state = '',
    this.mtu,
    this.maxPayload,
    this.notifyEnabled,
  });

  final String transport;
  final String address;
  final bool protocolMatched;
  final List<dynamic> services;
  final String note;
  final String state;

  /// 협상된 ATT MTU와 한 번에 쓸 수 있는 최대 바이트(MTU - 3). BLE에서만 채워진다.
  final int? mtu;
  final int? maxPayload;

  /// 알림 구독(CCCD)이 성공했는지. 값이 없으면(SPP 등) null.
  final bool? notifyEnabled;

  factory BandDirectConnection.fromMap(Map<dynamic, dynamic> value) => BandDirectConnection(
    transport: value['transport']?.toString() ?? '',
    address: value['address']?.toString() ?? '',
    protocolMatched: value['protocolMatched'] == true,
    services: value['services'] as List<dynamic>? ?? const <dynamic>[],
    note: value['note']?.toString() ?? '',
    state: value['state']?.toString() ?? '',
    mtu: (value['mtu'] as num?)?.toInt(),
    maxPayload: (value['maxPayload'] as num?)?.toInt(),
    notifyEnabled: value['notifyEnabled'] as bool?,
  );
}

/// 传书链路的可读异常，[message] 直接呈现在页面上。
class BandBookException implements Exception {
  const BandBookException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 平台侧上报的链路事件（不是手环端业务消息）。
enum BandLinkEvent {
  /// 发送失败／节点掉线，SDK 已解绑，需要重新 connect + 握手。
  broken,
}

/// 小米穿戴 SDK（xms-wearable）的 Dart 薄封装。
///
/// 平台侧 `BandBookPlugin` 只做 Binder 转发，握手与文件协议在
/// [BandBookTransfer]；两侧各有一份状态机会互相打架，所以不重复。
///
/// 通道：`fqapp/band-book`（方法）、`fqapp/band-book/events`（手环消息）。
/// EventChannel 上 `tag == "__link__"` 的帧被抽到 [linkEvents]，业务侧看不到。
class BandBookLink {
  BandBookLink({MethodChannel? methodChannel, EventChannel? eventChannel})
    : _methods = methodChannel ?? const MethodChannel('fqapp/band-book'),
      _events = eventChannel ?? const EventChannel('fqapp/band-book/events'),
      _directEvents = const EventChannel('fqapp/band-book/direct-events');

  /// 平台侧控制帧的保留 tag，与手环端 `__hs__` / `file` 不冲突。
  static const String linkTag = '__link__';

  final MethodChannel _methods;
  final EventChannel _events;
  final EventChannel _directEvents;
  StreamSubscription<dynamic>? _subscription;
  final StreamController<Map<String, dynamic>> _incoming =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<BandLinkEvent> _linkEvents =
      StreamController<BandLinkEvent>.broadcast();

  Stream<Map<String, dynamic>> get incoming => _incoming.stream;

  /// 직접 블루투스 이벤트. 플랫폼 쪽 싱크는 하나뿐이라(두 번째 listen이 첫 번째를 끊는다)
  /// 인스턴스마다 새 스트림을 만들면 안 된다. 프로세스 전체에서 하나를 공유한다.
  Stream<Map<String, dynamic>> get directEvents => _sharedDirectEvents ??= _directEvents
      .receiveBroadcastStream()
      .where((e) => e is Map)
      .map((e) => Map<String, dynamic>.from(e as Map));

  static Stream<Map<String, dynamic>>? _sharedDirectEvents;

  /// 平台侧判断的链路异常，用于触发重连。
  Stream<BandLinkEvent> get linkEvents => _linkEvents.stream;

  /// 先订阅再连接：手环端接收页一打开就会主动发握手包，晚订阅会丢首包。
  void start() {
    _subscription ??= _events
        .receiveBroadcastStream()
        .listen(
          (dynamic raw) {
            final text = raw?.toString() ?? '';
            if (text.isEmpty) return;
            try {
              final decoded = jsonDecode(text);
              if (decoded is! Map) return;
              final message = Map<String, dynamic>.from(decoded);
              if (message['tag'] == linkTag) {
                if (message['event'] == 'broken') {
                  _linkEvents.add(BandLinkEvent.broken);
                }
                return;
              }
              _incoming.add(message);
            } on FormatException {
              // 一条坏包不该打断整场传输：丢掉继续等下一包。
            }
          },
          onError: (Object _) {},
        );
  }

  Future<BandConnectionMode> getConnectionMode() async {
    final value = await _methods.invokeMethod<String>('getConnectionMode');
    return value == 'direct' ? BandConnectionMode.direct : BandConnectionMode.xiaomi;
  }

  Future<void> setConnectionMode(BandConnectionMode mode) async {
    await _methods.invokeMethod<String>('setConnectionMode', {
      'mode': mode == BandConnectionMode.direct ? 'direct' : 'xiaomi',
    });
  }

  /// 搜索附近 BLE 设备 8 秒，返回名称、MAC 和 RSSI。
  Future<List<BandDirectDevice>> scanDirectDevices() async {
    try {
      final raw = await _methods.invokeListMethod<dynamic>('scanDirectDevices');
      return (raw ?? const <dynamic>[])
          .whereType<Map>()
          .map(BandDirectDevice.fromMap)
          .where((device) => device.address.isNotEmpty)
          .toList(growable: false);
    } on PlatformException catch (error) {
      throw BandBookException(error.message ?? '블루투스 검색에 실패했습니다');
    } on MissingPluginException {
      throw const BandBookException('현재 플랫폼은 직접 블루투스 검색을 지원하지 않습니다');
    }
  }

  /// 연결된 BLE GATT 또는 Classic SPP 전송 계층을 진단한다.
  /// 이 메서드는 Xiaomi 인증/암호화 세션까지 완료했다는 뜻은 아니다.
  Future<BandDirectConnection> connectDirectDevice(BandDirectDevice device, {String transport = 'ble'}) async {
    try {
      final value = await _methods.invokeMapMethod<String, dynamic>('connectDirectDevice', {
        'address': device.address,
        'transport': transport,
      });
      if (value == null) throw const BandBookException('직접 연결 결과를 받지 못했습니다');
      return BandDirectConnection.fromMap(value);
    } on PlatformException catch (error) {
      throw BandBookException(error.message ?? '직접 연결에 실패했습니다');
    } on MissingPluginException {
      throw const BandBookException('현재 앱 버전은 직접 연결을 지원하지 않습니다');
    }
  }

  Future<Map<String, dynamic>> getDirectStatus() async {
    final value = await _methods.invokeMapMethod<String, dynamic>('getDirectStatus');
    return value ?? <String, dynamic>{};
  }

  Future<void> disconnectDirectDevice() async {
    await _methods.invokeMethod<void>('disconnectDirectDevice');
  }

  Future<int> sendDirectBytes(List<int> bytes) async {
    final sent = await _methods.invokeMapMethod<String, dynamic>('sendDirectBytes', {'data': Uint8List.fromList(bytes)});
    return (sent?['sentBytes'] as num?)?.toInt() ?? (sent?['queuedBytes'] as num?)?.toInt() ?? 0;
  }

  /// 取已连接设备 + 申请 DEVICE_MANAGER + 拉起手环接收页 `/pages/push`。
  ///
  /// 幂等：已绑定且设备仍在连接列表时直接复用，不会把用户手环上的页面
  /// 反复顶到前台（重连只重建监听，不需要重新 launchWearApp）。
  Future<BandDevice> connect() async {
    try {
      final result = await _methods.invokeMapMethod<String, dynamic>('connect');
      final id = result?['id'] as String? ?? '';
      final name = result?['name'] as String? ?? '밴드';
      if (id.isEmpty) {
        throw const BandBookException('밴드 정보를 읽지 못했습니다. 다시 시도하세요');
      }
      return BandDevice(id: id, name: name);
    } on PlatformException catch (error) {
      throw BandBookException(error.message ?? '밴드 연결에 실패했습니다');
    } on MissingPluginException {
      throw const BandBookException('현재 플랫폼은 밴드 책 전송을 지원하지 않습니다 (Android만 지원)');
    }
  }

  /// 链路探活：节点还在连接列表里才为 true。
  Future<bool> probe() async {
    try {
      return await _methods.invokeMethod<bool>('probe') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> send(Map<String, dynamic> message) async {
    try {
      await _methods.invokeMethod<void>('send', {'message': jsonEncode(message)});
    } on PlatformException catch (error) {
      throw BandBookException(error.message ?? '메시지 전송에 실패했습니다');
    } on MissingPluginException {
      throw const BandBookException('현재 플랫폼은 밴드 책 전송을 지원하지 않습니다 (Android만 지원)');
    }
  }

  Future<void> disconnect() async {
    try {
      await _methods.invokeMethod<void>('disconnect');
    } on PlatformException {
      // 断开失败不阻塞：下一次 connect 会重建监听。
    } on MissingPluginException {
      // 同上。
    }
  }

  Future<void> dispose() async {
    await _subscription?.cancel();
    _subscription = null;
    await _incoming.close();
    await _linkEvents.close();
  }
}
