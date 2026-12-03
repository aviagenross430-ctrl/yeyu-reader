/// 네이티브 전송(Kotlin BLE/SPP)과 Rust 프로토콜 세션을 잇는 다리.
///
/// 방향은 둘이다.
/// - 수신: Kotlin이 올려 주는 `data` 이벤트를 받은 순서대로 Rust `on_packet`에 넣는다.
/// - 송신: Rust가 내보내는 프레임 묶음을 순서대로 Kotlin에 쓰고, 끝나면 결과를
///   Rust에 돌려준다. 이 확인이 있어야 Rust의 SAR 계층이 쓰기 실패를 실패로 안다.
///
/// 전송과 엔진은 인터페이스로 받는다. 실제 구현은 `band_direct_adapters.dart`에 있고,
/// 여기는 Flutter 플러그인이나 FFI 없이도 테스트할 수 있다.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show PlatformException;

import '../band_book/band_book_link.dart';
import 'band_direct_failure.dart';

/// Rust가 쓰라고 내보낸 프레임 묶음. 같은 `id`로 결과를 돌려줘야 한다.
class DirectOutgoing {
  const DirectOutgoing({required this.id, required this.chunks});

  final int id;
  final List<List<int>> chunks;
}

class DirectConnectResult {
  const DirectConnectResult({required this.kind, this.message = '', this.code});

  final String kind;
  final String message;
  final int? code;
}

/// 네이티브 블루투스 전송.
abstract class BandDirectTransport {
  Stream<Map<String, dynamic>> get events;
  Future<BandDirectConnection> connect(BandDirectDevice device, String transport);
  Future<int> send(List<int> bytes);
  Future<void> disconnect();
}

/// Rust 프로토콜 세션.
abstract class BandDirectEngine {
  /// 유효하면 정규화한 키, 아니면 null.
  String? normalizeAuthKey(String input);

  /// 쓸 프레임 스트림. 연결하기 전에 한 번 열어야 한다.
  Stream<DirectOutgoing> openOutgoing();

  /// 시계에서 받은 바이트. 받은 순서대로 불러야 한다.
  void onPacket(List<int> data);

  bool completeWrite(int id, String? error);

  Future<DirectConnectResult> connect({
    required String address,
    required String name,
    required String authKey,
    required String transport,
    required int sarVersion,
    int? maxPayload,
    required bool forceAndroid,
  });

  Future<void> disconnect();
}

class BandDirectBridge {
  BandDirectBridge({
    required BandDirectTransport transport,
    required BandDirectEngine engine,
    this.onLinkLost,
  })  : _transport = transport,
        _engine = engine;

  final BandDirectTransport _transport;
  final BandDirectEngine _engine;

  /// 인증된(또는 인증 중인) 연결이 밖에서 끊겼을 때 불린다. 사용자가 직접 끊을 때는 불리지 않는다.
  final void Function()? onLinkLost;

  StreamSubscription<DirectOutgoing>? _outgoingSub;
  StreamSubscription<Map<String, dynamic>>? _eventsSub;
  String? _address;
  bool _authenticated = false;
  bool _busy = false;
  int _generation = 0;

  bool get isAuthenticated => _authenticated;
  String? get address => _address;

