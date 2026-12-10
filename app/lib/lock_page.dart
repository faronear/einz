import 'dart:async';
import 'widgets/menu_metrics.dart';
import 'dart:io' show exit;

import 'package:flutter/foundation.dart' show clampDouble;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_lock_enforcer.dart';
import 'widgets/about_sheet.dart';
import 'widgets/cancel_button.dart';
import 'widgets/dialog_keyboard.dart';
import 'widgets/menu_action_rows.dart';
import 'widgets/menu_scrim.dart';
import 'widgets/option_picker_sheet.dart';
import 'widgets/wait_frame.dart';
import 'brand_logo.dart';
import 'chat_entry.dart';
import 'data/app_lock.dart';
import 'data/local_database.dart';
import 'data/locale_settings.dart';
import 'l10n/app_localizations.dart';
import 'setup_page.dart';

/// 锁屏内容宽度上限（老板 2026-12-07）：桌面窗口拉宽时输入区不再跟着无限变宽，
/// PIN 不需要很宽。锁屏页与「设置锁屏码」弹窗（chat_page.dart 的
/// _kLockDialogWidthMax）共用这一个源，改这里即可，无需两处同步。
const double kLockContentMaxWidth = 480;

/// 锁屏内容顶部留白的自适应范围（屏高 6% 钳到此区间，老板 2026-12-07）：
/// 桌面全屏/大屏取上限 50，小屏/键盘弹出时落到下限 16。
const double kLockTopGapMin = 16;
const double kLockTopGapMax = 50;

/// 锁屏页：输入 PIN 解密 Space Key 包 → 进入聊天页。
/// 连续错误锁定倒计时（恢复码功能已按老板决策删除）。
///
/// [asOverlay]：true = 覆盖锁屏（手动锁 / 后台切回超时 / 前台 idle 超时，
/// 三个入口共用 chat_page 的 _pushLockOverlay；验证通过 pop 回聊天页，保留消息
/// 状态）；false = 冷启动锁屏（验证通过 pushReplacement 进聊天页）。
/// **两个入口都真验 PIN**（2026-10-23 修：覆盖锁屏曾因早退先于验证而任意码可进）。
///
/// [canDismiss]：false = 严格锁屏——返回手势/返回键都被 PopScope 挡掉，必须输对
/// PIN 才回聊天。**三个入口全传 false**（冷启动锁屏、顶栏手动锁屏、切后台超时
/// 自动锁；老板 2026-09-16 要求"强化安全性"；2026-09-20 实测冷启动与自动锁那两条
/// 漏了，一点返回箭头就能绕过锁屏）。true（默认）仅作兼容保留，生产无调用点。
/// 未设置 PIN（无锁包）时恒定可退，否则会死锁在提示页。
class LockPage extends StatefulWidget {
  const LockPage(
      {super.key, this.asOverlay = false, this.canDismiss = true, this.db});

  final bool asOverlay;

  /// 是否允许不输 PIN 就退出锁屏（返回手势/返回键）。
  final bool canDismiss;

  /// 测试注入用；默认新建（生产路径）。
  final LocalDatabase? db;

  @override
  State<LockPage> createState() => _LockPageState();
}

class _LockPageState extends State<LockPage> {
  late final AppLockService _lock;
  final _pin = TextEditingController();
  final _pinFocus = FocusNode(); // 锁屏激活即聚焦（弹键盘待输入，不用先点一下输入框）
  bool _busy = false;
  String? _error;
  int _lockSeconds = 0;
  Timer? _ticker;
  bool _noLock = false; // 未设置 PIN（无锁包）：锁屏不激活
  // 主菜单展开时给原页面盖蒙版（菜单是上层 route，不受影响）。
  bool _menuOpen = false;

