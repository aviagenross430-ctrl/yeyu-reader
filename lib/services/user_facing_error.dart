import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'api_client.dart';
import 'backend_transport.dart';

final _hasCuratedText = RegExp(r'[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef]');

/// The message a content page (search, ranks, author, comic, home, detail)
/// shows when a load fails. Raw exceptions can carry signed URLs or backend
/// response bodies — the rule playback_issue.dart states for the player holds
/// everywhere: they must never become the on-screen text. A plain English
/// `TimeoutException after 0:00:20…` in a Chinese UI is the symptom.
// Note: 错误文案映射的取舍(CJK 才透传)与审查批次记录 — 见
// .agents/notes/implemented/bug-fix/2026-09-19-cross-review-batch-fixes.md
String userFacingError(Object error) {
  if (error is ApiException) {
    // The client's own exceptions carry curated Chinese messages ('正文为空',
    // '搜索失败'); a bare upstream code like `NO_THIS_TONE` is not user text.
    final message = error.message.trim();
    if (message.isNotEmpty && _hasCuratedText.hasMatch(message)) return message;
    // The core prefixes a failed device-pool draw with `get device:`
    // (upstream/client.rs). A cold pool registers on the first request, and
    // the registration hosts are the ones DNS blockers tend to drop (#212).
    if (message.startsWith('get device:')) {
      return '기기 등록에 실패했습니다. 네트워크, VPN, 개인 DNS를 확인한 후 다시 시도하세요';
    }
    return '불러오기에 실패했습니다. 잠시 후 다시 시도하세요';
  }
  if (error is TimeoutException) return '불러오기 시간이 초과되었습니다. 네트워크를 확인한 후 다시 시도하세요';
  // The core's own deadline arrives as an abort, not a TimeoutException.
  if (error is BackendRequestAborted && error.timedOut) {
    return '불러오기 시간이 초과되었습니다. 네트워크를 확인한 후 다시 시도하세요';
  }
  if (error is SocketException || error is http.ClientException) {
    // API calls go through the local backend, so a refused loopback
    // connection says nothing about the device's actual connectivity.
    return '네트워크 연결 이상입니다. 잠시 후 다시 시도하세요';
  }
  if (error is FormatException) return '내용 분석에 실패했습니다. 잠시 후 다시 시도하세요';
  return '불러오기에 실패했습니다. 잠시 후 다시 시도하세요';
}
