/// AuthKey 입력 검증 (Rust `band_direct::authkey`와 같은 규칙).
///
/// 사용자는 키를 16진수로 붙여 넣는데, 구분자나 `0x` 접두사가 섞이는 일이 많다.
/// 여기서는 입력 화면에서 바로 알려 주려고 같은 규칙을 한 번 더 구현한다.
/// 최종 판단은 연결 시점의 Rust 쪽 검증이 한다 (두 구현이 어긋나도 Rust가 기준이다).
library;

/// AuthKey는 16바이트, 곧 16진수 32자리다.
const int bandDirectAuthKeyHexLength = 32;

enum AuthKeyIssue { empty, badLength, notHex }

final RegExp _separators = RegExp(r'[\s:_-]');
final RegExp _hexOnly = RegExp(r'^[0-9a-fA-F]*$');

/// 입력이 유효하면 정규화한 키(소문자 32자리)를, 아니면 null을 돌려준다.
String? normalizeAuthKey(String input) => checkAuthKey(input).$1;

/// (정규화한 키 또는 null, 문제 종류 또는 null).
(String?, AuthKeyIssue?) checkAuthKey(String input) {
  final trimmed = input.trim();
  if (trimmed.isEmpty) return (null, AuthKeyIssue.empty);
  var body = trimmed;
  if (body.startsWith('0x') || body.startsWith('0X')) body = body.substring(2);
  final digits = body.replaceAll(_separators, '');
  if (!_hexOnly.hasMatch(digits)) return (null, AuthKeyIssue.notHex);
  if (digits.length != bandDirectAuthKeyHexLength) return (null, AuthKeyIssue.badLength);
  return (digits.toLowerCase(), null);
}

/// 입력칸 아래에 보여 줄 짧은 안내. 문제가 없으면 null.
String? describeAuthKeyIssue(AuthKeyIssue? issue, {int digitCount = 0}) {
  switch (issue) {
    case null:
      return null;
    case AuthKeyIssue.empty:
      return null; // 비어 있는 것은 오류가 아니라 아직 입력 전이다.
    case AuthKeyIssue.notHex:
      return '0-9, a-f 문자만 사용할 수 있습니다';
    case AuthKeyIssue.badLength:
      return '16진수 32자리(16바이트)여야 합니다. 현재 $digitCount자리';
  }
}

/// 구분자와 접두사를 뺀 16진수 자릿수. 안내 문구용이다.
int authKeyDigitCount(String input) {
  var body = input.trim();
  if (body.startsWith('0x') || body.startsWith('0X')) body = body.substring(2);
  return body.replaceAll(_separators, '').length;
}
