/// 브리지의 실제 구현: Kotlin 플러그인([BandBookLink])과 Rust(flutter_rust_bridge).
///
/// 얇게 유지한다. 판단은 [BandDirectBridge]와 Rust 쪽에 있다.
library;

import '../../src/rust/api/band_direct.dart' as rust;
import '../band_book/band_book_link.dart';
import 'band_direct_bridge.dart';

class BandBookLinkTransport implements BandDirectTransport {
  BandBookLinkTransport([BandBookLink? link]) : _link = link ?? BandBookLink();

  final BandBookLink _link;

  @override
  Stream<Map<String, dynamic>> get events => _link.directEvents;

  @override
  Future<BandDirectConnection> connect(BandDirectDevice device, String transport) =>
      _link.connectDirectDevice(device, transport: transport);

  @override
  Future<int> send(List<int> bytes) => _link.sendDirectBytes(bytes);

  @override
  Future<void> disconnect() => _link.disconnectDirectDevice();
}

class RustBandDirectEngine implements BandDirectEngine {
  const RustBandDirectEngine();

  @override
  String? normalizeAuthKey(String input) => rust.bandDirectNormalizeAuthkey(input: input);

  @override
  Stream<DirectOutgoing> openOutgoing() =>
      rust.bandDirectOutgoingStream().map((o) => DirectOutgoing(id: o.id, chunks: o.chunks));

  @override
  void onPacket(List<int> data) => rust.bandDirectOnPacket(data: data);

  @override
  bool completeWrite(int id, String? error) => rust.bandDirectCompleteWrite(id: id, error: error);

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
    final result = await rust.bandDirectConnect(
      address: address,
      name: name,
      authKey: authKey,
      transport: transport,
      sarVersion: sarVersion,
      maxPayload: maxPayload,
      forceAndroid: forceAndroid,
    );
    return DirectConnectResult(kind: result.kind, message: result.message, code: result.code);
  }

  @override
  Future<void> disconnect() => rust.bandDirectDisconnect();
}
