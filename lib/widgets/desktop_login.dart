import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:webview_windows/webview_windows.dart';

class DesktopLogin extends StatefulWidget {
  const DesktopLogin({super.key});
  static final _controller = WebviewController();
  static Future<void>? _initializing;
  static VoidCallback? _cancel;
  static Future<void> _initialize() => _initializing ??=
      (() async {
        final root = await getApplicationSupportDirectory();
        final profile = await Directory(
          '${root.path}/webview',
        ).create(recursive: true);
        await WebviewController.initializeEnvironment(
          userDataPath: profile.path,
        );
        await _controller.initialize();
      })().catchError((Object e) {
        _initializing = null;
        throw e;
      });
  static Future<String?> open(BuildContext context) async {
    await _initialize();
    if (!context.mounted) return null;
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const DesktopLogin(),
    );
  }

  static void cancel() => _cancel?.call();
  static Future<void> clearSession() async {
    await _initialize();
    await _controller.clearCookies();
    await _controller.clearCache();
  }

  @override
  State<DesktopLogin> createState() => _DesktopLoginState();
}

class _DesktopLoginState extends State<DesktopLogin> {
  String _hint = 'Fanqie 공식 웹페이지에서 로그인과 인증을 마친 뒤 "책장 읽기"를 누르세요. 계정은 읽기에만 사용됩니다.';
  bool _reading = false;
  StreamSubscription<String>? _navigation;
  @override
  void initState() {
    super.initState();
    DesktopLogin._cancel = () {
      if (mounted) Navigator.pop(context);
    };
    _navigation = DesktopLogin._controller.url.listen((url) {
      final uri = Uri.tryParse(url);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          ![
            'fanqienovel.com',
            'snssdk.com',
            'bytedance.com',
            'zijieapi.com',
          ].any((host) => uri.host == host || uri.host.endsWith('.$host'))) {
        unawaited(DesktopLogin._controller.stop());
        if (mounted) setState(() => _hint = '공식 로그인 도메인을 벗어나는 것을 차단했습니다.');
      }
    });
    unawaited(
      DesktopLogin._controller.setPopupWindowPolicy(
        WebviewPopupWindowPolicy.deny,
      ),
    );
    unawaited(
      DesktopLogin._controller.loadUrl(
        'https://fanqienovel.com/main/writer/login',
      ),
    );
  }

  @override
  void dispose() {
    DesktopLogin._cancel = null;
    _navigation?.cancel();
    super.dispose();
  }

  Future<void> _read() async {
    if (_reading) return;
    setState(() => _reading = true);
    try {
      final result = await DesktopLogin._controller.getFanqieCookies();
      final cookies = (result['cookies'] as List? ?? []).whereType<Map>().where(
        (cookie) {
          final domain = (cookie['domain'] as String? ?? '').replaceFirst(
            RegExp(r'^\.'),
            '',
          );
          return domain == 'fanqienovel.com' ||
              domain.endsWith('.fanqienovel.com');
        },
      ).toList();
      if (!cookies.any(
        (cookie) =>
            ['sessionid', 'sessionid_ss', 'sid_tt'].contains(cookie['name']) &&
            (cookie['value'] as String? ?? '').isNotEmpty,
      )) {
        if (mounted) setState(() => _hint = '유효한 로그인 상태를 얻지 못했습니다. 먼저 공식 로그인을 완료하세요.');
        return;
      }
      final value = cookies.map((c) => '${c['name']}=${c['value']}').join('; ');
      if (value.length > 12 * 1024) throw StateError('cookie size');
      if (mounted) Navigator.pop(context, value);
    } catch (_) {
      if (mounted) setState(() => _hint = '공식 로그인 상태를 읽을 수 없습니다. 다시 시도하세요.');
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(24),
    child: SizedBox(
      width: 1000,
      height: 700,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Fanqie 공식 로그인 · 읽기 전용 가져오기',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          Expanded(
            child: Webview(
              DesktopLogin._controller,
              permissionRequested: (_, _, _) async =>
                  WebviewPermissionDecision.deny,
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(child: Text(_hint)),
                const SizedBox(width: 16),
                FilledButton(
                  onPressed: _reading ? null : _read,
                  child: Text(_reading ? '읽는 중…' : '책장 읽기'),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
