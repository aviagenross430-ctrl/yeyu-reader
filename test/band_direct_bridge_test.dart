import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/band_book/band_book_link.dart';
import 'package:fqapp/services/band_direct/band_direct_authkey.dart' as authkey;
import 'package:fqapp/services/band_direct/band_direct_bridge.dart';

const _key = '00112233445566778899aabbccddeeff';
const _device = BandDirectDevice(name: 'Redmi Watch', address: 'AA:BB:CC:DD:EE:FF', rssi: -50);

class _FakeTransport implements BandDirectTransport {
  final StreamController<Map<String, dynamic>> controller = StreamController<Map<String, dynamic>>.broadcast();
  final List<String> calls = <String>[];
  final List<List<int>> sent = <List<int>>[];
  Object? connectError;
  Object? sendError;
  int? failSendOnCall;
  int sendCalls = 0;
  BandDirectConnection connection = const BandDirectConnection(
    transport: 'ble',
    address: 'AA:BB:CC:DD:EE:FF',
    protocolMatched: true,
    services: <dynamic>[],
    mtu: 247,
    maxPayload: 244,
    notifyEnabled: true,
  );

  @override
  Stream<Map<String, dynamic>> get events => controller.stream;

  @override
  Future<BandDirectConnection> connect(BandDirectDevice device, String transport) async {
    calls.add('connect:$transport');
    final error = connectError;
    if (error != null) throw error;
    return connection;
  }

  @override
  Future<int> send(List<int> bytes) async {
    calls.add('send');
    sendCalls++;
    if (failSendOnCall == sendCalls) {
      throw PlatformException(code: 'send_failed', message: 'GATT write failed (status=133)');
    }
    final error = sendError;
    if (error != null) throw error;
    sent.add(bytes);
    return bytes.length;
  }

  @override
  Future<void> disconnect() async => calls.add('disconnect');
}

class _FakeEngine implements BandDirectEngine {
  final StreamController<DirectOutgoing> outgoing = StreamController<DirectOutgoing>.broadcast();
  final List<List<int>> packets = <List<int>>[];
  final List<(int, String?)> completions = <(int, String?)>[];
  final List<String> calls = <String>[];
  DirectConnectResult result = const DirectConnectResult(kind: 'ok');
  Completer<DirectConnectResult>? gate;
  int? lastMaxPayload;
  String? lastKey;
  String? lastTransport;

  @override
  String? normalizeAuthKey(String input) => authkey.normalizeAuthKey(input);

  @override
  Stream<DirectOutgoing> openOutgoing() {
    calls.add('openOutgoing');
    return outgoing.stream;
  }

  @override
  void onPacket(List<int> data) => packets.add(data);

  @override
  bool completeWrite(int id, String? error) {
    completions.add((id, error));
    return true;
  }

  @override
  Future<DirectConnectResult> connect({
    required String address,
    required String name,
    required String authKey,
    required String transport,
    required int sarVersion,
    int? maxPayload,
    required bool forceAndroid,
  }) async {
    calls.add('connect');
    lastKey = authKey;
    lastTransport = transport;
    lastMaxPayload = maxPayload;
    final g = gate;
    return g != null ? g.future : result;
  }

  @override
  Future<void> disconnect() async => calls.add('disconnect');
}

