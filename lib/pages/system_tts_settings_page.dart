// 系统朗读设置页。
//
// Chrome ported from Wenku8_Flutter (revision ebcd7f1)
// `lib/listening/system_tts_page.dart`: ArchiveFeaturePage-style header,
// engine rows and the archive action vocabulary. The upstream page is a
// sheet panel; fqapp keeps a full route because it is linked from Settings.
//
// Mechanical substitutions:
// - The upstream engine/voice sheet (`SystemSpeechEnginesPanel`, GlassTextButton
//   rows) maps to this page's engine selector and rate slider; fqapp's engine
//   and preference services (`SystemTts`, `SystemTtsPreferences`) are kept.
// - `AppControls.toggle/slider` -> `GlassControls`
//   (`lib/widgets/wenku/glass_controls.dart`).
// - `showNovelFeedback` -> the existing SnackBar messages (same text).
// - Empty/error states use `ContentNotice`, the shared archive state widget.

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../services/audio_floating_routes.dart';
import '../services/system_tts.dart';
import '../theme/md3.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/wenku/wenku_ui.dart';

class SystemTtsSettingsPage extends StatefulWidget {
  const SystemTtsSettingsPage({super.key});

  @override
  State<SystemTtsSettingsPage> createState() => _SystemTtsSettingsPageState();
}

class _SystemTtsSettingsPageState extends State<SystemTtsSettingsPage>
    with WidgetsBindingObserver {
  List<SystemTtsEngine> _engines = const [];
  String? _defaultEngine;
  SystemTtsPreferences _prefs = const SystemTtsPreferences();
  bool _loading = true;
  bool _saving = false;
  String? _error;
  int _generation = 0;

  // Official AudioPlaySettingActivity hides the capsule.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AudioFloatingRouteScope.configure(context, hidden: true);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_saving) _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final prefs = await SystemTtsPreferences.load();
      final data = await SystemTts.engines();
      if (!mounted || generation != _generation) return;
      setState(() {
        _prefs = prefs;
        _engines = data.engines;
        _defaultEngine = data.defaultEngine;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = SystemTts.errorMessage(e);
      });
    }
  }

  Future<void> _save(SystemTtsPreferences prefs) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await prefs.save();
      if (mounted) setState(() => _prefs = prefs);
    } catch (_) {
      if (mounted) {
        md3ShowSnackBar(context, '설정 저장에 실패했습니다. 다시 시도하세요');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _openSettings() async {
    try {
      await SystemTts.openSettings();
    } catch (e) {
      if (mounted) {
        md3ShowSnackBar(context, SystemTts.errorMessage(e));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedMissing =
        _prefs.engine != null &&
        !_engines.any((e) => e.package == _prefs.engine);
    final defaultLabel = _engines
        .where((e) => e.package == _defaultEngine)
        .firstOrNull
        ?.label;
    return ArchiveFeaturePage(
      title: '시스템 낭독',
      code: 'AUDIO / SYSTEM ENGINES',
      child: _loading
          ? const Center(child: CircularProgressIndicator())
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: ListView(
                  padding: featurePadding(context),
                  children: [
                    const SettingsHint(
                      '소설이나 로컬 책 읽기 화면에서 "오디오북"을 누르면 사용할 수 있습니다. 설치된 시스템 TTS '
                      '엔진(예: MultiTTS)을 지원하며 음색과 인터넷 필요 여부는 엔진이 관리합니다.',
                    ),
                    const SizedBox(height: 16),
                    if (_error case final error?)
                      ContentNotice(
                        icon: CupertinoIcons.wifi_exclamationmark,
                        title: '낭독 엔진을 읽을 수 없습니다',
                        message: error,
                        actionLabel: '재시도',
                        onRetry: _load,
                      )
                    else if (_engines.isEmpty)
                      const ContentNotice(
                        icon: CupertinoIcons.volume_off,
                        title: '낭독 엔진을 찾을 수 없습니다',
                        message: '먼저 엔진 앱을 설치하고 중국어 음성을 설정하세요.',
                      )
                    else ...[
                      SettingsPanel(
                        children: [
                          if (selectedMissing)
                            AppText(
                              '이전에 선택한 엔진을 더 이상 사용할 수 없습니다. 다시 선택하세요.',
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.5,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                            ),
                          _enginePicker(selectedMissing, defaultLabel),
                          _ratePicker(),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const SettingsHint(
                        '엔진과 속도 변경은 현재 시스템 낭독을 끄고 다시 시작한 후 적용됩니다.'
                        '일부 엔진은 일시정지 후 현재 문장부터 다시 읽습니다.',
                      ),
                    ],
                    const SizedBox(height: 20),
                    Center(
                      child: TextButton.icon(
                        onPressed: _openSettings,
                        icon: const Icon(CupertinoIcons.settings, size: 17),
                        label: const Text('시스템 음성 설정 열기'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _enginePicker(bool selectedMissing, String? defaultLabel) {
    final missingEngine = selectedMissing ? _prefs.engine : null;
    final options = <String, String>{
      '': '시스템 기본${defaultLabel == null ? '' : ' · $defaultLabel'}',
      for (final engine in _engines) engine.package: engine.label,
      ?missingEngine: '사용할 수 없음 · $missingEngine',
    };
    return DropdownMenu<String>(
      expandedInsets: EdgeInsets.zero,
      initialSelection: _prefs.engine ?? '',
      label: const Text('낭독 엔진'),
      leadingIcon: const Icon(CupertinoIcons.waveform),
      dropdownMenuEntries: [
        for (final option in options.entries)
          DropdownMenuEntry<String>(value: option.key, label: option.value),
      ],
      onSelected: _saving
          ? null
          : (value) {
              if (value == null) return;
              _save(
                SystemTtsPreferences(
                  engine: value.isEmpty ? null : value,
                  rate: _prefs.rate,
                ),
              );
            },
    );
  }

  Widget _ratePicker() {
    final rate = _prefs.rate;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '속도',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Text(
              '${rate.toStringAsFixed(1)}×',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Slider(
          value: rate,
          min: .5,
          max: 3,
          divisions: 25,
          label: '${rate.toStringAsFixed(1)}×',
          onChanged: _saving
              ? null
              : (value) => setState(() {
                  _prefs = SystemTtsPreferences(
                    engine: _prefs.engine,
                    rate: value,
                  );
                }),
          onChangeEnd: _saving
              ? null
              : (value) => _save(
                  SystemTtsPreferences(engine: _prefs.engine, rate: value),
                ),
        ),
      ],
    );
  }
}
