/// 직접 연결 인증의 결과와 사용자에게 보여 줄 문구.
///
/// `kind`는 Rust 쪽 `band_direct::failure`의 태그와 같다:
/// invalid_authkey, auth_key_mismatch, watch_rejected, link_reset,
/// write_failed, transport_closed, timeout, other.
/// 여기에 Dart 쪽에서만 생기는 transport_error, protocol_not_matched,
/// notify_failed, busy가 더해진다.
library;

class BandDirectAuthResult {
  const BandDirectAuthResult._({
    required this.ok,
    required this.kind,
    this.message = '',
    this.code,
  });

  factory BandDirectAuthResult.success() => const BandDirectAuthResult._(ok: true, kind: 'ok');

  factory BandDirectAuthResult.failure({required String kind, String message = '', int? code}) =>
      BandDirectAuthResult._(ok: false, kind: kind, message: message, code: code);

  final bool ok;
  final String kind;

  /// 로그용 진단 문구. 화면에 그대로 보여 주지 않는다.
  final String message;

  /// 시계가 거부했을 때의 계정 오류 코드.
  final int? code;

  /// 키 자체를 의심해야 하는 실패.
  bool get suggestsWrongKey => kind == 'auth_key_mismatch' || kind == 'invalid_authkey';

  String get userMessage => ok ? '인증이 완료되었습니다' : describeDirectFailure(kind, code: code);
}

String describeDirectFailure(String kind, {int? code}) {
  switch (kind) {
    case 'invalid_authkey':
      return 'AuthKey 형식이 올바르지 않습니다. 16진수 32자리여야 합니다.';
    case 'auth_key_mismatch':
      return 'AuthKey가 맞지 않습니다. 시계의 인증 응답이 입력한 키와 일치하지 않아요. 키를 다시 확인해 주세요.';
    case 'watch_rejected':
      return code == null
          ? '시계가 인증을 거부했습니다.'
          : '시계가 인증을 거부했습니다 (오류 코드 $code). 시계의 계정·기기 연결 상태를 확인해 주세요.';
    case 'link_reset':
      return '인증하는 동안 시계와의 연결이 재설정되었습니다. 시계를 가까이 두고 다시 시도해 주세요.';
    case 'write_failed':
      return '시계로 데이터를 보내지 못했습니다. 블루투스 연결 상태를 확인해 주세요.';
    case 'transport_closed':
      return '블루투스 연결이 끊어졌습니다.';
    case 'timeout':
      return '시계가 제한 시간 안에 응답하지 않았습니다.';
    case 'transport_error':
      return '블루투스 연결에 실패했습니다.';
    case 'protocol_not_matched':
      return '이 기기에서 Xiaomi 데이터 특성(FE95)을 찾지 못했습니다. 다른 기기이거나 지원하지 않는 모델일 수 있어요.';
    case 'notify_failed':
      return '시계의 알림 구독에 실패했습니다. 페어링 또는 암호화가 필요할 수 있어요. 블루투스 설정에서 시계를 페어링한 뒤 다시 시도해 주세요.';
    case 'busy':
      return '이미 연결을 진행 중입니다.';
    default:
      return '인증에 실패했습니다.';
  }
}
