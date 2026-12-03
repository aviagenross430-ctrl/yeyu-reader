/// 기기별 AuthKey 보관소.
///
/// AuthKey는 시계와의 세션 키를 만드는 비밀값이라 일반 설정(SharedPreferences)에
/// 두지 않고 Secure Storage(Android Keystore)에 넣는다. 로그나 오류 문구에
/// 키를 싣지 않는다.
library;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class BandDirectKeyStore {
  BandDirectKeyStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static String _keyFor(String address) => 'band_direct_authkey_v1_${address.toUpperCase()}';

  /// 저장된 정규화 키. 없으면 null.
  Future<String?> read(String address) => _storage.read(key: _keyFor(address));

  Future<void> save(String address, String normalizedKey) =>
      _storage.write(key: _keyFor(address), value: normalizedKey);

  Future<void> delete(String address) => _storage.delete(key: _keyFor(address));
}
