import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/band_direct/band_direct_authkey.dart';
import 'package:fqapp/services/band_direct/band_direct_failure.dart';

void main() {
  const key = '00112233445566778899aabbccddeeff';

  group('normalizeAuthKey', () {
    test('accepts plain hex and lowercases it', () {
      expect(normalizeAuthKey('00112233445566778899AABBCCDDEEFF'), key);
    });

    test('accepts separators, a 0x prefix and surrounding space', () {
      for (final input in [
        ' 0x00112233445566778899aabbccddeeff ',
        '00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff',
        '0011 2233 4455 6677 8899 aabb ccdd eeff',
        '00112233-44556677-8899aabb-ccddeeff',
        '00112233445566778899aabb\nccddeeff',
      ]) {
        expect(normalizeAuthKey(input), key, reason: input);
      }
    });

    test('rejects what is not a 16-byte hex key', () {
      expect(normalizeAuthKey(''), isNull);
      expect(normalizeAuthKey('   '), isNull);
      expect(normalizeAuthKey(key.substring(0, 30)), isNull);
      expect(normalizeAuthKey('${key}00'), isNull);
      expect(normalizeAuthKey('zz112233445566778899aabbccddeeff'), isNull);
      // The core's own parser would take a '+' as part of a byte; we must not.
      expect(normalizeAuthKey('+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1+1'), isNull);
    });
  });

  group('checkAuthKey', () {
    test('names the problem so the UI can explain it', () {
      expect(checkAuthKey('').$2, AuthKeyIssue.empty);
      expect(checkAuthKey('abc').$2, AuthKeyIssue.badLength);
      expect(checkAuthKey('xyz').$2, AuthKeyIssue.notHex);
      expect(checkAuthKey(key).$2, isNull);
      expect(checkAuthKey(key).$1, key);
    });

    test('counts digits without separators or prefix', () {
      expect(authKeyDigitCount('0x00:11 22'), 6);
    });

    test('an empty field is not shown as an error', () {
      expect(describeAuthKeyIssue(AuthKeyIssue.empty), isNull);
      expect(describeAuthKeyIssue(AuthKeyIssue.badLength, digitCount: 5), contains('5'));
      expect(describeAuthKeyIssue(AuthKeyIssue.notHex), isNotNull);
    });
  });

  group('describeDirectFailure', () {
    test('every failure kind the Rust side can report has its own message', () {
      const kinds = [
        'invalid_authkey',
        'auth_key_mismatch',
        'watch_rejected',
        'link_reset',
        'write_failed',
        'transport_closed',
        'timeout',
        'transport_error',
        'protocol_not_matched',
        'notify_failed',
        'busy',
      ];
      final messages = {for (final k in kinds) k: describeDirectFailure(k)};
      expect(messages.values.toSet().length, kinds.length, reason: 'messages must be distinct');
      expect(describeDirectFailure('something_new'), '인증에 실패했습니다.');
    });

    test('a wrong key and a refused account are told apart', () {
      expect(describeDirectFailure('auth_key_mismatch'), contains('AuthKey'));
      expect(describeDirectFailure('watch_rejected', code: 17), contains('17'));
      expect(describeDirectFailure('watch_rejected'), isNot(contains('null')));
    });

    test('BandDirectAuthResult exposes whether to doubt the key', () {
      expect(BandDirectAuthResult.failure(kind: 'auth_key_mismatch').suggestsWrongKey, isTrue);
      expect(BandDirectAuthResult.failure(kind: 'invalid_authkey').suggestsWrongKey, isTrue);
      expect(BandDirectAuthResult.failure(kind: 'link_reset').suggestsWrongKey, isFalse);
      expect(BandDirectAuthResult.success().ok, isTrue);
      expect(BandDirectAuthResult.success().userMessage, isNotEmpty);
    });
  });
}
