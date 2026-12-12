import 'package:flutter/material.dart';

/// 弹层左上角的关闭圆钮（老板 2026-10-24；2026-12-11 从右上角移到左上、
/// 往圆弧边角上推，与 dawn 同款）：圆形淡灰底 + 关闭图标，与标题行水平对齐。
/// 各底部弹层（选项/阅后即焚/通道/成员/About 等）左上角各挂一个——弹层本就
/// 支持下滑/点外部关闭，这个钮给鼠标用户一个明确的可见出口（桌面端没有下滑
/// 手势）。
///
/// 放置方式：**不要**把它 Positioned 到标题行的小 Stack 上再用负偏移往角上推
/// ——超出那个 Stack 布局盒的部分不参与命中测试（RenderBox.hitTest 先按自身
/// size 过滤），看着贴在圆弧角、实际只有标题行高度那一条能点、悬停也不变手型
/// （老板 2026-12-12 反馈）。统一用 [SheetFrame] 包住整个弹层内容。
class SheetCloseButton extends StatelessWidget {
  const SheetCloseButton({super.key});

  @override
  Widget build(BuildContext context) {
    return IconButton(
      // 圆形淡灰底（与「添加秘境」等淡灰大按钮同色系）
      style: IconButton.styleFrom(
        backgroundColor: Colors.black.withValues(alpha: 0.05),
        shape: const CircleBorder(),
      ),
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      padding: EdgeInsets.zero,
      iconSize: 18,
      color: Theme.of(context).colorScheme.outline,
      icon: const Icon(Icons.close),
      onPressed: () => Navigator.of(context).pop(),
    );
  }
}

/// 弹层内容 + 左上角关闭圆钮（[SheetCloseButton]）。
///
/// 圆钮必须与**整块弹层内容**同处一个 Stack：这样 Stack 的布局盒 = 整个弹层，
/// 圆钮（含 IconButton 自带的 48x48 命中盒）完整落在盒内，命中测试才完整。
/// 把负偏移钉在标题行那个小 Stack 上时，超出部分既不亮手型也点不到
/// （老板 2026-12-12）。
///
/// 用法：`SheetFrame(child: SafeArea(...))`——内容自己的内边距留在 child 里，
/// 圆钮按弹层左缘 6 / 顶缘 4 定位（与 dawn 同款；可视圆底 32 居中于 48 命中盒，
/// 实际落在 14 / 12）。
class SheetFrame extends StatelessWidget {
  const SheetFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        child,
        const Positioned(left: 6, top: 4, child: SheetCloseButton()),
      ],
    );
  }
}
