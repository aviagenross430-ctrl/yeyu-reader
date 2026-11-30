import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../../services/reader_preferences.dart';
import '../../../theme/md3.dart';
import '../reader_tap_zone_sheet.dart';
import 'reader_settings_state.dart';
import 'reader_typography_settings.dart';
import 'reader_settings_widgets.dart';

/// Actions that close both settings sheets before opening their destination.
enum ReaderMoreSettingsResult { textReplacement, listeningSource }

/// 打开「更多设置」。
///
/// 单独一层约 75% 高的面板，而不是首屏内翻页：改动行距 / 字距时页面还露在
/// 上方，能直接看到实时预览；高度低于首屏，正文不会被完全盖住。
Future<ReaderMoreSettingsResult?> showReaderMoreSettings({
  required BuildContext context,
  required ReaderPreferences initialValue,
  required ValueChanged<ReaderPreferences> onChanged,
  required bool einkOverride,
  required bool oledOverride,
  required bool backgroundLocked,
  bool showListeningSource = false,
}) {
  return md3ShowModalSheet<ReaderMoreSettingsResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => ReaderMoreSettingsSheet(
      initialValue: initialValue,
      onChanged: onChanged,
      einkOverride: einkOverride,
      oledOverride: oledOverride,
      backgroundLocked: backgroundLocked,
      showListeningSource: showListeningSource,
    ),
  );
}

class ReaderMoreSettingsSheet extends StatefulWidget {
  const ReaderMoreSettingsSheet({
    super.key,
    required this.initialValue,
    required this.onChanged,
    this.einkOverride = false,
    this.oledOverride = false,
    this.backgroundLocked = false,
    this.showListeningSource = false,
  });

  final ReaderPreferences initialValue;
  final ValueChanged<ReaderPreferences> onChanged;

  /// 全局墨水屏 / OLED 接管背景时，恢复默认不能悄悄改掉保存的预设。
  final bool einkOverride;
  final bool oledOverride;
  final bool backgroundLocked;
  final bool showListeningSource;

  @override
  State<ReaderMoreSettingsSheet> createState() =>
      _ReaderMoreSettingsSheetState();
}

