import 'package:flutter/material.dart';

/// 带等待态的提交按钮（老板 2026-12-11）：onPressed 正常时显示 [child] 文字，
/// busy 时整个文字换成小号旋转圈（不伸缩按钮高度）——用户能一眼看出
/// 「正在做、别连点」，直到提交的异步工作成功或失败。
///
/// 用法与 FilledButton 对齐：`onPressed: null` = 禁用（等待结束自动恢复）。
class BusySubmitButton extends StatelessWidget {
  const BusySubmitButton({
    super.key,
    required this.busy,
    required this.onPressed,
    required this.child,
    this.style,
    this.autofocus,
  });

  /// true = 正在等待异步工作完成，文字换成旋转圈
  final bool busy;

  final VoidCallback? onPressed;

  final Widget child;

  final ButtonStyle? style;

  final bool? autofocus;

  @override
  Widget build(BuildContext context) {
    // busy 时强制禁用：防连点（原各处 `onPressed: _busy ? null : ...` 的语义）
    final effectiveOnPressed = busy ? null : onPressed;
    return FilledButton(
      style: style,
      autofocus: autofocus ?? false,
      onPressed: effectiveOnPressed,
      child: busy
          ? // 旋转圈比按钮文字略矮：12×12 + 行高收紧，按钮高度不变
          Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  // 默认 onPrimary 白圈：在 FilledButton 实底上看得清
                  color: Theme.of(context).colorScheme.onPrimary,
                ),
              ),
            )
          : child,
    );
  }
}
