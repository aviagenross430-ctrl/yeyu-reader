import 'package:flutter/widgets.dart';

enum PerformanceEffect {
  glass('performanceGlass', '리퀴드 글라스 굴절', '끄면 크림색 경량 바닥판을 사용합니다'),
  blur('performanceBlur', '배경 흐림', '글라스 바닥판과 표지 배경의 실시간 흐림 효과'),
  edgeBlur('performanceEdgeBlur', '스크롤 가장자리 흐림', '페이지 위·아래 및 리더 가장자리의 그라데이션 흐림 효과'),
  motion('performanceMotion', '전환 효과', '페이지 전환, 메뉴 펼침, 콘텐츠 등장 효과'),
  animatedIcons(
    'performanceAnimatedIcons',
    '동적 아이콘',
    '아이콘 등장, 탭, 상태 변화의 부분 동작이며 전환 효과와 별도로 켤 수 있습니다',
  ),
  shelf3d('performanceShelf3d', '입체 책장', '끄면 평면 표지 캐러셀로 바뀌며 책장 보기 설정은 유지됩니다');

  const PerformanceEffect(this.preferenceKey, this.label, this.description);
  final String preferenceKey, label, description;
}

/// The lightweight preset is separate from the normal appearance preferences.
/// Switching it off restores those preferences without rewriting them.
@immutable
class PerformancePreferences {
  const PerformancePreferences({this.enabled = false, this.effects = const {}});
  final bool enabled;
  final Set<PerformanceEffect> effects;

  bool allows(PerformanceEffect effect) => !enabled || effects.contains(effect);
  bool get glass => allows(PerformanceEffect.glass);
  bool get blur => allows(PerformanceEffect.blur);
  bool get edgeBlur => allows(PerformanceEffect.edgeBlur);
  bool get motion => allows(PerformanceEffect.motion);
  bool get animatedIcons => allows(PerformanceEffect.animatedIcons);
  bool get shelf3d => allows(PerformanceEffect.shelf3d);
  bool get needsRuntimeEffects => glass || edgeBlur;

  @override
  bool operator ==(Object other) =>
      other is PerformancePreferences &&
      other.enabled == enabled &&
      other.effects.length == effects.length &&
      other.effects.containsAll(effects);
  @override
  int get hashCode => Object.hash(enabled, Object.hashAllUnordered(effects));
}

class PerformanceScope extends InheritedWidget {
  const PerformanceScope({
    super.key,
    required this.preferences,
    this.explicitReduceMotion,
    required super.child,
  });
  final PerformancePreferences preferences;

  /// The app/system accessibility choice before a performance preset makes
  /// MediaQuery.disableAnimations true for page transitions. Null preserves
  /// the existing MediaQuery contract for isolated widgets and other hosts.
  final bool? explicitReduceMotion;

  static bool reduceMotionOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PerformanceScope>()
          ?.explicitReduceMotion ??
      MediaQuery.disableAnimationsOf(context);
  static PerformancePreferences of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<PerformanceScope>()
          ?.preferences ??
      const PerformancePreferences();
  @override
  bool updateShouldNotify(PerformanceScope oldWidget) =>
      preferences != oldWidget.preferences ||
      explicitReduceMotion != oldWidget.explicitReduceMotion;
}
