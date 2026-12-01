import 'package:flutter/material.dart';
import 'package:welkui_flutter/welkui_flutter.dart';

import '../../app/app_theme.dart';
import '../ggl_comic_panel.dart';

/// 极简画板纯图标按钮：统一小占位、高辨识度、内置语义与悬浮提示，适配 WelkUI / Skribble / Forui 三套皮肤。
class BoardIconButton extends StatelessWidget {
  const BoardIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.danger = false,
    this.size = 34,
    this.iconSize = 18,
    this.badgeText,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;
  final bool danger;
  final double size;
  final double iconSize;
  final String? badgeText;

  @override
  Widget build(BuildContext context) {
    final colors = WelkTheme.of(context).resolveColors(context);
    final disabled = onTap == null;
    final fill = active
        ? AppTheme.accentColor(context)
        : (danger
            ? colors.error.withValues(alpha: colors.isDark ? 0.22 : 0.12)
            : AppTheme.surfaceColor(context));
    final fg = active
        ? AppTheme.onAccentColor(context)
        : (danger ? colors.error : AppTheme.inkColor(context));

    return Tooltip(
      message: tooltip,
      child: Semantics(
        label: tooltip,
        button: true,
        enabled: !disabled,
        selected: active,
        child: Opacity(
          opacity: disabled ? 0.38 : 1.0,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  width: size,
                  height: size,
                  alignment: Alignment.center,
                  decoration: AppTheme.selectableTileDecoration(
                    context,
                    selected: active,
                    selectedFill: fill,
                    unselectedFill: fill,
                    radius: 9,
                  ),
                  child: Icon(icon, size: iconSize, color: fg),
                ),
                if (badgeText != null && badgeText!.isNotEmpty)
                  Positioned(
                    top: -4,
                    right: -4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.accentColor(context),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: AppTheme.surfaceColor(context),
                          width: 1.2,
                        ),
                      ),
                      child: Text(
                        badgeText!,
                        style: TextStyle(
                          color: AppTheme.onAccentColor(context),
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          height: 1.1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 单个占位颜色选择按钮（替代旧版 5 色横排占宽），点击后在画布上方弹出悬浮色盘与笔粗选择。
class BoardColorSwatchButton extends StatelessWidget {
  const BoardColorSwatchButton({
    super.key,
    required this.color,
    required this.open,
    required this.onTap,
    this.size = 34,
  });

  final Color color;
  final bool open;
  final VoidCallback onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accentColor(context);
    return Tooltip(
      message: '画笔颜色与粗细',
      child: Semantics(
        label: '画笔颜色与粗细',
        button: true,
        selected: open,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: AppTheme.selectableTileDecoration(
              context,
              selected: open,
              selectedFill: accent.withValues(alpha: 0.16),
              unselectedFill: AppTheme.surfaceColor(context),
              radius: 9,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 19,
                  height: 19,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: open ? accent : Colors.white,
                      width: 2.0,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.18),
                        blurRadius: 2,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  right: 1,
                  bottom: 1,
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceColor(context),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      open
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.keyboard_arrow_up_rounded,
                      size: 9,
                      color: AppTheme.inkColor(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 悬浮色盘与笔触粗细选择面板：紧贴底栏上方弹出，选完即收起，不常驻占用画布空间。
class BoardFloatingColorPopover extends StatelessWidget {
  const BoardFloatingColorPopover({
    super.key,
    required this.colorsList,
    required this.activeColor,
    required this.strokeWidths,
    required this.activeWidthIdx,
    required this.onSelectColor,
    required this.onSelectWidthIdx,
  });

  final List<Color> colorsList;
  final Color activeColor;
  final List<double> strokeWidths;
  final int activeWidthIdx;
  final ValueChanged<Color> onSelectColor;
  final ValueChanged<int> onSelectWidthIdx;

  @override
  Widget build(BuildContext context) {
    final accent = AppTheme.accentColor(context);
    final ink = AppTheme.inkColor(context);
    return GglComicPanel(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      shadowOffset: const Offset(2, 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < colorsList.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelectColor(colorsList[i]),
                  child: Container(
                    width: 26,
                    height: 26,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: colorsList[i],
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: activeColor == colorsList[i]
                            ? accent
                            : AppTheme.borderColor(context),
                        width: activeColor == colorsList[i] ? 2.6 : 1.2,
                      ),
                    ),
                    child: activeColor == colorsList[i]
                        ? const Icon(
                            Icons.check_rounded,
                            size: 14,
                            color: Colors.white,
                          )
                        : null,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < strokeWidths.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Tooltip(
                  message: switch (i) {
                    0 => '细笔触',
                    1 => '中笔触',
                    _ => '粗笔触',
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onSelectWidthIdx(i),
                    child: Container(
                      width: 34,
                      height: 26,
                      alignment: Alignment.center,
                      decoration: AppTheme.selectableTileDecoration(
                        context,
                        selected: activeWidthIdx == i,
                        selectedFill: accent.withValues(alpha: 0.16),
                        unselectedFill: AppTheme.mutedSurfaceColor(context),
                        radius: 7,
                      ),
                      child: Container(
                        width: (strokeWidths[i] * 2.4).clamp(4.0, 14.0),
                        height: (strokeWidths[i] * 2.4).clamp(4.0, 14.0),
                        decoration: BoxDecoration(
                          color: activeWidthIdx == i ? accent : ink,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// 始终悬浮在画布右上角的极简「撤销」图标按钮（不挤占底栏与顶栏，随时一键撤回）。
class BoardFloatingUndoButton extends StatelessWidget {
  const BoardFloatingUndoButton({
    super.key,
    required this.canUndo,
    required this.onUndo,
    this.canRedo = false,
    this.onRedo,
  });

  final bool canUndo;
  final VoidCallback onUndo;
  final bool canRedo;
  final VoidCallback? onRedo;

  @override
  Widget build(BuildContext context) {
    final surface = AppTheme.surfaceColor(context).withValues(alpha: 0.92);
    final border = AppTheme.borderColor(context).withValues(alpha: 0.72);
    final ink = AppTheme.inkColor(context);

    Widget buildBtn({
      required IconData icon,
      required String tooltip,
      required bool enabled,
      required VoidCallback? onTap,
    }) {
      return Tooltip(
        message: tooltip,
        child: Semantics(
          label: tooltip,
          button: true,
          enabled: enabled,
          child: Opacity(
            opacity: enabled ? 1.0 : 0.36,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: enabled ? onTap : null,
              child: Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: surface,
                  shape: BoxShape.circle,
                  border: Border.all(color: border, width: 1.2),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Icon(icon, size: 19, color: ink),
              ),
            ),
          ),
        ),
      );
    }

    if (onRedo == null) {
      return buildBtn(
        icon: Icons.undo_rounded,
        tooltip: '撤销',
        enabled: canUndo,
        onTap: onUndo,
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        buildBtn(
          icon: Icons.undo_rounded,
          tooltip: '撤销',
          enabled: canUndo,
          onTap: onUndo,
        ),
        const SizedBox(width: 6),
        buildBtn(
          icon: Icons.redo_rounded,
          tooltip: '重做',
          enabled: canRedo,
          onTap: onRedo,
        ),
      ],
    );
  }
}
