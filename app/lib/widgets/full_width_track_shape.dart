import 'dart:math' as math;

import 'package:flutter/material.dart';

/// 轴线两端向外伸展的滑块轨道（2026-12-20，dawnWallet 同款）。
///
/// 默认 RoundSliderTrackShape 两端各留半个 thumb 内缩，轴线比两端正下方的
/// 标注更靠里；本 shape 让轴线从标注中心再向外一点，与标注对齐。
///
/// 内缩量从 sliderTheme 派生（与标注定位同源）：
///   inset = max(overlayW/2, thumbW/2) - 4
/// 默认 Material 下 overlayRadius=24、thumbRadius=10 → inset=24-4=20，
/// 点击时 thumb/大圆点比标注中心略靠外、贴近标签外沿。主题/字体尺寸变化时
/// 轴线与标注始终同步、不会错位。
class FullWidthTrackShape extends SliderTrackShape {
  const FullWidthTrackShape();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final trackHeight = sliderTheme.trackHeight ?? 4.0;
    final thumbWidth =
        sliderTheme.thumbShape?.getPreferredSize(true, false).width ?? 0.0;
    final overlayWidth =
        sliderTheme.overlayShape?.getPreferredSize(true, false).width ?? 0.0;
    final inset = math.max(overlayWidth / 2, thumbWidth / 2) - 4;
    return Rect.fromLTWH(
      offset.dx + inset,
      offset.dy + (parentBox.size.height - trackHeight) / 2,
      parentBox.size.width - inset * 2,
      trackHeight,
    );
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    TextDirection textDirection = TextDirection.ltr,
  }) {
    final trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    // 左右各收 2px 圆角半径内的胶囊轨道，视觉上仍延伸到行两端
    final paintRect = Rect.fromLTWH(
      trackRect.left + 2,
      trackRect.top,
      trackRect.width - 4,
      trackRect.height,
    );
    final activeEnd = thumbCenter.dx.clamp(
      paintRect.left,
      paintRect.right,
    );
    final activePaint = Paint()
      ..color = sliderTheme.activeTrackColor ?? Colors.blue;
    final inactivePaint = Paint()
      ..color = sliderTheme.inactiveTrackColor ?? Colors.blueGrey;
    context.canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTRB(paintRect.left, paintRect.top, activeEnd, paintRect.bottom),
        topLeft: const Radius.circular(2),
        bottomLeft: const Radius.circular(2),
      ),
      activePaint,
    );
    context.canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTRB(activeEnd, paintRect.top, paintRect.right, paintRect.bottom),
        topRight: const Radius.circular(2),
        bottomRight: const Radius.circular(2),
      ),
      inactivePaint,
    );
  }
}
