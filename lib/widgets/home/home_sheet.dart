import 'package:flutter/material.dart';

import '../../theme/md3.dart';
import 'home_design.dart';

/// 底部弹层的统一基座：官方 drag handle + 标题 + 关闭 + 可滚动内容。
///
/// 圆角 28dp（M3 extraLarge）、surfaceContainerLow 底色、titleLarge 标题、
/// 官方 Icons.close 关闭按钮与 32×4 drag handle 全部由
/// [showModalBottomSheet] 与 [HomeSheetFrame] 按 M3 规范提供，不再自绘。
class HomeSheetFrame extends StatelessWidget {
  const HomeSheetFrame({
    super.key,
    required this.title,
    required this.children,
    this.closeTooltip = '끄기',
    this.closeKey,
    this.onClose,
    this.maxHeightFactor = 0.82,
    this.contentPadding = const EdgeInsets.fromLTRB(20, 4, 20, 16),
    this.showHandle = true,
    this.scrollKey,
  });

  /// 统一的弹层顶部圆角：官方 M3 bottom sheet = extraLarge (28dp)。
  static const double radius = Md3Shape.extraLarge;

  /// 统一的弹层标题字号。
  static const double titleFontSize = 19;

  final String title;
  final List<Widget> children;
  final String closeTooltip;

  /// 关闭按钮的 key：面板原有的测试 / 无障碍契约（如
  /// `voice_settings_close`）在换到统一基座后仍可沿用。
  final Key? closeKey;

  /// 关闭动作；缺省返回上一页。需要先落盘再关时由调用方传入。
  final VoidCallback? onClose;

  /// 面板最多占屏高的比例，小屏 / 大字号下内容改为内部滚动。
  final double maxHeightFactor;

  /// 内容内边距。放整宽列表（目录、选集）时可传入更小的水平值。
  final EdgeInsetsGeometry contentPadding;
  final bool showHandle;
  final Key? scrollKey;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    // 键盘 + 手势条：内容不压在输入法或系统导航条下面。
    final bottomInset =
        MediaQuery.viewInsetsOf(context).bottom +
        MediaQuery.paddingOf(context).bottom;
    // 圆角 / drag handle / 底色 / 高度都由官方 showModalBottomSheet 负责
    // （showDragHandle + 28dp sheetTop + surfaceContainerLow），这里只承担
    // 标题与可滚动内容，不再自绘拖拽柄和发丝描边。
    return AnimatedContainer(
      // 墨水屏：插值动画会留残影；其余用官方 M3 短动效。
      duration: palette.eink ? Duration.zero : Md3Motion.short4,
      curve: Md3Motion.standard,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * maxHeightFactor,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(context, palette),
              Flexible(
                child: SingleChildScrollView(
                  key: scrollKey,
                  padding: contentPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: children,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Drag handle 由官方 showModalBottomSheet(showDragHandle: true) 绘制
  // （M3 规范 32×4、onSurfaceVariant 12%），不再自绘 36×4 柄。

  Widget _header(BuildContext context, HomePalette palette) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 0, 8, 2),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              color: palette.ink,
            ),
          ),
        ),
        IconButton(
          key: closeKey,
          tooltip: closeTooltip,
          onPressed: onClose ?? () => Navigator.maybePop(context),
          color: palette.ink,
          icon: const Icon(Icons.close, size: 20),
        ),
      ],
    ),
  );
}

/// 以 [HomeSheetFrame] 为基座打开底部弹层。
///
/// 与直接调用 `showModalBottomSheet` 的差别：配色 / 圆角 / 拖拽柄 / 关闭
/// 按钮全部统一，调用方只给标题与内容。[children] 构建的是内容列，等宽
/// 排列；需要局部刷新时在 children 里放 `StatefulBuilder`。
Future<T?> showHomeSheet<T>({
  required BuildContext context,
  required String title,
  required List<Widget> children,
  String? closeTooltip,
  double maxHeightFactor = 0.82,
  EdgeInsetsGeometry contentPadding = const EdgeInsets.fromLTRB(20, 4, 20, 16),
  bool showHandle = true,
  Key? scrollKey,
}) {
  final theme = Theme.of(context);
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: showHandle,
    backgroundColor: theme.colorScheme.surfaceContainerLow,
    elevation: Md3Elevation.level1,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(borderRadius: Md3Shape.sheetTop),
    builder: (sheetContext) => HomeSheetFrame(
      title: title,
      closeTooltip: closeTooltip ?? '끄기',
      maxHeightFactor: maxHeightFactor,
      contentPadding: contentPadding,
      showHandle: false,
      scrollKey: scrollKey,
      children: children,
    ),
  );
}
