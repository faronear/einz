/// 根部锁屏执法器（2026-12-07，方案 A）：
///
/// 此前锁屏逻辑（前台闲置计时 + 后台超时重锁）全部住在 ChatPage 里，且到点时
/// "被弹层/二级页盖着就重排新窗口不硬锁"——后果：进入向导、停留在任何以路由
/// 形式弹出的弹窗（含"验证锁屏码"）上都**永不锁屏**，他人点返回即可看到聊天
/// 历史（老板 2026-12-07 实测报的安全洞）。本类把执法上收到 App 根部：
///
/// - 闲置计时 + 生命周期监听（WidgetsBindingObserver）都挂在这里，与页面无关；
/// - 到点直接在**根 Navigator**（[navigatorKey]）push `LockPage(asOverlay:
///   canDismiss:false)`，无论当前是聊天页、向导还是任何弹窗/弹层，一律盖住；
/// - 交互信号由 main.dart 在 MaterialApp.builder 里包的根 Listener（点/滑）
///   + NotificationListener（滚轮滚动）喂给 [notifyInteraction]；打字仍由
///   ChatPage 的输入框监听补喂（软键盘输入没有指针事件）；
/// - 通话中不锁：[held]（ChatPage 按通话状态翻转）；
/// - 没设锁屏码不锁（老板 2026-09-20 硬规则）：[setPinStatus] 由 PIN 状态
///   确定处（ChatPage._refreshPinStatus / SetupPage 首设）回报。
///
/// 推翻 2026-10-17 的"被盖着不硬锁、重排新窗口"决定：那个取向只考虑了
/// 体验，同时是个安全洞——任何人停在弹层里即可无限期绕过自动锁。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'data/app_lock.dart';
import 'data/local_database.dart';
import 'data/lock_timer.dart';
import 'lock_page.dart';

/// 根部锁屏执法器（单例：一个 App 只有一个根 Navigator / 一份计时）。
class AppLockEnforcer with WidgetsBindingObserver {
  AppLockEnforcer._();

  static final AppLockEnforcer instance = AppLockEnforcer._();

  /// 根 Navigator：main.dart 的 MaterialApp.navigatorKey 传入本 key，
  /// 到点锁屏从这里 push，盖住当前任何页面/弹窗/弹层。
  static final GlobalKey<NavigatorState> navigatorKey =
      GlobalKey<NavigatorState>(debugLabel: 'lockEnforcer');

  final LockTimer _lockTimer = LockTimer();
  Timer? _idleTimer;
  /// enforcer push 的覆盖锁屏是否已显示（防重复 push 竞态）。
  bool _overlayShown = false;
  /// 冷启动锁屏页（StartupGate.home，asOverlay=false）是否显示。它不经过
  /// [_pushOverlay]，但同样是"屏幕已锁"——不纳入状态机的话，idle 计时从 App
  /// 启动就开始，停在冷启动锁屏页上会再叠一层锁屏（2026-12-07 评审）。
  bool _coldStartLockShown = false;
  bool get _lockVisible => _overlayShown || _coldStartLockShown;

  /// 是否已 start（LockPage 用它避免在没挂执法器的普通 widget 测试里改状态）。
  bool get isStarted => _started;
  bool _appResumed = true;
  bool _started = false;

  LocalDatabase? _db;

  /// 本机是否已设置锁屏码。由 PIN 状态确定处回报（[setPinStatus]）；
  /// start 时异步自查一次兜底。
  bool _hasPin = false;

  /// 通话保持豁免：通话中（贴耳息屏）不自动锁。ChatPage 按通话状态翻转。
  bool held = false;

  /// 前台无操作阈值（秒），与后台锁共用一个用户自选值。
  int lockSeconds = kLockSeconds;

  /// PIN / 时长配置变更版本号：任何路径改完锁配置并回报
  /// [setPinStatus]/[setSeconds] 时自增，供顶栏锁按钮等 UI 自查刷新。
  ///
  /// 设/清 PIN 有两条路径（顶栏徽标长按、菜单「锁屏码」行），只靠宿主回调
  /// 通知按钮会漏——聊天页菜单清 PIN 后徽标仍在、点开是"尚未设置锁屏码"
  /// 页（老板 2026-12-07 实测）。统一由执法器广播，按钮监听后自查 DB。
  ///
  /// ⚠️ 约束（2026-12-07 与 dawnWallet 评审对齐）：**广播接收方只自查 DB，
  /// 不回报**。接收方若在回调里再调 setPinStatus/setSeconds，必须带真变守卫
  /// （如 ChatPage._refreshPinStatus 的状态比对），否则"广播→重查→回报→广播"
  /// 无限回环。无条件广播是刻意设计：缓存与库失同步时，真变守卫（拿缓存值
  /// 没变当配置没变）曾让锁按钮不刷新——照搬回旧 bug 前先读这段。
  final ValueNotifier<int> configRevision = ValueNotifier<int>(0);

  /// 启动执法：挂生命周期监听 + 读用户自选时长 + 自查 PIN 状态。
  /// 幂等（重复调用无害）。
  void start({LocalDatabase? db}) {
    _db = db;
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    // 未知（启动极早期/测试环境未发过生命周期事件）按前台算：第一个真实的
    // 生命周期回调会立即校正，宁在启动一瞬多锁一次，不可默认不锁。
    _appResumed =
        state == null || state == AppLifecycleState.resumed;
    _loadSeconds();
    _loadPinStatus();
    _arm();
  }

  /// 仅测试用：清空全部内部状态（单例跨测试互染）。
  void resetForTest() {
    if (_started) WidgetsBinding.instance.removeObserver(this);
    _started = false;
    _idleTimer?.cancel();
    _idleTimer = null;
    _overlayShown = false;
    _coldStartLockShown = false;
    _appResumed = true;
    held = false;
    _heldOwner = null;
    _hasPin = false;
    lockSeconds = kLockSeconds;
    _lockTimer.clear();
  }

