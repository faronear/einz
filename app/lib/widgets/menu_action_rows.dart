import 'package:flutter/material.dart';

import '../brand_logo.dart';

/// 三个菜单（聊天页 / 锁屏页 / 向导页）共用的菜单行：左标签 + 右侧图标。
///
/// [labelStyle] 由各菜单传入：聊天页钉死 13px，向导 / 锁屏沿用各自口径；
/// 这里只统一布局与右侧图标，不擅自改字号（老板 2026-12-04）。

/// 「关于」行：右侧品牌 logo（18，与 devices/退出图标同大小，老板 2026-09-28）。
class MenuAboutRow extends StatelessWidget {
  const MenuAboutRow({
    super.key,
    required this.label,
    required this.labelStyle,
  });

  final String label;
  final TextStyle labelStyle;

  @override
  Widget build(BuildContext context) => _MenuActionRow(
        label: label,
        labelStyle: labelStyle,
        trailing: const BrandLogo(size: 18),
      );
}

/// 「退出本应用」行：右侧退出图标（老板 2026-09-18）。
class MenuExitRow extends StatelessWidget {
  const MenuExitRow({
    super.key,
    required this.label,
    required this.labelStyle,
  });

  final String label;
  final TextStyle labelStyle;

  @override
  Widget build(BuildContext context) => _MenuActionRow(
        label: label,
        labelStyle: labelStyle,
        trailing: Icon(Icons.logout, size: 18, color: labelStyle.color),
      );
}

class _MenuActionRow extends StatelessWidget {
  const _MenuActionRow({
    required this.label,
    required this.labelStyle,
    required this.trailing,
  });

  final String label;
  final TextStyle labelStyle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) => Row(
        children: [
          Text(label, style: labelStyle),
          const Spacer(),
          trailing,
        ],
      );
}