Map<String, dynamic> _data(List<int> bytes, {String address = 'AA:BB:CC:DD:EE:FF'}) =>
    {'type': 'data', 'transport': 'ble', 'address': address, 'dataBase64': base64Encode(bytes)};

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late _FakeTransport transport;
  late _FakeEngine engine;
  late int lost;
  late BandDirectBridge bridge;

  setUp(() {
    transport = _FakeTransport();
    engine = _FakeEngine();
    lost = 0;
    bridge = BandDirectBridge(transport: transport, engine: engine, onLinkLost: () => lost++);
  });

  tearDown(() async {
    await bridge.close();
    await transport.controller.close();
    await engine.outgoing.close();
  });

  Future<dynamic> auth({String input = _key, String kind = 'ble'}) =>
      bridge.authenticate(device: _device, transportKind: kind, authKeyInput: input);

  test('a malformed key is refused before any Bluetooth activity', () async {
    final result = await auth(input: 'not a key');
    expect(result.ok, isFalse);
    expect(result.kind, 'invalid_authkey');
    expect(transport.calls, isEmpty);
    expect(engine.calls, isEmpty);
  });

  test('opens the write stream and forwarding before connecting the transport', () async {
    final result = await auth();
    expect(result.ok, isTrue);
    expect(engine.calls, ['openOutgoing', 'connect']);
    expect(transport.calls.first, 'connect:ble');
    expect(bridge.isAuthenticated, isTrue);
  });

  test('passes the normalised key and the BLE payload limit to the engine', () async {
    await auth(input: ' 0x00112233445566778899AABBCCDDEEFF ');
    expect(engine.lastKey, _key);
    expect(engine.lastTransport, 'ble');
    expect(engine.lastMaxPayload, 244);
  });

  test('SPP leaves the payload limit unset', () async {
    transport.connection = const BandDirectConnection(
      transport: 'spp',
      address: 'AA:BB:CC:DD:EE:FF',
      protocolMatched: false,
      services: <dynamic>[],
    );
    final result = await auth(kind: 'spp');
    expect(result.ok, isTrue, reason: 'FE95 matching only applies to BLE');
    expect(engine.lastMaxPayload, isNull);
  });

  test('received chunks reach the engine in arrival order', () async {
    await auth();
    transport.controller.add(_data([1, 2, 3]));
    transport.controller.add(_data([4]));
    transport.controller.add(_data([5, 6]));
    await _settle();
    expect(engine.packets, [
      [1, 2, 3],
      [4],
      [5, 6],
    ]);
  });

  test('events from another device, other event types and broken payloads are ignored', () async {
    await auth();
    transport.controller.add(_data([9], address: '11:22:33:44:55:66'));
    transport.controller.add({'type': 'scanResult'});
    transport.controller.add({'type': 'data', 'dataBase64': '%%%not base64%%%'});
    transport.controller.add({'type': 'data'});
    transport.controller.add(_data([7]));
    await _settle();
    expect(engine.packets, [
      [7],
    ]);
  });

  test('outgoing batches are written in order and confirmed to the engine', () async {
    await auth();
    engine.outgoing.add(const DirectOutgoing(id: 1, chunks: [[1, 1], [2, 2]]));
    engine.outgoing.add(const DirectOutgoing(id: 2, chunks: [[3]]));
    await _settle();
    expect(transport.sent, [
      [1, 1],
      [2, 2],
      [3],
    ]);
    expect(engine.completions, [(1, null), (2, null)]);
  });

  test('a failed write is reported with its message and skips the rest of that batch', () async {
    await auth();
    transport.failSendOnCall = 2;
    engine.outgoing.add(const DirectOutgoing(id: 7, chunks: [[1], [2], [3]]));
    engine.outgoing.add(const DirectOutgoing(id: 8, chunks: [[4]]));
    await _settle();
    expect(transport.sent, [
      [1],
      [4],
    ], reason: 'chunk 3 of batch 7 must not be written after chunk 2 failed');
    expect(engine.completions[0].$1, 7);
    expect(engine.completions[0].$2, contains('status=133'));
    expect(engine.completions[1], (8, null));
  });

  test('a transport that cannot connect leaves nothing running', () async {
    transport.connectError = const BandBookException('연결 실패');
    final result = await auth();
    expect(result.kind, 'transport_error');
    expect(result.message, contains('연결 실패'));
    expect(bridge.isAuthenticated, isFalse);
    expect(transport.calls, contains('disconnect'));
    expect(engine.calls, isNot(contains('connect')));
  });

  test('a BLE device without the Xiaomi data characteristics is refused', () async {
    transport.connection = const BandDirectConnection(
      transport: 'ble',
      address: 'AA:BB:CC:DD:EE:FF',
      protocolMatched: false,
      services: <dynamic>[],
      note: 'no FE95',
    );
    final result = await auth();
    expect(result.kind, 'protocol_not_matched');
    expect(engine.calls, isNot(contains('connect')));
    expect(transport.calls, contains('disconnect'));
  });

  test('failed notification setup stops before the handshake with its own error', () async {
    transport.connection = const BandDirectConnection(
      transport: 'ble',
      address: 'AA:BB:CC:DD:EE:FF',
      protocolMatched: true,
      services: <dynamic>[],
      notifyEnabled: false,
      maxPayload: 244,
    );
    final result = await auth();
    expect(result.kind, 'notify_failed');
    expect(engine.calls, isNot(contains('connect')));
  });

  test('an engine failure is passed through with its kind and code, and the link is torn down', () async {
    engine.result = const DirectConnectResult(kind: 'watch_rejected', message: 'x', code: 17);
    final result = await auth();
    expect(result.ok, isFalse);
    expect(result.kind, 'watch_rejected');
    expect(result.code, 17);
    expect(bridge.isAuthenticated, isFalse);
    expect(engine.calls, contains('disconnect'));
    expect(transport.calls, contains('disconnect'));
  });

  test('a wrong key is reported as such', () async {
    engine.result = const DirectConnectResult(kind: 'auth_key_mismatch');
    final result = await auth();
    expect(result.suggestsWrongKey, isTrue);
  });

  test('losing the link while authenticated tears everything down and notifies once', () async {
    await auth();
    transport.controller.add({'type': 'disconnected', 'transport': 'ble', 'status': 8});
    transport.controller.add({'type': 'transportError', 'message': 'x'});
    await _settle();
    expect(lost, 1);
    expect(bridge.isAuthenticated, isFalse);
    expect(engine.calls.where((c) => c == 'disconnect').length, 1);
    expect(transport.calls.where((c) => c == 'disconnect').length, 1);
  });

  test('losing the link in the middle of the handshake cancels it', () async {
    engine.gate = Completer<DirectConnectResult>();
    final pending = auth();
    await _settle();
    transport.controller.add({'type': 'disconnected', 'transport': 'ble'});
    await _settle();
    engine.gate!.complete(const DirectConnectResult(kind: 'ok'));
    final result = await pending;
    expect(result.ok, isFalse);
    expect(result.kind, 'transport_closed');
    expect(bridge.isAuthenticated, isFalse);
    expect(lost, 1);
  });

  test('a user-initiated close does not count as losing the link', () async {
    await auth();
    await bridge.close();
    expect(lost, 0);
    expect(bridge.isAuthenticated, isFalse);
    expect(engine.calls, contains('disconnect'));
    // Nothing is forwarded any more.
    transport.controller.add(_data([1]));
    await _settle();
    expect(engine.packets, isEmpty);
  });

  test('a second authenticate while one is running is refused', () async {
    engine.gate = Completer<DirectConnectResult>();
    final first = auth();
    await _settle();
    final second = await auth();
    expect(second.kind, 'busy');
    engine.gate!.complete(const DirectConnectResult(kind: 'ok'));
    expect((await first).ok, isTrue);
  });

  test('close() when nothing is connected is a harmless no-op', () async {
    await bridge.close();
    expect(transport.calls, isEmpty);
    expect(engine.calls, isEmpty);
  });
}
