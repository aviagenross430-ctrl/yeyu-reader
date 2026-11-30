import 'package:flutter/material.dart';

/// fqapp-only rating filter on the results heading.
///
/// 官方 MD3 [FilterChip]：点击按 [_thresholds] 顺序切换到下一档评分，
/// [onChanged] 只会收到 0 / 8 / 9 三个离散值，业务逻辑保持不变。
class SearchScoreFilter extends StatelessWidget {
  static const thresholds = <double>[0, 8, 9];

  final bool enabled;
  final double minimumScore;
  final ValueChanged<double> onChanged;

  const SearchScoreFilter({
    super.key,
    required this.enabled,
    required this.minimumScore,
    required this.onChanged,
  });

  static String labelFor(double value) =>
      value == 0 ? '평점 제한 없음' : '${value.toStringAsFixed(0)}점 이상';

  @override
  Widget build(BuildContext context) {
    final value = enabled ? minimumScore : 0.0;
    final index = thresholds.indexOf(value);
    final next = thresholds[(index + 1) % thresholds.length];
    return Semantics(
      container: true,
      label: '평점 필터',
      value: labelFor(value),
      hint: enabled ? '${labelFor(next)}(으)로 전환' : null,
      child: FilterChip(
        key: const Key('search-minimum-score'),
        label: Text(labelFor(value)),
        selected: value > 0,
        showCheckmark: false,
        avatar: const Icon(Icons.tune, size: 16),
        onSelected: enabled ? (_) => onChanged(next) : null,
      ),
    );
  }
}