  /// 전송을 붙이고 AuthKey로 Xiaomi 인증까지 진행한다.
  ///
  /// 키 형식이 틀리면 블루투스를 건드리기 전에 돌려보낸다. 실패하면 전송까지
  /// 정리해서 아무것도 남기지 않는다.
  Future<BandDirectAuthResult> authenticate({
    required BandDirectDevice device,
    required String transportKind,
    required String authKeyInput,
    int sarVersion = 2,
    bool forceAndroid = false,
  }) async {
    final key = _engine.normalizeAuthKey(authKeyInput);
    if (key == null) return BandDirectAuthResult.failure(kind: 'invalid_authkey');
    if (_busy) return BandDirectAuthResult.failure(kind: 'busy');

    _busy = true;
    final generation = ++_generation;
    try {
      await _teardown();
      _address = device.address;

      // 순서가 중요하다: 쓰기 스트림을 먼저 열고, 수신 전달을 켠 다음에야 전송을 붙인다.
      // 알림을 구독하는 순간부터 시계가 먼저 말을 걸 수 있다.
      _outgoingSub = _engine.openOutgoing().asyncMap(_writeBatch).listen((_) {}, onError: (Object _) {});
      _eventsSub = _transport.events.listen(_onEvent);

      final BandDirectConnection link;
      try {
        link = await _transport.connect(device, transportKind);
      } catch (error) {
        await _teardown();
        return BandDirectAuthResult.failure(kind: 'transport_error', message: _describeError(error));
      }
      if (generation != _generation) return BandDirectAuthResult.failure(kind: 'transport_closed');

      if (transportKind == 'ble') {
        if (!link.protocolMatched) {
          await _teardown();
          return BandDirectAuthResult.failure(kind: 'protocol_not_matched', message: link.note);
        }
        if (link.notifyEnabled == false) {
          await _teardown();
          return BandDirectAuthResult.failure(kind: 'notify_failed', message: link.note);
        }
      }

      final result = await _engine.connect(
        address: device.address,
        name: device.name,
        authKey: key,
        transport: transportKind,
        sarVersion: sarVersion,
        maxPayload: transportKind == 'ble' ? link.maxPayload : null,
        forceAndroid: forceAndroid,
      );
      // 인증 도중 연결이 밖에서 끊겼거나 사용자가 취소했다면 이미 정리됐다.
      if (generation != _generation) return BandDirectAuthResult.failure(kind: 'transport_closed');

      if (result.kind == 'ok') {
        _authenticated = true;
        return BandDirectAuthResult.success();
      }
      await _teardown();
      return BandDirectAuthResult.failure(kind: result.kind, message: result.message, code: result.code);
    } finally {
      _busy = false;
    }
  }

  /// 사용자가 직접 끊는다. [onLinkLost]는 부르지 않는다.
  Future<void> close() async {
    _generation++;
    await _teardown();
  }

  Future<void> _teardown() async {
    final events = _eventsSub;
    _eventsSub = null;
    await events?.cancel();
    _authenticated = false;
    final hadSession = _address != null;
    _address = null;
    if (hadSession) {
      try {
        await _engine.disconnect();
      } catch (_) {}
      try {
        await _transport.disconnect();
      } catch (_) {}
    }
    final outgoing = _outgoingSub;
    _outgoingSub = null;
    await outgoing?.cancel();
  }

  // ---- 송신: Rust -> 전송 -------------------------------------------------

  Future<void> _writeBatch(DirectOutgoing batch) async {
    String? error;
    try {
      for (final chunk in batch.chunks) {
        await _transport.send(chunk);
      }
    } catch (e) {
      error = _describeError(e);
    }
    _engine.completeWrite(batch.id, error);
  }

  // ---- 수신: 전송 -> Rust -------------------------------------------------

  void _onEvent(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'data':
        final raw = event['dataBase64'];
        if (raw is! String) return;
        final from = event['address'];
        if (from is String && _address != null && from != _address) return;
        try {
          _engine.onPacket(base64Decode(raw));
        } on FormatException {
          // 깨진 이벤트 하나가 세션을 끊을 이유는 없다.
        }
      case 'disconnected':
      case 'transportError':
        unawaited(_handleLost());
    }
  }

  Future<void> _handleLost() async {
    if (_address == null) return; // 이미 정리됐다 (이벤트가 두 번 올 수 있다).
    _generation++; // 진행 중인 authenticate가 결과를 받으면 취소로 처리하게 한다.
    await _teardown();
    onLinkLost?.call();
  }

  String _describeError(Object error) {
    if (error is PlatformException) {
      final message = error.message;
      return message == null || message.isEmpty ? error.code : '${error.code}: $message';
    }
    return error.toString();
  }
}