class _ReaderMoreSettingsSheetState
    extends ReaderSettingsState<ReaderMoreSettingsSheet> {
  @override
  ReaderPreferences get initialPreferences => widget.initialValue;

  @override
  ValueChanged<ReaderPreferences> get onPreferencesChanged => widget.onChanged;

  ReaderThemePreset get _displayPreset {
    if (widget.einkOverride) return ReaderThemePreset.eink;
    if (widget.oledOverride) return ReaderThemePreset.dark;
    return value.themePreset;
  }

  void _apply(ReaderPreferences Function(ReaderPreferences) change) =>
      commitPreferences(change(value));

  bool get _noAnimation =>
      value.pageTurnStyle == ReaderPageTurnStyle.none || value.instantSwipeTurn;

  void _setNoAnimation(bool enabled) {
    commitPreferences(
      value.copyWith(
        pageTurnStyle: enabled
            ? ReaderPageTurnStyle.none
            : ReaderPageTurnStyle.slide,
        instantSwipeTurn: enabled,
      ),
    );
  }

  /// 恢复默认排版：保留亮度与跟随系统；背景被全局模式接管时，也保留用户
  /// 已保存的预设，关闭全局模式后仍回到原来那套背景。
  Future<void> _editTapZones() async {
    final zones = await showReaderTapZoneEditor(
      context: context,
      initialZones: value.tapZones,
      preset: _displayPreset,
    );
    if (zones != null && mounted) {
      _apply((current) => current.copyWith(tapZones: zones));
    }
  }

  @override
  Widget build(BuildContext context) {
    final preset = _displayPreset;
    return ReaderSettingsSheetFrame(
      preset: preset,
      title: '더보기 설정',
      closeTooltip: '더보기 설정 닫기',
      scrollKey: const ValueKey('reader-more-settings-scroll'),
      maxHeightFactor: 0.75,
      onClose: flushPreferences,
      children: [
        const ReaderSettingsSectionHeader(title: '레이아웃'),
        ReaderTypographySettings(
          value: value,
          onChanged: commitPreferences,
          backgroundLocked: widget.backgroundLocked,
        ),
        const ReaderSettingsDivider(),
        const ReaderSettingsSectionHeader(title: '조작'),
        ReaderSettingsNavRow(label: '탭 영역', onTap: _editTapZones),
        ReaderSettingsSwitchRow(
          label: '볼륨 키로 페이지 넘김',
          value: value.volumeKeyTurn,
          onChanged: (on) =>
              _apply((current) => current.copyWith(volumeKeyTurn: on)),
        ),
        ReaderSettingsSwitchRow(
          label: '연속 읽기',
          value: value.continuousReading,
          onChanged: (on) =>
              _apply((current) => current.copyWith(continuousReading: on)),
        ),
        _autoTurnSecondsRow(),
        ReaderSettingsSwitchRow(
          label: '애니메이션 없이 넘김',
          value: _noAnimation,
          onChanged: _setNoAnimation,
        ),
        const ReaderSettingsDivider(),
        const ReaderSettingsSectionHeader(title: '표시'),
        _infoModeRow(),
        ReaderSettingsSwitchRow(
          label: '시스템 상태 표시줄',
          value: value.showSystemStatusBar,
          onChanged: (on) =>
              _apply((current) => current.copyWith(showSystemStatusBar: on)),
        ),
        ReaderSettingsSwitchRow(
          label: '하단 내비게이션 바',
          value: value.showSystemNavigationBar,
          onChanged: (on) => _apply(
            (current) => current.copyWith(showSystemNavigationBar: on),
          ),
        ),
        ReaderSettingsSwitchRow(
          label: '단락 댓글 말풍선',
          value: value.showParagraphBubbles,
          onChanged: (on) =>
              _apply((current) => current.copyWith(showParagraphBubbles: on)),
        ),
        ReaderSettingsSwitchRow(
          key: const ValueKey('reader-dialogue-highlight'),
          label: '본문 대화 강조',
          value: value.dialogueHighlight,
          onChanged: (on) =>
              _apply((current) => current.copyWith(dialogueHighlight: on)),
        ),
        if (value.dialogueHighlight) _dialogueStyleRow(),
        ReaderSettingsSwitchRow(
          label: '화면 항상 켜기',
          value: value.keepScreenOn,
          onChanged: (on) =>
              _apply((current) => current.copyWith(keepScreenOn: on)),
        ),
        if (widget.einkOverride || value.themePreset == ReaderThemePreset.eink)
          _einkRefreshRow(),
        const ReaderSettingsDivider(),
        _listeningSection(),
        const ReaderSettingsDivider(),
        ..._videoSettings(),
        const ReaderSettingsDivider(),
        ReaderSettingsNavRow(
          label: '본문 치환',
          icon: LucideIcons.replace,
          onTap: () =>
              Navigator.pop(context, ReaderMoreSettingsResult.textReplacement),
        ),
      ],
    );
  }

  Widget _dialogueStyleRow() => ReaderSettingsRow(
    label: '대화 스타일',
    child: ReaderSettingsChipRow(
      children: [
        for (final style in ReaderDialogueHighlightStyle.values)
          ReaderSettingsChip(
            key: ValueKey('reader-dialogue-style-${style.name}'),
            label: switch (style) {
              ReaderDialogueHighlightStyle.automatic => '자동',
              ReaderDialogueHighlightStyle.background => '배경',
              ReaderDialogueHighlightStyle.underline => '밑줄',
            },
            selected: value.dialogueHighlightStyle == style,
            onTap: () => _apply(
              (current) => current.copyWith(dialogueHighlightStyle: style),
            ),
          ),
      ],
    ),
  );

  List<Widget> _videoSettings() => [
    const ReaderSettingsSectionHeader(title: '각색 드라마'),
    ReaderSettingsSwitchRow(
      label: '읽기 화면에 "보기" 플로팅 버튼 표시',
      value: value.showVideoButton,
      onChanged: (on) =>
          _apply((current) => current.copyWith(showVideoButton: on)),
    ),
    ReaderSettingsSwitchRow(
      label: '읽는 챕터에 맞춰 각색 드라마 재생',
      value: value.videoChapterSync,
      onChanged: (on) =>
          _apply((current) => current.copyWith(videoChapterSync: on)),
    ),
  ];

  Widget _listeningSection() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const ReaderSettingsSectionHeader(title: '听书'),
      if (widget.showListeningSource)
        ReaderSettingsNavRow(
          label: '오디오북 방식',
          icon: LucideIcons.headphones,
          onTap: () =>
              Navigator.pop(context, ReaderMoreSettingsResult.listeningSource),
        ),
      ReaderSettingsSwitchRow(
        label: '넘김 따라가기',
        value: value.listeningFollow,
        onChanged: (on) =>
            _apply((current) => current.copyWith(listeningFollow: on)),
      ),
      ReaderSettingsSwitchRow(
        label: '낭독 문장 강조',
        value: value.narrationHighlight,
        onChanged: (on) =>
            _apply((current) => current.copyWith(narrationHighlight: on)),
      ),
      // 高亮样式：背景色块 / 文字下划线，或「自动」（墨水屏下划线、其余背景）。
      // 高亮色板：第一枚「自动」跟随当前背景派生（背景同色系深一档），
      // 后面是可选的固定色。关掉高亮时不必展示。
      if (value.narrationHighlight) ...[
        ReaderSettingsRow(label: '강조 스타일', child: _highlightStylePicker()),
        ReaderSettingsRow(label: '강조 색상', child: _highlightColorPicker()),
      ],
    ],
  );

  /// 高亮样式选择：null = 自动（墨水屏下划线，其余背景色块）。
  Widget _highlightStylePicker() {
    final selected = value.narrationHighlightStyle;

    Widget chip(int? style, String label) {
      return Padding(
        padding: const EdgeInsets.only(right: 10),
        child: ChoiceChip(
          key: ValueKey('reader-narration-style-${style ?? 'auto'}'),
          label: Text(label),
          selected: selected == style,
          onSelected: (_) => _apply(
            (current) => style == null
                ? current.copyWith(autoNarrationHighlightStyle: true)
                : current.copyWith(narrationHighlightStyle: style),
          ),
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      );
    }

    return Wrap(
      children: [
        chip(null, '자동'),
        chip(ReaderPreferences.narrationHighlightStyleWash, '배경'),
        chip(ReaderPreferences.narrationHighlightStyleUnderline, '밑줄'),
      ],
    );
  }

  /// 高亮底色选择：null = 自动（跟随背景派生），其余为
  /// [ReaderPreferences.narrationHighlightPresets] 里的固定色。
  Widget _highlightColorPicker() {
    final scheme = Theme.of(context).colorScheme;
    final selected = value.narrationHighlightColor;

    Widget dot(int? argb) {
      final active = selected == argb;
      final color = argb == null
          ? Color.alphaBlend(
              scheme.onSurface.withValues(alpha: 0.10),
              scheme.surfaceContainerLow,
            )
          : Color(argb);
      return Padding(
        padding: const EdgeInsets.only(right: 10),
        child: InkWell(
          key: ValueKey('reader-narration-color-${argb ?? 'auto'}'),
          borderRadius: BorderRadius.circular(18),
          onTap: () => _apply(
            (current) => argb == null
                ? current.copyWith(autoNarrationHighlightColor: true)
                : current.copyWith(narrationHighlightColor: argb),
          ),
          child: Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(
                color: active ? scheme.primary : scheme.outlineVariant,
                width: active ? 2 : 1,
              ),
            ),
            child: argb == null
                ? Icon(Icons.auto_awesome, size: 13, color: scheme.primary)
                : null,
          ),
        ),
      );
    }

    return Wrap(
      children: [
        dot(null),
        for (final argb in ReaderPreferences.narrationHighlightPresets)
          dot(argb),
      ],
    );
  }

  Widget _autoTurnSecondsRow() => ReaderSettingsRow(
    label: '자동 넘김',
    child: ReaderSettingsChipRow(
      children: [
        for (final seconds in const [3, 5, 10, 20, 30])
          ReaderSettingsChip(
            key: ValueKey('reader-auto-turn-$seconds'),
            label: '$seconds초',
            selected: value.autoTurnSeconds == seconds,
            onTap: () =>
                _apply((current) => current.copyWith(autoTurnSeconds: seconds)),
          ),
      ],
    ),
  );

  Widget _infoModeRow() => ReaderSettingsRow(
    label: '읽기 정보',
    child: ReaderSettingsChipRow(
      children: [
        for (final mode in ReaderInfoMode.values)
          ReaderSettingsChip(
            key: ValueKey('reader-info-${mode.name}'),
            label: switch (mode) {
              ReaderInfoMode.hidden => '끄기',
              ReaderInfoMode.compact => '간단히',
              ReaderInfoMode.detailed => '자세히',
            },
            selected: value.readingInfoMode == mode,
            onTap: () =>
                _apply((current) => current.copyWith(readingInfoMode: mode)),
          ),
      ],
    ),
  );

  Widget _einkRefreshRow() => ReaderSettingsRow(
    label: '전체 화면 새로고침',
    child: ReaderSettingsStepper(
      key: const ValueKey('einkRefreshInterval'),
      value: value.einkRefreshInterval == 0
          ? '끄기'
          : '${value.einkRefreshInterval}페이지',
      decreaseTooltip: '새로고침 간격 줄이기',
      increaseTooltip: '새로고침 간격 늘리기',
      onDecrease: value.einkRefreshInterval > 0
          ? () => _apply(
              (current) => current.copyWith(
                einkRefreshInterval: current.einkRefreshInterval - 1,
              ),
            )
          : null,
      onIncrease: value.einkRefreshInterval < 100
          ? () => _apply(
              (current) => current.copyWith(
                einkRefreshInterval: current.einkRefreshInterval + 1,
              ),
            )
          : null,
    ),
  );
}
