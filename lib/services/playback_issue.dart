import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'api_client.dart';
import 'native_player.dart';

/// User-facing explanations only. Raw exceptions can contain signed video URLs
/// or backend response bodies and must never become the on-screen message.
enum PlaybackIssue {
  network('네트워크 연결 이상', 'Wi-Fi 또는 모바일 네트워크를 확인하고 연결이 정상일 때 다시 시도하세요.'),
  timeout('불러오기 시간 초과', '네트워크나 영상 응답이 느립니다. 잠시 후 다시 시도하세요.'),
  unavailable('영상을 지금은 재생할 수 없습니다', '재생 주소가 만료되었을 수 있습니다. 다시 시도해 새 주소를 받거나 다른 회차로 바꾸세요.'),
  service('재생 서비스를 지금은 사용할 수 없습니다', '잠시 후 다시 시도하거나 먼저 다른 회차를 보세요.'),
  decoding('영상 분석에 실패했습니다', '영상 형식이 지원되지 않을 수 있습니다. 다시 시도하거나 다른 회차로 바꾸세요.'),
  unknown('재생 실패', '다시 시도하거나 다른 회차로 바꾸세요.'),
  empty('재생할 수 있는 회차가 없습니다', '돌아가서 다른 작품을 시도해 보세요.');

  final String title;
  final String message;

  const PlaybackIssue(this.title, this.message);

  static PlaybackIssue fromError(Object error) {
    if (error is TimeoutException) return timeout;
    if (error is NativePlaybackException) {
      final status = error.httpStatusCode;
      // The native crypto reader also reports successful 200/206 responses.
      // Those describe the last transfer, not the cause of a decoder failure.
      if (status != null && status >= 400 && status <= 599) {
        return _fromHttpStatus(status);
      }
      // Media3 PlaybackException codes, retained by the native event bridge.
      return switch (error.errorCode ?? 0) {
        2001 => network, // IO_NETWORK_CONNECTION_FAILED
        2002 => timeout, // IO_NETWORK_CONNECTION_TIMEOUT
        2004 || 2005 => unavailable, // HTTP status / missing file
        2003 || >= 3001 && <= 3004 || >= 4001 && <= 4005 => decoding,
        _ => unknown,
      };
    }
    if (error is ApiException) {
      if (error.statusCode case final int status) {
        return _fromHttpStatus(status);
      }
      return error.message == '获取播放地址失败' ? unavailable : service;
    }
    if (error is http.ClientException) {
      // API calls use a local backend. A refused loopback connection says
      // nothing about whether Wi-Fi or mobile data is connected.
      final host = error.uri?.host;
      if (host == '127.0.0.1' || host == 'localhost' || host == '::1') {
        return service;
      }
      return network;
    }
    if (error is SocketException) return network;
    return unknown;
  }

  static PlaybackIssue _fromHttpStatus(int status) => switch (status) {
    408 || 504 => timeout,
    429 || >= 500 && <= 599 => service,
    401 || 403 || 404 || 410 || 416 => unavailable,
    _ => unknown,
  };
}
