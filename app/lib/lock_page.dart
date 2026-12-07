import 'dart:async';
import 'widgets/menu_metrics.dart';
import 'dart:io' show exit;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'widgets/about_sheet.dart';
import 'widgets/cancel_button.dart';
import 'widgets/dialog_keyboard.dart';
import 'widgets/menu_action_rows.dart';
import 'widgets/menu_scrim.dart';
import 'widgets/option_picker_sheet.dart';
import 'brand_logo.dart';
import 'chat_entry.dart';
import 'data/app_lock.dart';
import 'data/local_database.dart';
import 'data/locale_settings.dart';
import 'l10n/app_localizations.dart';
import 'setup_page.dart';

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
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final pin = _pin.text;
      await _enterChat(pin); // 内部走 unlockVault（多空间需要整个 Vault）
      if (!mounted) return;
    } on AppLockLockedException catch (e) {
      if (!mounted) return;
      setState(() => _error = AppLocalizations.of(context)!.lockPageTooManyAttempts(e.remainingSeconds));
    } on AppLockException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = AppLocalizations.of(context)!.lockPageUnlockFailed('$e'));
    } finally {
      if (mounted) setState(() => _busy = false);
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

  /// 锁屏页 body：粉蓝渐变 + 白色内容卡（向导页同款，老板 2026-12-07）。
  /// extendBodyBehindAppBar 下 AppBar 浮在渐变上，内容从工具栏高度下方开始；
  /// 白卡保证表单/红字错误在渐变上的可读性（向导页白卡同理由）。
  ///
  /// **Expanded 撑起渐变必须留**：body 给子节点的是松约束，Container(渐变)
  /// 在松约束下缩到子高度——没有撑高元素时渐变只剩内容高（实测 ~250），
  /// 下半屏露底色（2026-12-07 真机"渐变只盖上半屏"）。向导页
  /// Container(渐变)→Column→Expanded 是同款已验证结构。
  /// SingleChildScrollView 防溢出：键盘弹出压缩可视区时框架自动把聚焦的
  /// PIN 输入框滚进可视区（向导页卡片同款手法）。
  Widget _lockBodyCard(Widget child) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3BAFFD), Color(0xFFD6529C)],
        ),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 工具栏高度减 16：白卡上提一点，减少键盘弹出时被推的几率
              // （老板 2026-12-07）。工具栏底部 16pt 是空区（24pt 图标垂直
              // 居中占 16–40），卡片上缘探进来不与 logo/标题/菜单相碰。
              const SizedBox(height: kToolbarHeight - 16),
              Expanded(
                child: SingleChildScrollView(
                  child: Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x33000000), // 柔和投影（渐变上浮起）
                          blurRadius: 24,
                          offset: Offset(0, 10),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.all(20),
                    child: child,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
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

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // 严格锁屏（canDismiss=false）也不能挡无 PIN 的情况：否则「尚未设置锁屏码」
    // 提示页会死锁——退不出去也解锁不了。无锁包时恒定可退。
    final canDismiss = widget.canDismiss || _noLock;
    // 未设置 PIN（无锁包）：锁屏不激活——提示原因，不显示解锁表单
    if (_noLock) {
      return MenuScrim(visible: _menuOpen, child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: _lockAppBar(l10n),
        body: _lockBodyCard(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.lock_open, size: 56),
              const SizedBox(height: 12),
              Text(l10n.lockPageNoPinSet,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 16)),
            ],
          ),
        ),
      ));
    }
    final locked = _lockSeconds > 0;
    final lockedPage = PopScope(
      // 手动锁屏（canDismiss=false）：返回手势/返回键不生效，只能输对 PIN 回去
      // （解锁走 _enterChat 的 Navigator.pop——直接 pop 不受 PopScope 限制）
      canPop: canDismiss,
      child: Scaffold(
        extendBodyBehindAppBar: true,
        appBar: _lockAppBar(l10n, implyLeading: canDismiss),
        body: _lockBodyCard(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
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
                  // 上下加高，字大之后不至于挤边
                  contentPadding: EdgeInsets.symmetric(vertical: 18),
                ),
                onSubmitted: (_) => _unlock(),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: locked || _busy ? null : _unlock,
                child: Text(l10n.lockPageUnlock),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: Colors.red, fontSize: 13)),
              ],
            ],
          ),
        ),
      ),
    );
    return MenuScrim(visible: _menuOpen, child: lockedPage);
  }
}