  @override
  void initState() {
    super.initState();
    // 冷启动锁屏（asOverlay=false，StartupGate.home）也是"屏幕已锁"：
    // 期间别让根部执法器排 idle timer，否则停在锁屏页上会再叠一层锁屏。
    // 没挂执法器的普通 widget 测试不参与（避免单例状态跨用例互染）。
    if (!widget.asOverlay && AppLockEnforcer.instance.isStarted) {
      AppLockEnforcer.instance.setColdStartLockVisible(true);
    }
    _lock = AppLockService(widget.db ?? LocalDatabase.shared);
    // 锁屏仅在设置过 PIN（有锁包）时激活：无锁包（向导跳过 PIN 的明文配置）
    // 不显示解锁表单，避免"无法解锁、跳不出去"的死锁
    _lock.isSetup.then((ok) {
      if (mounted && !ok) setState(() => _noLock = true);
    });
    _refreshLockSeconds();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _refreshLockSeconds());
  }

  @override
  void dispose() {
    // 冷启动锁屏离场（解锁 pushReplacement 进聊天 / 无空间回向导）：
    // 回报执法器，给解锁后的聊天一个完整的新 idle 窗口。
    if (!widget.asOverlay && AppLockEnforcer.instance.isStarted) {
      AppLockEnforcer.instance.setColdStartLockVisible(false);
    }
    _ticker?.cancel();
    _pin.dispose();
    _pinFocus.dispose();
    super.dispose();
  }

  Future<void> _refreshLockSeconds() async {
    final s = await _lock.remainingLockSeconds;
    if (!mounted) return;
    if (s != _lockSeconds) {
      setState(() => _lockSeconds = s);
      if (s == 0) {
        // 连续错误锁定倒计时结束 → 输入框重新可用：自动把焦点交还它
        // （否则还得手动点一下输入框才弹键盘）。焦点只能等重建后再给——
        // 本帧里输入框仍是 enabled:false，requestFocus 会被忽略
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _pinFocus.requestFocus();
        });
      }
    }
  }

  Future<void> _enterChat(String pin) async {
    // **先验证、后导航**——两个入口都必须真验 PIN（2026-10-23 修严重回归：
    // 多空间重构 213bc8c4 把 unlockVault 挪进本方法时，asOverlay 的早退留在了
    // 验证之前 → 覆盖锁屏（手动锁/后台锁/idle 锁共用 _pushLockOverlay）输任意
    // 码都能进，5 次错误锁定也一并绕过；冷启动那条一直是真验的，bug 只藏在
    // 覆盖锁屏里）。错码走 unlockVault 的 FormatException → 防爆破计数 + 红字。
    final vault = await _lock.unlockVault(pin);
    if (!mounted) return;
    if (widget.asOverlay) {
      // 覆盖锁屏（手动锁/后台超时/idle 锁）：验证通过 pop 回聊天页，保留消息状态
      Navigator.of(context).pop();
      return;
    }
    // 冷启动锁屏：解锁拿到的是**整个 Vault**（旧单空间包已归一）。
    // 单空间 → 直接进聊天（与旧行为一致）；多空间 → 先给空间列表。
    final active = vault.active;
    if (active == null) {
      // 所有空间都已销毁（含"销毁本通道"挂的 pending 在解锁时被摘掉）→ 回向导。
      // 否则会停在锁屏页无路可走（2026-09-24 修）。
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => SetupPage(db: widget.db)),
      );
      return;
    }
    // 注意：**不要**把 pin 捕获进任何长命闭包（以前的 onManageSpaces 就是这么把锁屏码
    // 长期留在内存里的）。现在聊天页自己就能切空间（不需要 pin），这里只传解锁结果。
    Navigator.of(context).pushReplacement(MaterialPageRoute(
      builder: (_) => buildChatPage(active, db: widget.db),
    ));
  }

  Future<void> _unlock() async {
    if (_busy || _pin.text.isEmpty) return;
    final pin = _pin.text;
    // 位数不足立刻失败，不跑 Argon2id（与 dawnWallet 同款）：最低 6 位是公开
    // 规则，短 PIN 不可能正确，不计失败次数不降低安全性；文案沿用「锁屏码
    // 错误」不暴露位数差异；无计算故不进 _busy（不闪旋转图标）。
    if (pin.length < AppLockService.pinMinLength) {
      setState(() => _error = AppLocalizations.of(context)!.lockPageWrongPin);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    // 先让旋转图标 + 清红字这一帧真正画上屏，再开始验证：Argon2id（pwhash）是
    // 同步 CPU 计算，直接跑会占满 UI isolate，setState 标记的帧迟迟画不出。
    // waitFramePainted 连等两帧，规避"调用时已有一帧在画"的竞态（光标闪烁等）。
    await waitFramePainted();
    if (!mounted) return;
    // 再让旋转图标**实际转几帧**（~150ms）才开始验证：indeterminate spinner
    // 第 0 帧弧长为 0——Argon2id 一跑就冻结 UI isolate 一整秒，不先转几帧，
    // 图标就冻在空白处直到验证结束，看起来像"图标消失"（老板 2026-12-10
    // 连续两轮报消失的根因，与颜色无关；验证本身约 1 秒，此延迟可忽略）。
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (!mounted) return;
    if (!mounted) return;
    try {
      await _enterChat(pin); // 内部走 unlockVault（多空间需要整个 Vault）
      // 成功路径不复位 _busy：_enterChat 只发起 Navigator.pop/pushReplacement，
      // 路由过渡期间本页仍在屏上，保持 _busy=true 直到本页卸载，避免图标提前
      // 消失、按钮 enabled↔disabled 跳变（与 dawnWallet 同款修复）。
    } on AppLockLockedException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false; // 失败放开按钮让用户重试
        _error = AppLocalizations.of(context)!.lockPageTooManyAttempts(e.remainingSeconds);
      });
    } on AppLockException catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context)!;
      // 异常里带的是中文技术串，按机器码取本地化文案再显示
      setState(() {
        _busy = false;
        _error = switch (e.code) {
              AppLockErrorCode.wrongPin => l10n.lockPageWrongPin,
              AppLockErrorCode.noPin => l10n.lockPageNoPinSet,
              AppLockErrorCode.other => l10n.lockPageUnlockFailed(e.message),
            };
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = AppLocalizations.of(context)!.lockPageUnlockFailed('$e');
      });
    }
  }

  /// 顶栏 ☰：语言切换 + 退出应用（与对话页菜单同款布局：标签靠左、
  /// 当前值靠右，标签用 onSurfaceVariant 淡色）。
  Widget _buildMenu(AppLocalizations l10n) {
    return PopupMenuButton<String>(
      // tooltip:'' 压掉 Material 内置默认提示"Show menu/显示菜单"
      // （老板 2026-10-24：删 tooltip 决策的漏网——不传时框架自动加默认）
      tooltip: '',
      // 菜单按钮：框架内部用 InkWell 且不接受 mouseCursor 参数，只能自己包一层
      // （覆盖视觉上的可点区＝图标本身；外圈 12px 留白仍是箭头）
      icon: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: const Icon(Icons.menu),
      ),
      onOpened: () => setState(() => _menuOpen = true),
      onCanceled: () => setState(() => _menuOpen = false),
      onSelected: (value) {
        setState(() => _menuOpen = false);
        // 等菜单 Route 完全关闭再动作（避免 MenuRoute/DialogRoute 交叉卸载断言崩溃）
        Future<void>.delayed(const Duration(milliseconds: 300), () {
          if (!mounted) return;
          if (value == 'locale') _showLocalePicker();
          if (value == 'about') _openAboutPage();
          if (value == 'exit') _showExitAppDialog();
        });
      },
      itemBuilder: (context) {
        // 语言当前值：取实际生效 locale 的语言码 → 中文/English 名
        final langCode = Localizations.localeOf(context).languageCode;
        // 三行菜单的样式与组件均与对话页共用（menu_action_rows.dart）
        return [
          PopupMenuItem(mouseCursor: SystemMouseCursors.click,
            height: kMenuRowHeight,
            value: 'locale',
            child: MenuLocaleRow(
              label: l10n.chatPageMenuLocaleLabel,
              value: kLocaleLabels[langCode] ?? langCode,
            ),
          ),
          const PopupMenuDivider(height: kMenuDividerHeight),
          // 关于与退出一组（都在分割线下方，退出垫底）——与对话页/向导页菜单一致
          PopupMenuItem(mouseCursor: SystemMouseCursors.click,
            height: kMenuRowHeight,
            value: 'about',
            child: MenuAboutRow(label: l10n.chatPageMenuAbout),
          ),
          PopupMenuItem(mouseCursor: SystemMouseCursors.click,
            height: kMenuRowHeight,
            value: 'exit',
            child: MenuExitRow(label: l10n.chatPageMenuExit),
          ),
        ];
      },
    );
  }

  /// 顶栏 🌐：切换界面语言（中文/English，即时生效——
  /// localeNotifier 通知 EinzApp 重建 MaterialApp，锁屏页语言随之刷新）。
  Future<void> _showLocalePicker() async {
    final settings = LocaleSettings(widget.db ?? LocalDatabase.shared);
    final current = await settings.load();
    if (!mounted) return;
    final l10n = AppLocalizations.of(context)!;
    // 不再弹「已切换」通知：界面当场变成新语言，通知多余（老板 2026-12-04）。
    // 与对话页同一个弹层组件（选中项高亮 + 对勾 + 右上关闭钮）。
    await showOptionPickerSheet<void>(
      context: context,
      builder: (ctx) => OptionPickerSheet(
        title: l10n.chatPageMenuLocaleLabel,
        selected: current,
        options: [
          for (final option in kLocaleOptions)
            OptionPickerItem(value: option, label: kLocaleLabels[option]!),
        ],
        onApply: (value, {bool scopeAll = false}) async {
          await settings.save(value);
        },
      ),
    );
  }

  /// 顶栏标题：Logo（点它 = 打开「关于秘境」弹层）+ 页面标题。
  ///
  /// Logo 可点（老板 2026-10-17）：锁屏态也能看版本号/服务器地址/一句话说明——
  /// 顶栏菜单里的「关于秘境」之外，左上角 Logo 本身就是第二个入口（与对话页顶栏
  /// 同款：Tooltip + InkWell + 四周留白）。绕开 AppBar 的 leading：严格锁屏下
  /// 不显示返回箭头，Logo 是标题栏里唯一稳定的常驻图标。
  /// 锁屏页两个形态（无 PIN 提示页 / 解锁页）共用的 AppBar：Logo 标题 + 菜单。
  /// [implyLeading]：严格锁屏不显示返回箭头（点了也会被挡，留着只会误导）。
  PreferredSizeWidget _lockAppBar(AppLocalizations l10n, {bool implyLeading = true}) {
    return AppBar(
      automaticallyImplyLeading: implyLeading,
      // 粉蓝渐变与向导页同款：AppBar 透明浮在渐变上（老板 2026-12-07）
      backgroundColor: Colors.transparent,
      // 渐变顶栏不要 M3 scrolledUnder 表面色（滚动时叠淡灰）
      surfaceTintColor: Colors.transparent,
      // 与其他页面一致：Logo 在标题栏左侧 + 标题（页面中间不再放大 Logo）
      // titleSpacing 8：logo 高亮距左缘与聊天页一致（老板 2026-12-07）
      // actionsPadding：菜单按钮高亮与左缘 logo 高亮对称留边（老板 2026-12-07）
      titleSpacing: 8,
      actionsPadding: const EdgeInsets.only(right: 8),
      title: _buildAppBarTitle(l10n),
      actions: [_buildMenu(l10n)],
    );
  }

  /// 锁屏页整页粉蓝渐变背景（老板 2026-12-07 最小方案：只改背景+输入框白底，
  /// 内容布局保持原始——白卡方案已入库（9669ce0e）可随时换回）。
  ///
  /// 渐变放**最外层**（包 MenuScrim→Scaffold）而非 body 里：body 给子节点
  /// 松约束，Container(渐变) 在 body 里会缩到内容高（实测 251/844，"渐变只盖
  /// 上半屏"根因）；放最外层跟随 Scaffold 撑满（Scaffold 松约束下仍取满），
  /// 且 Scaffold/AppBar 透明后整屏（含状态栏、工具栏后）都是渐变，body 内容
  /// 保持原始位置（无需工具栏占位 spacer）。
  Widget _lockGradient(Widget child) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3BAFFD), Color(0xFFD6529C)],
        ),
      ),
      child: child,
    );
  }

  Widget _buildAppBarTitle(AppLocalizations l10n) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
            mouseCursor: SystemMouseCursors.click,
            borderRadius: BorderRadius.circular(10),
            onTap: _openAboutPage,
            child: const Padding(
              // 给按住/长按的半透明高亮留出边距（否则会紧贴 logo 边缘）
              padding: EdgeInsets.symmetric(horizontal: 8, vertical: 10),
              child: BrandLogo(),
            ),
          ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(l10n.lockPageTitle,
              // 与聊天页标题同字号（chat_page._brandTitle，老板 2026-12-07）
              style: const TextStyle(fontSize: 17),
              maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
    );
  }

  /// 打开「关于秘境」底部弹层（版本号 / 服务器地址 / 一句话说明）。
  /// 地址不进锁包，锁屏态与解锁后读的是同一个 [effectiveServer]，无需附注。
  void _openAboutPage() {
    AboutSheet.show(context);
  }

  /// 退出应用（等价 TUI /exit）：确认后彻底关闭（锁屏页无聊天可回，不回任何页）。
  Future<void> _showExitAppDialog() async {
    final l10n = AppLocalizations.of(context)!;
    final shouldExit = await showEscDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, result) {
          // Esc/系统返回 = 取消（老板 2026-11-26）：maybePop 被 canPop:false
          // 拦下时程序化补一次 pop(false)，等同点取消；点外面仍被
          // barrierDismissible:false 挡住，误触保护不变。
          if (!didPop) Navigator.of(ctx).pop(false);
        },
        child: AlertDialog(
          // 标题居中（老板 2026-09-25：弹窗标题一律居中，不居左）
          title: Center(child: Text(l10n.chatPageExitTitle)),
          content: Text(l10n.chatPageExitMessage),
          actions: [
            CancelButton(
              autofocus: true, // 销毁类弹窗：初始焦点在取消上，Enter 走安全项
              onPressed: () => Navigator.of(ctx).pop(false),
              style: dialogKeyboardFocusStyle(grayButtonStyle()),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              style: dialogKeyboardFocusStyle(FilledButton.styleFrom()),
              child: Text(l10n.chatPageMenuExit),
            ),
          ],
        ),
      ),
    );
    if (shouldExit == true) {
      exit(0);
    }
  }

  /// 锁屏内容统一限宽 + 横向居中 + 顶部自适应留白（老板 2026-12-07）：
  /// [Align] 只管横向居中，纵向仍贴顶（Alignment.topCenter）——保持原来的上下布局；
  /// 窄屏（宽度 < [kLockContentMaxWidth]）时 [ConstrainedBox] 不起限幅作用，
  /// 内容照旧吃满可用宽（与旧行为一致）。
  ///
  /// 顶部留白 = 可用屏高的 6%，钳在 [kLockTopGapMin]~[kLockTopGapMax]：
  /// 桌面全屏/大屏接近 50，输入区不再"挤在上方"；小屏或键盘弹出（可用高度
  /// 骤减，留白随 MediaQuery.viewInsets 自动收缩）时落到 16，输入框不悲观。
  /// 桌面无键盘问题，但同一公式两端都成立，无需按平台分叉。
  Widget _lockBody({required List<Widget> children}) {
    final availableHeight = MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    final topGap = clampDouble(
        availableHeight * 0.06, kLockTopGapMin, kLockTopGapMax);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kLockContentMaxWidth),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Flexible（loose）：空间富余时取满 topGap；小屏/键盘弹出把
              // 可用高度挤到连 16px 都放不下时，留白自动收缩让位、不溢出。
              Flexible(child: SizedBox(height: topGap)),
              ...children,
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // 严格锁屏（canDismiss=false）也不能挡无 PIN 的情况：否则「尚未设置锁屏码」
    // 提示页会死锁——退不出去也解锁不了。无锁包时恒定可退。
    final canDismiss = widget.canDismiss || _noLock;
    // 未设置 PIN（无锁包）：锁屏不激活——提示原因，不显示解锁表单
    if (_noLock) {
      return _lockGradient(MenuScrim(visible: _menuOpen, child: Scaffold(
        backgroundColor: Colors.transparent, // 露出最外层渐变
        appBar: _lockAppBar(l10n),
        body: _lockBody(children: [
          const Icon(Icons.lock_open, size: 56),
          const SizedBox(height: 12),
          Text(l10n.lockPageNoPinSet,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16)),
        ]),
      )));
    }
    final locked = _lockSeconds > 0;
    final lockedPage = PopScope(
      // 手动锁屏（canDismiss=false）：返回手势/返回键不生效，只能输对 PIN 回去
      // （解锁走 _enterChat 的 Navigator.pop——直接 pop 不受 PopScope 限制）
      canPop: canDismiss,
      child: Scaffold(
        backgroundColor: Colors.transparent, // 露出最外层渐变
        appBar: _lockAppBar(l10n, implyLeading: canDismiss),
        body: _lockBody(children: [
          Text(l10n.lockPagePinPrompt,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 24),
          // 连续错误锁定：倒计时提示（原来挂在输入框的 labelText 上，现已移除 label）
          if (locked) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(l10n.lockPageLockedSeconds(_lockSeconds),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.red, fontSize: 13)),
            ),
            // 冻结期间才提示「忘记锁屏码」的恢复路径（老板 2026-10-23）：
            // 忘 PIN = 本设备密钥包密码学上报废（无恢复副本），唯一路径是
            // 卸载重装 + 邀请码 + 共享口令重新加入（服务端判重按 install_uid，
            // 卸载重装换新 uid 才不再撞 ENTRANCE_ALREADY_EXISTS）。
            // 只在冻结时出现：连续输错正说明用户可能真忘了，此刻告知不打断、
            // 不误导；平时挂着反而会暗示"忘 PIN 有捷径"，削弱 PIN 威慑。
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(l10n.lockPageForgotPinHint,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ),
          ],
          TextField(
            controller: _pin,
            // 进入锁屏页即聚焦输入框 → 直接弹键盘等待输入（老板要求 2026-09-14：
            // 此前要手动点一下输入框才出键盘）；冷启动锁屏与后台切回覆盖锁屏都生效
            focusNode: _pinFocus,
            autofocus: true,
            obscureText: true,
            enabled: !locked,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            // 居中 + 大字号 + 字距（老板 2026-09-15）：像输手机验证码那样——
            // PIN 是短数字串，靠左小字既不明显也不好确认位数
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 24, letterSpacing: 8),
            decoration: const InputDecoration(
              // 无 labelText（老板 2026-09-15）：上边框里不再挂"锁屏码"提示——
              // 提示已在上方 lockPagePinPrompt 说过一遍，输入框只管输数字
              border: OutlineInputBorder(),
              // 白底（老板 2026-12-07 最小方案）：渐变上 PIN 输入清晰可见
              filled: true,
              fillColor: Colors.white,
              // 上下加高，字大之后不至于挤边
              contentPadding: EdgeInsets.symmetric(vertical: 18),
            ),
            onSubmitted: (_) => _unlock(),
          ),
          const SizedBox(height: 12),
          FilledButton(
            // busy 时禁用置灰（与其他提交按钮同款体验，老板 2026-12-10）：
            // 此前为让白色旋转图标可见而保持深蓝可点外观，反被误读为「没有
            // 可识别的反馈」。重入另有 _unlock 内部的 _busy 守卫，禁用双保险。
            onPressed: (locked || _busy) ? null : _unlock,
            // 文字前的图标槽等宽（18×18）：闲时解锁图标、忙时旋转图标，
            // 只换图标不动文字，按钮宽度与文字位置始终不变（与 dawnWallet 同款）。
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: _busy
                      ? CircularProgressIndicator(
                          strokeWidth: 2.2,
                          // 禁用态是浅灰底，图标必须用**实色深灰**才可见
                          //（此前 38% 透明度前景色与灰底混在一起几乎隐形）。
                          color: Theme.of(context)
                              .colorScheme
                              .onSurfaceVariant)
                      : const Icon(Icons.lock_open, size: 18),
                ),
                const SizedBox(width: 8),
                Text(l10n.lockPageUnlock),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            // 红字错误居中（老板 2026-12-07：与上方提示文字一致）
            Text(_error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.red, fontSize: 13)),
          ],
        ]),
      ),
    );
    return _lockGradient(MenuScrim(visible: _menuOpen, child: lockedPage));
  }
}