  Future<void> _loadSeconds() async {
    final seconds = await AppLockService(_db ?? LocalDatabase.shared)
        .loadLockSeconds();
    lockSeconds = seconds;
    _lockTimer.backgroundLockSeconds = seconds;
    _arm(); // 阈值可能变了：重排当前窗口
  }

  Future<void> _loadPinStatus() async {
    final has = await AppLockService(_db ?? LocalDatabase.shared).isSetup;
    _hasPin = has;
    _arm();
  }

  /// PIN 状态确定/变化（聊天页刷新、向导首设、清除）时回报。
  void setPinStatus(bool has) {
    _hasPin = has;
    _arm();
    // 无条件广播：缓存可能与实际库状态不同步（正是本 bug 的根源），
    // 不能拿"缓存值没变"当"配置没变"。监听方自查 DB 才是唯一真相源。
    configRevision.value++;
  }

  /// 用户自选时长变化（「设置锁屏码」弹窗的滚动轴写入）时回报。
  void setSeconds(int seconds) {
    lockSeconds = seconds;
    _lockTimer.backgroundLockSeconds = seconds;
    _arm();
    // 与 setPinStatus 同款无条件广播：缓存值没变不代表库状态没变（别的路径可能已直写库），监听方自查 DB 才是唯一真相源。
    configRevision.value++;
  }

  /// 冷启动锁屏页（StartupGate.home，asOverlay=false）出现/消失时由 LockPage 回报。
  /// 它和 enforcer push 的覆盖页一样算"屏幕已锁"：期间不排 idle timer；
  /// 解锁进聊天（home 被 pushReplacement）后给一个完整的新窗口。
  void setColdStartLockVisible(bool visible) {
    if (visible) {
      _coldStartLockShown = true;
      _idleTimer?.cancel();
      _idleTimer = null;
      return;
    }
    if (!_coldStartLockShown) return;
    _coldStartLockShown = false;
    _arm();
  }

  /// 通话保持状态变化：由 ChatPage 回报。ChatPage 被销毁时也必须回报 false——
  /// 否则 held 会永久留在 true，idle 计时从此再不布防（2026-12-07 评审；
  /// 原代码只在 ChatPage 的状态回调里翻转，没有兜底）。
  ///
  /// [owner] = 回报方身份（页面实例）：导航栈可短暂共存两个 ChatPage
  /// （pushReplacement 过渡期离场页 dispose 晚于进场页 build），清豁免
  /// （value=false 且 owner 非 null）时只清**该 owner 自己置上的**，防止
  /// 离场页误清新页面的通话豁免（2026-12-07 评审 P3）。owner=null（测试）
  /// 清除时不校验归属。
  void setHeld(bool value, {Object? owner}) {
    if (value) {
      held = true;
      _heldOwner = owner;
      _arm();
      return;
    }
    if (owner != null && _heldOwner != owner) return; // 不是我置的，不清
    held = false;
    _heldOwner = null;
    _arm();
  }

  Object? _heldOwner;

  /// 交互信号（点/滑/滚/打字）：重排闲置窗口到"现在+lockSeconds"。
  void notifyInteraction() {
    _arm();
  }

  /// 立即锁屏（聊天页顶栏按钮等手动锁入口）。
  void lockNow() {
    _pushOverlay();
  }

  /// 安排/重排 idle 计时器。不满足锁条件时直接清掉（不排）。
  void _arm() {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (!_started) return;
    if (!_hasPin) return; // 没设 PIN 不锁（与后台锁同一条硬规则）
    if (!_appResumed) return; // 后台中：交给后台锁路径，回前台再排
    if (held) return; // 通话中不锁
    if (_lockVisible) return; // 锁屏已盖着（覆盖页或冷启动 home）：等解锁再排
    _idleTimer = Timer(Duration(seconds: lockSeconds), _fire);
  }

  void _fire() {
    // 兜底复查：布防后才进通话（held 翻转不重排旧 Timer）的，到点也不锁；
    // 通话结束后由 notifyInteraction 重排新窗口。
    if (held) return;
    _pushOverlay();
  }

  void _pushOverlay() {
    // 冷启动锁屏页（home）已经显示时就别再 push 第二层了
    if (_lockVisible) return;
    final navigator = navigatorKey.currentState;
    if (navigator == null) return;
    _overlayShown = true;
    _idleTimer?.cancel(); // 锁屏盖着期间不计时
    _idleTimer = null;
    navigator
        .push(MaterialPageRoute(
            builder: (_) => const LockPage(asOverlay: true, canDismiss: false)))
        .whenComplete(() {
      _overlayShown = false;
      _arm(); // 解锁成功：重新计时，给一个完整的新窗口
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final wasResumed = _appResumed;
    _appResumed = state == AppLifecycleState.resumed;
    if (wasResumed && state != AppLifecycleState.resumed) {
      // 出向前台：记录后台开始时刻（paused 才算真正离开，2026-10-17 的教训：
      // iOS 回前台序列 inactive→resumed，把 inactive 也记时会覆写后台开始时刻
      // → 永不锁）。同时停掉 idle 计时，后台由后台锁接管。
      _lockTimer.recordBackgrounded(DateTime.now());
      _idleTimer?.cancel();
      _idleTimer = null;
      return;
    }
    if (state == AppLifecycleState.resumed) {
      final relock = _lockTimer.shouldRelock(now: DateTime.now());
      _lockTimer.clear();
      if (relock && _hasPin) {
        _pushOverlay();
        return;
      }
      _arm(); // 未超时回前台：给一个完整的 idle 窗口
    }
  }
}
