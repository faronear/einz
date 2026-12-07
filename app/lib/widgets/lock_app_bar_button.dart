import 'package:flutter/material.dart';

import '../app_lock_enforcer.dart';
import '../data/app_lock.dart';
import '../data/local_database.dart';
import '../data/lock_timer.dart' show kLockSeconds;

/// 顶栏锁屏徽标的档位文字：**只用量纲单位** d/h/m/s（老板 2026-09-24：不用中文
/// 单位——横向更省，也不随界面语言变化），取能整除的最大单位。与聊天页
/// 阅后即焚徽标（chat_page._burnBadgeText）同一规则——注意不是
/// formatBurnDuration 的中文文案（顶栏徽标旁若出现「1 分钟」会与弹窗标题/
/// 轴下标注撞字）。
String lockAppBarBadgeText(int seconds) {
  if (seconds >= 86400 && seconds % 86400 == 0) return '${seconds ~/ 86400}d';
  if (seconds >= 3600 && seconds % 3600 == 0) return '${seconds ~/ 3600}h';
  if (seconds >= 60 && seconds % 60 == 0) return '${seconds ~/ 60}m';
  return '${seconds}s';
}

/// 顶栏锁屏按钮（聊天页/向导页共用，2026-12-07 抽取）：锁图标 + 锁屏时长标签。
/// 单击=立即锁屏（根部 AppLockEnforcer.lockNow）；长按=锁屏码设置/清除弹窗
/// （[onConfigure] 由宿主注入——弹窗需要重加密的 Space Key 包，向导/聊天各自
/// 提供）。仅本机已设 PIN 时显示；PIN/时长状态自查自治（宿主无需回传），
/// 并监听 [AppLockEnforcer.configRevision]——菜单等其他路径改 PIN 也会即时出现/消失。
class LockAppBarButton extends StatefulWidget {
  const LockAppBarButton({super.key, this.db, this.onConfigure});

  /// 测试注入用；默认 [LocalDatabase.shared]（与 LockPage.db 同款约定）。
  final LocalDatabase? db;

  /// 长按回调：打开锁屏码设置/清除弹窗。完成后组件自动重查 PIN/时长状态
  /// （设置/清除/改时长后按钮标签即时刷新）。
  final Future<void> Function()? onConfigure;

  @override
  State<LockAppBarButton> createState() => _LockAppBarButtonState();
}

class _LockAppBarButtonState extends State<LockAppBarButton> {
  bool _hasPin = false;
  int _lockSeconds = kLockSeconds;

  @override
  void initState() {
    super.initState();
    // 监听执法器配置变更：设/清 PIN 有顶栏长按、菜单两条路径，且改完都会
    // 集中回报执法器（showSetLockDialogFor）。只靠长按回调自查会漏掉菜单
    // 路径——老板实测"菜单清 PIN 后徽标仍在、点开是无 PIN 锁屏页"。
    AppLockEnforcer.instance.configRevision.addListener(_onConfigChanged);
    _reload();
  }

  /// 执法器广播配置变更 → 重新读库自查（DB 是唯一真相源）。
  void _onConfigChanged() => _reload();

  @override
  void dispose() {
    AppLockEnforcer.instance.configRevision.removeListener(_onConfigChanged);
    super.dispose();
  }

  Future<void> _reload() async {
    final service = AppLockService(widget.db ?? LocalDatabase.shared);
    final hasPin = await service.isSetup;
    // 借鉴 dawnWallet（2026-12-07）：确认仍无 PIN（按钮隐藏中）时不再读时长——
    // 向导/启动页等隐藏场景少一半无谓 DB I/O，也少在未注入 db 的测试里
    // 实例化 LocalDatabase.shared 的机会。
    var seconds = _lockSeconds;
    if (hasPin || _hasPin) {
      seconds = await service.loadLockSeconds();
    }
    if (!mounted) return;
    setState(() {
      _hasPin = hasPin;
      _lockSeconds = seconds;
    });
  }

  Future<void> _configure() async {
    await widget.onConfigure?.call();
    await _reload(); // 设置/清除/改时长后标签即时刷新
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasPin) return const SizedBox.shrink();
    // 单击=立即锁屏；长按=锁屏码设置弹窗（老板 2026-11-21）。
    // IconButton 没有长按回调，包 GestureDetector 补上。样式对齐阅后即焚
    // 顶栏标记（chat_page._buildBurnBadge）：图标 + 时长量纲文字（d/h/m/s）。
    return GestureDetector(
      onLongPress: widget.onConfigure == null ? null : _configure,
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        borderRadius: BorderRadius.circular(16),
        onTap: () => AppLockEnforcer.instance.lockNow(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_outline, size: 24),
              const SizedBox(width: 1),
              Text(lockAppBarBadgeText(_lockSeconds),
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }
}
