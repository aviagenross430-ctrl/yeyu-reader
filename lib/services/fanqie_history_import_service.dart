import 'platform_channel.dart';
import 'package:flutter/services.dart';

import '../models/fanqie_history.dart';
import 'api_client.dart';
import 'backend_transport.dart';
import 'fanqie_library_import_service.dart';

class FanqieHistoryImportService {
  static const _account = AppMethodChannel('fqapp/fanqie_account');
  static const _files = AppMethodChannel('fqapp/library_backup');

  Future<FanqieHistoryPreview?> loginAndFetch(BackendRequest request) async {
    final cookie = await _account.invokeMethod<String>('login');
    if (request.isCancelled) throw BackendRequestAborted('요청이 취소되었습니다');
    if (cookie == null || cookie.isEmpty) return null;
    return ApiClient.instance.withCancellation(request, () async {
      var offset = 0;
      var count = 0;
      String? deviceId;
      final records = <Map<String, dynamic>>[];
      for (var index = 0; index < 200; index++) {
        if (request.isCancelled) throw BackendRequestAborted('요청이 취소되었습니다');
        Map<String, dynamic> envelope;
        try {
          envelope = await ApiClient.instance.fanqieHistoryPage(
            cookie: cookie,
            offset: offset,
            lastMinReadTimestampMs: 0,
            // The inspected official caller keeps this flag for the whole run.
            firstLoad: true,
            deviceId: deviceId,
          );
        } on ApiException catch (error) {
          // Only fixed messages authored by this local adapter may reach UI.
          const safeMessages = {
            '기록 읽기 매개변수가 유효하지 않거나 너무 깁니다',
            '기록 읽기 매개변수가 유효하지 않습니다',
            '유효한 로그인 상태를 얻지 못했습니다. 공식 페이지에서 다시 로그인하세요',
            '기록 읽기에 필요한 기기를 사용할 수 없습니다. 가져오기를 처음부터 다시 시작하세요',
            '기록 읽기 연결을 초기화할 수 없습니다',
            'Fanqie 기록 인터페이스에 연결할 수 없습니다. 잠시 후 다시 시도하세요',
            'Fanqie가 기록 읽기 요청을 받아들이지 않았습니다. 웹 로그인 상태가 앱 인터페이스와 호환되지 않을 수 있습니다',
            'Fanqie 기록 응답이 너무 커서 읽기를 중단했습니다',
            'Fanqie 기록 응답 형식이 지원되지 않습니다',
            '기록 읽기 권한이 없습니다. 다시 로그인하세요. 웹 계정으로는 앱 기록을 읽지 못할 수 있습니다',
            '응답에 기록 목록이 없어 빈 기록으로 가져오지 않았습니다',
          };
          if (safeMessages.contains(error.message)) {
            throw FormatException(error.message);
          }
          rethrow;
        }
        final selectedDevice = envelope['_fqapp_device_id'];
        if (selectedDevice is! String ||
            selectedDevice.isEmpty ||
            (deviceId != null && selectedDevice != deviceId)) {
          throw const FormatException('기록 읽기 기기가 변경되었습니다. 가져오기를 처음부터 다시 시작하세요');
        }
        deviceId ??= selectedDevice;
        final page = FanqieHistoryPage.parse(envelope);
        if (request.isCancelled) throw BackendRequestAborted('요청이 취소되었습니다');
        count += page.sourceCount;
        if (count > 10000) throw const FormatException('기록이 10000건을 초과하여 가져오지 않았습니다');
        records.addAll(page.records);
        if (!page.hasMore) {
          if (count == 0) {
            throw const FormatException('인터페이스가 빈 기록을 반환했습니다. 계정에 기록이 없는 것인지 웹 로그인 상태가 호환되지 않는 것인지 구분할 수 없어 이 기기에는 쓰지 않았습니다');
          }
          return FanqieHistoryPreview.fromRecords(records, count);
        }
        if (page.sourceCount == 0 || page.nextOffset <= offset) {
          throw const FormatException('기록 페이지가 앞으로 넘어가지 않아 중지했으며 이 기기에는 아직 쓰지 않았습니다');
        }
        offset = page.nextOffset;
      }
      throw const FormatException('기록 페이지가 200페이지를 초과하여 가져오지 않았습니다');
    });
  }

  Future<FanqieHistoryPreview?> pickFile() async {
    final bytes = await _files.invokeMethod<Uint8List>('openBackup');
    return bytes == null ? null : FanqieHistoryPreview.fromBytes(bytes);
  }

  Future<int> merge(FanqieHistoryPreview preview) async {
    final records = [
      for (final record in preview.validated.history)
        {...record, 'author': record['author'] ?? '', 'fanqieImported': true},
    ];
    final result = await FanqieLibraryImportService().merge(
      FanqieImportPreview(records, 0, 0, 0),
    );
    return result.history;
  }

  Future<void> clearSession() => _account.invokeMethod<void>('clearSession');

  Future<void> cancelLogin() async {
    try {
      await _account.invokeMethod<void>('cancelLogin');
    } on PlatformException {
      // Cancellation still aborts Dart/Rust; closing a missing window is best effort.
    } on MissingPluginException {
      // Non-Android hosts have no native login window.
    }
  }
}
