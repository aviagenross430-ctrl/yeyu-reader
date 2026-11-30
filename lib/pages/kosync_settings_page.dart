import 'dart:async';

import 'package:flutter/material.dart';

import '../services/kosync/kosync_client.dart';
import '../services/kosync/kosync_preferences.dart';
import '../services/kosync/kosync_sync_service.dart';
import '../theme/md3.dart';
import '../widgets/settings/settings_widgets.dart';

/// 阅读进度同步（kosync）设置页。
///
/// 同步走的是 KOReader 用的那套 kosync 协议，所以同一个同步服务器既能给
/// 页屿用，也能给 KOReader 用。服务器可以是官方的公共服务，也可以是用户
/// 自己起的 `koreader-sync-server`（局域网里常见）。
///
/// 口令只保存 MD5：协议本身也只用 MD5 鉴权，明文口令没有上传的必要，
/// 留着反而多一份泄露面。
class KosyncSettingsPage extends StatefulWidget {
  const KosyncSettingsPage({super.key});

  @override
  State<KosyncSettingsPage> createState() => _KosyncSettingsPageState();
}

class _KosyncSettingsPageState extends State<KosyncSettingsPage> {
  final TextEditingController _serverController = TextEditingController();
  final TextEditingController _userController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _deviceController = TextEditingController();

  bool _enabled = false;
  bool _busy = false;
  bool _obscurePassword = true;
  String _status = '';
  bool _statusOk = false;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    // 填好的地址与账号不点任何按钮也要留住：保存不依赖界面，离开时补写一次。
    unawaited(_save(enabled: null));
    _serverController.dispose();
    _userController.dispose();
    _passwordController.dispose();
    _deviceController.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final prefs = KosyncPreferences.instance;
    await prefs.load();
    if (!mounted) return;
    setState(() {
      _enabled = prefs.enabled.value;
      _serverController.text = prefs.serverUrl.value;
      _userController.text = prefs.username.value;
      _deviceController.text = prefs.deviceName.value;
    });
  }

  /// 把界面上填的内容存进配置。
  ///
  /// 口令框留空表示不改口令——已经存过 MD5 的用户不必每次进来都重输。
  Future<void> _save({required bool? enabled}) async {
    final prefs = KosyncPreferences.instance;
    await prefs.setServerUrl(_serverController.text);
    await prefs.setUsername(_userController.text);
    await prefs.setDeviceName(_deviceController.text);
    final password = _passwordController.text;
    if (password.isNotEmpty) {
      await prefs.setPassword(password);
      _passwordController.clear();
    }
    if (enabled != null) await prefs.setEnabled(enabled);
    KosyncSyncService.instance.invalidate();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = '';
      _statusOk = false;
    });
    try {
      await action();
    } on KosyncException catch (error) {
      if (!mounted) return;
      setState(() {
        _status = error.localizedMessage;
        _statusOk = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _status = '작업 실패: $error';
        _statusOk = false;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testConnection() async {
    await _run(() async {
      await _save(enabled: null);
      final ok = await KosyncSyncService.instance.verifyCredentials();
      if (!mounted) return;
      setState(() {
        _status = ok ? '연결되었으며 계정을 사용할 수 있습니다' : '연결되었지만 서버가 이 계정을 인정하지 않았습니다';
        _statusOk = ok;
      });
    });
  }

  Future<void> _register() async {
    await _run(() async {
      await _save(enabled: null);
      await KosyncSyncService.instance.registerAccount();
      if (!mounted) return;
      setState(() {
        _status = '등록되었습니다. 이제 휴대폰에서 이 계정으로 진행 기록을 동기화할 수 있습니다';
        _statusOk = true;
      });
    });
  }

  /// 清掉本地保存的账号与口令。服务器上的记录不受影响。
  Future<void> _clearAccount() async {
    final confirmed = await showSettingsConfirmDialog(
      context: context,
      title: '계정 정보 지우기',
      message: '로컬에 저장된 계정과 암호가 삭제되며, 필요하면 다시 입력해야 합니다. 서버의 기록에는 영향이 없습니다.',
      confirmLabel: '지우기',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(() async {
      await KosyncPreferences.instance.clear();
      KosyncSyncService.instance.invalidate();
      _passwordController.clear();
      if (!mounted) return;
      _userController.clear();
      setState(() {
        _enabled = false;
        _status = '로컬 계정 정보를 지웠습니다';
        _statusOk = true;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SettingsScaffold(
      title: '읽기 진행 동기화',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          SettingsGroupCard(
            children: [
              SettingsRow(
                icon: Icons.cloud_sync_outlined,
                title: '진행 동기화 사용',
                subtitle: '어느 챕터까지 읽었는지 서버에 동기화합니다',
                trailing: SettingsSwitch(
                  value: _enabled,
                  onChanged: _busy
                      ? null
                      : (value) async {
                          await _save(enabled: value);
                          if (mounted) setState(() => _enabled = value);
                        },
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SettingsGroupCard(
            showDividers: false,
            children: [
              _field(
                controller: _serverController,
                label: '동기화 서버 주소',
                hint: KosyncPreferences.defaultServerUrl,
                keyboardType: TextInputType.url,
              ),
              _field(
                controller: _userController,
                label: '계정',
                hint: '서버에 등록한 계정 이름',
              ),
              _field(
                controller: _passwordController,
                label: '암호',
                hint: 'MD5만 저장되며 평문은 기기에 남지 않습니다',
                obscure: _obscurePassword,
                suffix: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              _field(
                controller: _deviceController,
                label: '기기 이름',
                hint: '동기화 기록에 표시되는 기기 이름',
              ),
            ],
          ),
          const SizedBox(height: 14),
          SettingsGroupCard(
            children: [
              SettingsRow(
                icon: Icons.wifi_tethering,
                title: '연결 테스트',
                subtitle: '현재 계정으로 서버에 한 번 인증해 봅니다',
                enabled: !_busy,
                trailing: _busy
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.chevron_right),
                onTap: _busy ? null : _testConnection,
              ),
              SettingsRow(
                icon: Icons.person_add_alt,
                title: '계정 등록',
                subtitle: '서버에 이 계정을 만듭니다',
                enabled: !_busy,
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : _register,
              ),
              SettingsRow(
                icon: Icons.delete_outline,
                title: '계정 정보 지우기',
                subtitle: '로컬에 저장된 계정과 암호를 삭제하며 서버의 데이터에는 영향이 없습니다',
                enabled: !_busy,
                trailing: const Icon(Icons.chevron_right),
                onTap: _busy ? null : _clearAccount,
              ),
            ],
          ),
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _statusOk
                    ? scheme.primaryContainer
                    : scheme.errorContainer,
                borderRadius: BorderRadius.circular(Md3Shape.large),
              ),
              child: Text(
                _status,
                style: TextStyle(
                  color: _statusOk
                      ? scheme.onPrimaryContainer
                      : scheme.onErrorContainer,
                ),
              ),
            ),
          ],
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '동기화 서버는 공식 공용 서비스를 입력하거나 직접 구축한 서비스 주소를 입력할 수 있습니다.'
              '로컬 네트워크의 서비스는 http://로 시작하는 주소를 입력하세요. 예: '
              'http://192.168.1.10:7200.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    String? hint,
    TextInputType? keyboardType,
    bool obscure = false,
    Widget? suffix,
  }) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: TextField(
        controller: controller,
        obscureText: obscure,
        keyboardType: keyboardType,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          border: const OutlineInputBorder(),
          suffixIcon: suffix,
          isDense: true,
        ),
      ),
    );
  }
}
