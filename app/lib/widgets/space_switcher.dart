import 'dart:async';
import 'dart:typed_data';

import 'package:einz_shared/einz_shared.dart';
import 'package:flutter/material.dart';

import '../chat_entry.dart';
import '../data/app_lock.dart';
import '../data/local_database.dart';
import '../data/server_config.dart';
import '../data/space_session.dart';
import '../data/vault_session.dart';
import '../l10n/app_localizations.dart';
import '../setup_page.dart';
import 'pin_prompt.dart';
import 'scrollable_card_area.dart';
import 'sheet_close_button.dart';

/// 空间选择结果：选中某个空间，或"去新建/加入一个空间"。
class SpacePick {
  const SpacePick.space(this.spaceId) : add = false;
  const SpacePick.add()
      : spaceId = null,
        add = true;

  final String? spaceId;
  final bool add;
}

/// 把 [spaces] 按 [order]（拖拽存下的 spaceId 顺序）重排：弹层卡片与聊天页
/// 横滑切换共用同一个顺序口径。没出现在 order 里的空间（新加入的）排最后，
/// 其间保持原相对顺序。
List<AppLockPayload> orderedSpaces(
    List<AppLockPayload> spaces, List<String> order) {
  return [...spaces]..sort((a, b) {
      final oa = order.indexOf(a.spaceId), ob = order.indexOf(b.spaceId);
      if (oa == ob) return 0;
      if (oa < 0) return 1;
      if (ob < 0) return -1;
      return oa.compareTo(ob);
    });
}

/// 卡片间距（横竖同值）+ 每行张数。
const double _kCardSpacing = 12;
const int _kCardsPerRow = 3;

/// 弹层**内容区**的最大宽度：modal bottom sheet 在 M3 下把内容限在 640，窗口再宽也不再长
/// （实测 800 / 1600 宽的视口，内容区都是 640、居中）。
const double _kSheetMaxWidth = 640;

/// 弹层内容区左右的内边距（下面 Padding 的 16）。
const double _kSheetHPadding = 16;

/// 卡片边长上限 = **弹层最大宽度**下"一行 3 张"的边长：608 − 两条 12 的间距，再均分
/// 3 份 = 194.67（`_cardSizeFor` 向下取整到 194，右边最多余 2px）。
///
/// 老板 2026-09-26：桌面窗口拉宽到弹层不再增长之后，卡片也不能先停止增长——原来上限
/// 硬写 160，宽窗口下三张卡只铺到 504，右边空一大截。手机上可用宽度够不到它，
/// 不影响"一行正好 3 张"。
/// 「更多通道」弹层有一份同口径的 `_entranceCardMaxSize`（chat_page.dart），改一处要改两处。
const double _kCardMaxSize = (_kSheetMaxWidth -
        _kSheetHPadding * 2 -
        _kCardSpacing * (_kCardsPerRow - 1)) /
    _kCardsPerRow;

/// 一张卡片的边长：由弹层**可用宽度反算**，保证一行正好放下 [_kCardsPerRow] 张
/// （老板 2026-09-24：iPhone 16 上固定 120 时，2 张空太多、3 张放不下）。
/// 向下取整，避免浮点误差把最后一张挤到下一行。
double _cardSizeFor(double availableWidth) {
  final raw =
      (availableWidth - _kCardSpacing * (_kCardsPerRow - 1)) / _kCardsPerRow;
  return raw.floorToDouble().clamp(64.0, _kCardMaxSize).toDouble();
}


/// 弹出「选择秘境」弹层：**小卡片瀑布流**（每张卡片 = 一个已加入的空间，写对方名字；
/// 右上角未读数字角标；当前空间描边 + 打勾），底部一条「＋ 新建/加入空间」通往第一屏。
///
/// 为什么是弹层而不是页面（老板 2026-09-22 定）：切换空间**不再需要锁屏码**——"当前空间"
/// 落在明文键上（见 `AppLockService.setActiveSpace`），其它空间的凭证已经在内存会话里
/// （[VaultSession]），聊天页自己就能完成"切到另一个空间"，不必跳出去再回来。
Future<SpacePick?> showSpacePicker(
  BuildContext context, {
  LocalDatabase? db,
  ApiClient? api,
}) async {
  final database = db ?? LocalDatabase.shared;
  // **顺序必须在弹层第一帧之前拿到**（老板 2026-12-12：拖拽排序之后，每次打开
  // 「我的秘境」10 个空间都要当着重排一遍）。原因：顺序是异步读出来的，而卡片用
  // AnimatedPositioned 按槽位绝对定位——先按 Vault 原序铺一帧，等顺序读回来再
  // 挪到保存的槽位，那 200ms 就是肉眼可见的"开场重排"。以前没拖拽时两者恰好
  // 同序，这个多余的一帧看不出来；有了自定义顺序它每次都现形。
  // 代价只是开弹层前多一次本地 key-value 读（亚毫秒级），比让卡片飞一次划算。
  final order = await AppLockService(database).loadSpaceOrder();
  if (!context.mounted) return null;
  return showModalBottomSheet<SpacePick>(
    context: context,
    // 允许弹层用到满窗高（与「我的通道」弹层同口径，老板 2026-10-02）：
    // 默认上限 9/16 屏时窗口一开始缩小弹层就跟着缩；开了之后弹层高度保持
    // 到窗口压到其上边沿才一起往下压，矮窗由卡片区内滚吸收。
    isScrollControlled: true,
    builder: (_) => _SpacePickerSheet(
      db: database,
      api: api,
      initialOrder: order,
    ),
  );
}

/// 空间切换转场时长（老板 2026-12-09：300ms 一闪而过看不清，改长让转场更显眼）。
/// 左右两向共用：只改右滑会变成一快一慢，节奏不一致。
const Duration _kSpaceSwitchTransition = Duration(milliseconds: 500);

/// 切到另一个空间（**不需要锁屏码**）：更新明文键 → 用该空间的凭证**替换**当前聊天页。
///
/// `pushReplacement` 而不是 push：等价于"进入另一个空间"（重连 WS、重新同步、重建头像
/// 缓存），路由上也不留旧聊天页——旧页的数据可能已经因退出空间被删掉了。
///
/// [enterFromLeft]：横滑切换用（老板 2026-12-08）——右滑回上一个空间时新页**从左滑入**，
/// 与默认的"从右进入"对称；不传走同款时长的 `_SpaceSwitchRoute`。
Future<void> switchToSpace(
  BuildContext context,
  String spaceId, {
  LocalDatabase? db,
  bool enterFromLeft = false,
}) async {
  await AppLockService(db ?? LocalDatabase.shared).setActiveSpace(spaceId);
  final payload = VaultSession.current?.active;
  if (payload == null || payload.spaceId != spaceId) return; // 会话里没有：交给上层
  if (!context.mounted) return;
  await Navigator.of(context).pushReplacement(
      enterFromLeft
          ? _SlideFromLeftRoute(
              builder: (_) => buildChatPage(payload, db: db))
          : _SpaceSwitchRoute(builder: (_) => buildChatPage(payload, db: db)),
  );
}

/// 默认「从右滑入」方向，只拉长时长、视觉沿用 Material 默认——本次只要求转场更显眼，
/// 不连动画风格一起改（老板 2026-12-09）。
class _SpaceSwitchRoute<T> extends MaterialPageRoute<T> {
  _SpaceSwitchRoute({required super.builder});

  @override
  Duration get transitionDuration => _kSpaceSwitchTransition;

  @override
  Duration get reverseTransitionDuration => _kSpaceSwitchTransition;
}

/// 新页**从左侧滑入**的替换转场：右滑切上一个空间时的方向感（默认 push 永远从右进，
/// 左右滑看起来一个样，老板 2026-12-08 反馈不舒服）。
class _SlideFromLeftRoute<T> extends PageRouteBuilder<T> {
  _SlideFromLeftRoute({required WidgetBuilder builder})
      : super(
          pageBuilder: (context, animation, secondaryAnimation) =>
              builder(context),
          transitionDuration: _kSpaceSwitchTransition,
          reverseTransitionDuration: _kSpaceSwitchTransition,
          transitionsBuilder: (_, animation, _, child) {
            final slide = Tween<Offset>(
                begin: const Offset(-1, 0), end: Offset.zero)
                .animate(CurvedAnimation(
                    parent: animation, curve: Curves.easeOutCubic));
            return SlideTransition(position: slide, child: child);
          },
        );
}

/// 横滑快速切换（老板 2026-12-08）：在当前空间左右滑，按「我的秘境」弹层的
/// 拖拽顺序切到相邻空间，**循环没有尽头**（最后一个再左滑回到第一个，反之亦然）。
/// delta = +1 左滑（下一个）/ -1 右滑（上一个）。只有 1 个空间时无事发生。
Future<void> switchAdjacentSpace(
  BuildContext context, {
  required int delta,
  LocalDatabase? db,
}) async {
  final vault = VaultSession.current;
  if (vault == null) return;
  final lock = AppLockService(db ?? LocalDatabase.shared);
  final spaces = orderedSpaces(
      vault.spaces, await lock.loadSpaceOrder());
  if (spaces.length < 2) return;
  final currentId = vault.active?.spaceId;
  final cur = spaces.indexWhere((s) => s.spaceId == currentId);
  // 当前空间不在列表（理论上不会）：+1 视作从"第 -1 格"出来，仍落到首/尾
  final next = spaces[((cur < 0 ? 0 : cur) + delta) % spaces.length];
  if (!context.mounted) return;
  // 右滑（delta=-1）回上一个空间：新页从左滑入，方向感与滑动方向一致
  await switchToSpace(context, next.spaceId,
      db: db, enterFromLeft: delta < 0);
}

/// 「新建 / 加入空间」：**先过一次锁屏码**，再进第一屏（向导）。
///
/// 为什么要锁屏码：新增空间要把新凭证写进**加密锁包**（`addSpace` 必须给 pin），而弹层与
/// 聊天页都刻意不持有 pin（见 `widgets/pin_prompt.dart`）。老板 2026-09-22 定：整机清空
/// 太危险、不呈现给用户；但"往锁屏保护的身份里加一个空间"理应现验一次锁屏码。
Future<void> addSpaceFlow(
  BuildContext context, {
  LocalDatabase? db,
  ApiClient? api,
}) async {
  final database = db ?? LocalDatabase.shared;
  final lock = AppLockService(database);
  String? pin;
  if (await lock.isSetup) {
    if (!context.mounted) return;
    pin = await promptLockCode(context, db: database);
    if (pin == null || !context.mounted) return; // 取消
  }
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute(
    builder: (_) => SetupPage(
      db: db,
      existingPin: pin, // 已有锁：向导不再问一次锁屏码
      onCompleted: (context, payload) async {
        await lock.addSpace(payload, pin: pin); // 新空间成为当前空间
        if (!context.mounted) return;
        Navigator.of(context).pop(); // 关掉向导 → 回到聊天页
        if (!context.mounted) return;
        await switchToSpace(context, payload.spaceId, db: db); // 换进新空间
      },
    ),
  ));
}

/// 解绑/销毁全部空间后的「回向导」入口（2026-12-10 修）：**先进向导，完成时再索取
/// 锁屏码**——向导立刻取代已解绑空间的聊天页（不再让 PIN 弹窗盖在死页上，Esc 取消
/// 也停在向导），PIN 弹窗在向导完成页上出现。向导内通过实时查库识别"已设锁"，凭证
/// 的加密锁包写入（[AppLockService.addSpace]）由这里在完成回调里做。
///
/// [pin] 传入 = 调用方刚验证过锁屏码（冷启动锁屏解锁路径），完成时不再让人输第二次。
/// 未设锁（明文模式）：向导内 savePlain 已落盘并发布 VaultSession，回调只管切页。
Future<void> pushSetupFlow(
  BuildContext context, {
  LocalDatabase? db,
  String? pin,
  bool clearStack = true,
}) async {
  final database = db ?? LocalDatabase.shared;
  final lock = AppLockService(database);
  final nav = Navigator.of(context);
  final route = MaterialPageRoute(
    builder: (_) => SetupPage(
      db: db,
      existingPin: pin,
      onCompleted: (wizardContext, payload) async {
        if (await lock.isSetup) {
          if (!wizardContext.mounted) return;
          // escCloses:false（老板 2026-12-10）：验证是写入加密锁包的必经闸门，
          // 取消毫无意义只会卡在向导页——无 Cancel 按钮、Esc/返回全部无效。
          final p = await promptLockCode(wizardContext, db: database, escCloses: false);
          if (p == null || !wizardContext.mounted) {
            // 取消：留在向导完成页，可再点「开始聊天」重新验证
            throw const AppLockException('已取消：未验证锁屏码，新空间未写入本机');
          }
          await lock.addSpace(payload, pin: p);
        }
        if (!wizardContext.mounted) return;
        await switchToSpace(wizardContext, payload.spaceId, db: db); // 进新空间聊天页
      },
    ),
  );
  if (clearStack) {
    // 向导是唯一页面：旧聊天页/锁屏栈全部清掉
    await nav.pushAndRemoveUntil(route, (r) => false);
  } else {
    await nav.pushReplacement(route);
  }
}

class _SpacePickerSheet extends StatefulWidget {
  const _SpacePickerSheet({
    required this.db,
    this.api,
    this.initialOrder = const [],
  });

  final LocalDatabase db;
  final ApiClient? api;

  /// 弹层显示**之前**就读好的拖拽顺序（showSpacePicker 传入）。
  /// 有了它，卡片第一帧就摆在保存的槽位上——否则会先按 Vault 原序铺一帧，
  /// 再动画挪到保存顺序（老板 2026-12-12 报的"每次打开都要重排一遍"）。
  final List<String> initialOrder;

  @override
  State<_SpacePickerSheet> createState() => _SpacePickerSheetState();
}

class _SpacePickerSheetState extends State<_SpacePickerSheet> {
  Map<
      String,
      ({
        String name,
        String peerName,
        String peerGender,
        String peerMemberId,
        bool peerJoined,
        bool isGroup,
        List<SpaceMemberBrief> others,
      })> _names = {};
  Map<String, int> _unread = {};
  String? _activeId;

  /// 按拖拽顺序排好的空间列表（拖拽中的实时重排只动它，松手才落库）。
  /// **initState 里就按 [widget.initialOrder] 排好**，第一帧即正确槽位：
  /// 不再有"先按 Vault 原序铺一帧、再动画挪位"的开场重排。
  List<AppLockPayload> _orderedSpaces = const [];

  @override
  void initState() {
    super.initState();
    _orderedSpaces = orderedSpaces(
        VaultSession.current?.spaces ?? const <AppLockPayload>[],
        widget.initialOrder);
    _load();
  }

  Future<void> _load() async {
    final lock = AppLockService(widget.db);
    final rows = await widget.db.select(widget.db.spaces).get();
    final out = <
        String,
        ({
          String name,
          String peerName,
          String peerGender,
          String peerMemberId,
          bool peerJoined,
          bool isGroup,
          List<SpaceMemberBrief> others,
        })>{};
    for (final row in rows) {
      var name = row.name;
      var peerName = row.peerName;
      var peerGender = '';
      // 性别只在 per-space 资料里（Spaces 表没这一列）→ 一律读一次（本空间 key-value，开销可忽略）
      final p = await lock.loadProfile(spaceId: row.spaceId);
      peerGender = (p['peerGender'] as String?) ?? '';
      if (name.isEmpty && peerName.isEmpty) {
        // Spaces 行还没被 saveProfile 写过（旧空间）：名字也一并回退 per-space 资料
        name = (p['memberName'] as String?) ?? '';
        peerName = (p['peerName'] as String?) ?? '';
      }
      out[row.spaceId] = (
        name: name,
        peerName: peerName,
        peerGender: peerGender,
        // 与 peerName/peerGender 同源：都是这份 per-space 资料里的并列字段。
        // 取不到（还没连过服务端 / 对方还没加入）→ 空串：卡片显示默认头像。
        peerMemberId: (p['peerMemberId'] as String?) ?? '',
        // 对方是否已入网：**只有明确的 false 才显示「待加入」**（null = 本机还没判断过，
        // 什么都不说——宁可少显示，也不要把"还没刷新"误报成"对方没来"）。
        peerJoined: (p['peerJoined'] as bool?) != false,
        // 空间类型（'duo' | 'group'）：创建时定死、永不改变，落在 per-space 资料里
        // （见 app_lock.saveProfile 的 mode 参数）。老记录没有这个键 → 回退 duo。
        isGroup: ((p['mode'] as String?) ?? 'duo') == 'group',
        // 除我之外的成员（按加入先后）：群组卡片平铺 2×2 用。老记录/离线还没拉过
        // → 空列表（卡片退回"单一头像 + 待加入"那套）
        others: [
          for (final m in (p['otherMembers'] as List<dynamic>? ?? const []))
            if (m is Map)
              (memberId: (m['id'] as String?) ?? '', name: (m['name'] as String?) ?? ''),
        ],
      );
    }
    final vault = VaultSession.current;
    final activeId = vault == null ? null : await lock.resolveActiveSpaceId(vault);
    // **名字先上屏**（老板 2026-10-07）：名字/性别/头像 id 全是本地数据，不该等网络——
    // 以前和未读数一起 setState，生产环境网络慢时卡片先显示一串 spaceId 很久才换成人名。
    // 拖拽顺序（老板 2026-12-08）也是本地数据：按它重排卡片，没排过的新空间排最后。
    final order = await lock.loadSpaceOrder();
    final ordered = orderedSpaces(vault?.spaces ?? const <AppLockPayload>[], order);
    if (!mounted) return;
    setState(() {
      _names = out;
      _activeId = activeId;
      _orderedSpaces = ordered;
    });
    // 未读：服务端派生（GET /messages/unread），逐个空间 best-effort。
    // **走各空间的会话**（不是裸 token）：会话 24h 过期，拿 Vault 里那份旧 token 直接
    // 请求会 401 → 被 catchError 吞成 0 → 未读角标静默消失（2026-09-26 修）。
    // 与名字拆开：网络慢/失败只影响角标，不再拖累名字显示。
    final client = widget.api ?? ApiClient(effectiveServer);
    final spaces = vault?.spaces ?? const <AppLockPayload>[];
    final counts = await Future.wait([
      for (final s in spaces)
        (s.token ?? '').isEmpty
            ? Future.value(0)
            : SpaceSessions.ofPayload(s, db: widget.db)
                .call((t) => client.unreadCount(t))
                .catchError((_) => 0),
    ]);
    if (!mounted) return;
    setState(() {
      _unread = {for (var i = 0; i < spaces.length; i++) spaces[i].spaceId: counts[i]};
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // 可变副本（orderedSpaces 返回的是拷贝）：拖拽落定时要 removeAt/insert。
    final spaces = _orderedSpaces;
    return SafeArea(
      child: Padding(
        // 顶边 0：标题自己的 Padding 负责上 14 留白（同参照弹层）
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 标题**居中**、上 14 下 10（老板 2026-09-25：与「界面语言」/「界面主题」
            // /「附件存储」/「阅后即焚」弹层标题的居中与留白口径对齐）；
            // 右上角关闭圆钮与标题行水平对齐（老板 2026-10-24）——Stack 钉角
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: Stack(
                alignment: Alignment.center,
                clipBehavior: Clip.none, // 关闭钮推到圆弧角不被裁（dawn 同款）
                children: [
                  Center(
                    child: Text(l10n.spaceListTitle,
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 16)),
                  ),
                  Positioned(
                    // 双重水平内边距（外 16 + 标题行 16 = 32），-26 + 32 = 距弹层
                    // 左缘 6px，与其他弹层的 -10 + 16 = 6px 一致（dawn 同款补差）
                    left: -26,
                    top: -10,
                    child: SheetCloseButton(),
                  ),
                ],
              ),
            ),
            // 标题下备注行（老板 2026-10-06）：式样同「通道列表」/「阅后即焚」弹层
            // 标题下的说明——淡色小字、居中。
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Center(
                child: Text(l10n.spaceListHint,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.outline)),
              ),
            ),
            // 小卡片瀑布流：每张卡片 = 一个空间（强调"空间"概念，而不是聊天对象）
            if (spaces.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(l10n.spaceListEmpty,
                    style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.outline)),
              )
            else
              ScrollableCardArea(
                // 卡片**边长按可用宽度反算**，保证一行正好 3 张（老板 2026-09-24：
                // iPhone 16 上固定 120 时，2 张空太多、3 张放不下）。
                // 不满 3 张的行由 Wrap 默认的 `WrapAlignment.start` 靠左。
                // MouseRegion 只能包在 ScrollableCardArea **内部**：它外面套东西
                // 会隔断内部 Flexible 与弹层 Column 的 ParentData 链（测试炸出）。
                // 拖拽排序进行中，整个卡片区（含卡片之间的空隙）都换抓手；
                // 非拖拽时 defer，回退到各卡片自带的 click / 默认箭头。
                child: MouseRegion(
                  cursor: _dragActive
                      ? SystemMouseCursors.grabbing
                      : MouseCursor.defer,
                  child: LayoutBuilder(
                  builder: (context, constraints) {
                    final size = _cardSizeFor(constraints.maxWidth);
                    // Stack（不再 Wrap）："一路补位"的 AnimatedPositioned 需要
                    // 卡片按**视觉槽位**绝对定位，回流/补位才有平滑动画。
                    final rows = ((spaces.length - 1) ~/ _kCardsPerRow) + 1;
                    return SizedBox(
                      width: constraints.maxWidth,
                      height: rows * size + (rows - 1) * _kCardSpacing,
                      child: Stack(
                        children: [
                          // 拖拽排序（老板 2026-12-08）：长按拖拽、悬停让位、
                          // 松手提交（见 _dragCard）。
                          for (var i = 0; i < spaces.length; i++)
                            _dragCard(spaces, i, size),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
            // 与卡片列表拉开距离（老板 2026-12-04）：原来 8 太贴近最后一行卡片，
            // 用 16（卡片之间 runSpacing=12，这里略大一圈，让"添加"与列表分组）。
            const SizedBox(height: 16),
            // 「添加秘境」：**常态就是淡灰底**，提示"这里可以点"；鼠标悬浮/按住再渐变深色
            // （老板 2026-09-24：原先只有按住才有底色，看不出可点）。
            // 与卡片之间不再要分隔线（老板 2026-09-24）。
            Material(
              color: Colors.black.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias, // 让 ink 跟着圆角裁
              child: InkWell(mouseCursor: SystemMouseCursors.click,
                onTap: () => Navigator.of(context).pop(const SpacePick.add()),
                hoverColor: Colors.black.withValues(alpha: 0.10),
                highlightColor: Colors.black.withValues(alpha: 0.14),
                // 图标 + 文字整体**居中**（老板 2026-09-25；原 ListTile 的 leading 靠左）
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.add),
                      const SizedBox(width: 6),
                      Text(l10n.spaceListAdd),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 一张空间卡（不含拖拽包装）：卡片本体的参数装配。
  Widget _buildCard(AppLockPayload space, double size) {
    return _SpaceCard(
      size: size,
      name: _titleOf(space),
      peerGender: _names[space.spaceId]?.peerGender ?? '',
      peerMemberId: _names[space.spaceId]?.peerMemberId ?? '',
      peerPending: _names[space.spaceId]?.peerJoined == false,
      isGroup: _names[space.spaceId]?.isGroup ?? false,
      others: _names[space.spaceId]?.others ?? const <SpaceMemberBrief>[],
      server: effectiveServer,
      api: widget.api,
      unread: _unread[space.spaceId] ?? 0,
      current: space.spaceId == _activeId,
      onTap: () => Navigator.of(context).pop(SpacePick.space(space.spaceId)),
      // 拖拽中指针会划过其他卡：全部换抓手（grabbing），拖完回 click
      mouseCursor: _dragActive ? SystemMouseCursors.grabbing : SystemMouseCursors.click,
    );
  }

  /// 拖拽排序进行中（长按已激发拖拽）：桌面端鼠标换抓手（grabbing）。
  bool _dragActive = false;

  /// 拖拽中的原始槽位与当前悬停目标槽位（老板 2026-12-08：拖到哪补到哪的
  /// "一路补位"，参照 dawnWallet 8e9f486a）。拖拽期间 spaces 不动，只让其他
  /// 卡按让位后的视觉槽位动画滑动，松手才提交顺序——与系统
  /// ReorderableListView 同款体验（此前拖经即改写顺序，补位动画断链）。
  int? _draggingFrom;
  int? _dragTargetIndex;

  /// 卡 [cardIndex] 在拖拽中的**视觉槽位**：被拖卡显示在目标槽位，其间的卡依次让位。
  int _displayedSlot(int cardIndex) {
    final o = _draggingFrom;
    final t = _dragTargetIndex;
    if (o == null || t == null) return cardIndex;
    if (cardIndex == o) return t;
    if (t < o && cardIndex >= t && cardIndex < o) return cardIndex + 1;
    if (t > o && cardIndex > o && cardIndex <= t) return cardIndex - 1;
    return cardIndex;
  }

  /// 第 i 张卡的拖拽包装（老板 2026-12-08"一路补位"，参照 dawnWallet 8e9f486a）：
  /// 卡片用 AnimatedPositioned 摆在**视觉槽位**（[_displayedSlot]）上，拖拽期间
  /// spaces 数据不动，悬停只更新目标槽位，其他卡平滑滑动让位；松手才提交顺序。
  Widget _dragCard(List<AppLockPayload> spaces, int i, double size) {
    final space = spaces[i];
    final slot = _displayedSlot(i);
    return AnimatedPositioned(
      key: ValueKey(space.spaceId),
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      left: (slot % _kCardsPerRow) * (size + _kCardSpacing),
      top: (slot ~/ _kCardsPerRow) * (size + _kCardSpacing),
      width: size,
      height: size,
      child: DragTarget<String>(
        onWillAcceptWithDetails: (details) => details.data != space.spaceId,
        // 悬停只更新目标槽位（其他卡动画让位），不立刻改写顺序
        onMove: (details) {
          final target = _displayedSlot(i);
          if (_dragTargetIndex != target) {
            setState(() => _dragTargetIndex = target);
          }
        },
        builder: (context, candidate, rejected) {
          // 用**长按**启动拖拽（150ms）而不是点住即拖：这块卡片区在矮窗口下要能
          // 内部滚动（test/space_picker_scroll_test.dart 钉住），点住即拖的手势
          // 仲裁会抢走竖向滑动，触屏上永远滚不动。长按期间竖滑照常滚动；
          // 按住不动画圈拖拽（可跨行）；原地松手仍是单击切换。
          return LongPressDraggable<String>(
            data: space.spaceId,
            delay: const Duration(milliseconds: 150),
            // 拖拽期间桌面鼠标换抓手（光标参数挂在 _SpaceCard 上：拖动中指针
            // 划过其他卡，只有卡片自带的 click 光标让位，grabbing 才全程生效）
            onDragStarted: () => setState(() {
              _dragActive = true;
              _draggingFrom = i;
              _dragTargetIndex = i;
            }),
            onDragEnd: (_) {
              final from = _draggingFrom;
              final to = _dragTargetIndex;
              if (mounted) {
                setState(() {
                  _dragActive = false;
                  _draggingFrom = null;
                  _dragTargetIndex = null;
                });
              }
              if (from != null && to != null && from != to) {
                // 真·换序：提交新顺序并落库
                final moved = spaces.removeAt(from);
                spaces.insert(to, moved);
                _persistOrder();
              } else {
                // 没有实际位移——这是被 LongPressDraggable 抢走的点按
                // （刷新/派生长帧时高发）：TapGestureRecognizer 在手势竞技场
                // 输给长按，_SpaceCard.onTap 不触发，于是「点卡片选空间」变成
                // 「弹层不动 + 多次 _load 刷未读」。在这里补做用户真正想要的
                // 选中动作（与 _buildCard 的 onTap 同语义）；关键：绝不走
                // _persistOrder（它 → _load → 一轮未读网络刷新）。
                // 参照 dawnWallet b544c35 / 8e32be8 同款修复（老板 2026-12-12）。
                Navigator.of(context).pop(SpacePick.space(space.spaceId));
              }
            },
            onDraggableCanceled: (_, _) {
              if (mounted) {
                setState(() {
                  _dragActive = false;
                  _draggingFrom = null;
                  _dragTargetIndex = null;
                });
              }
            },
          // 拖影缩小一档 + 浮起阴影（dawnWallet 钱包卡同款，老板 2026-12-08）；
          // 不带未读角标（拖动时未读数无关，还省一次头像加载）。
          // 缩放（TweenAnimationBuilder 1.0→0.8，150ms 缓出）必须包在 Material
          // **外面**：Transform.scale 只缩视觉，Material 若在缩放层里面，它的
          // 白底仍按原尺寸铺着，缩完后就会露出一圈白底座（老板 2026-12-08）。
          // 拖影本体按原尺寸画——Draggable 拿左上角对齐手指，外层缩放围绕
          // 中心走，才是"向中心缩"。
          feedback: TweenAnimationBuilder<double>(
            tween: Tween(begin: 1, end: 0.8),
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOutCubic,
            builder: (context, scale, child) =>
                Transform.scale(scale: scale, child: child),
            child: Material(
              elevation: 6,
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: size,
                height: size,
                child: _SpaceCard(
                  size: size,
                  name: _titleOf(space),
                  peerGender: _names[space.spaceId]?.peerGender ?? '',
                  peerMemberId: _names[space.spaceId]?.peerMemberId ?? '',
                  peerPending: _names[space.spaceId]?.peerJoined == false,
                  isGroup: _names[space.spaceId]?.isGroup ?? false,
                  others: _names[space.spaceId]?.others ?? const <SpaceMemberBrief>[],
                  server: effectiveServer,
                  api: widget.api,
                  unread: 0,
                  current: space.spaceId == _activeId,
                  onTap: () {},
                ),
              ),
            ),
          ),
          // 拖起后原位留**同尺寸透明占位**（老板 2026-12-08，回流版体验后拍板）：
          // 其他卡不立刻补位，空位保留到松手——松手落定后按新顺序回流。
          childWhenDragging: SizedBox(width: size, height: size),
            child: _buildCard(space, size),
          );
        },
      ),
    );
  }
  /// 拖拽落定：把当前顺序写回本地库（spaceId 全量列表），并立即刷新弹层数据。
  Future<void> _persistOrder() async {
    await AppLockService(widget.db)
        .saveSpaceOrder([for (final s in _orderedSpaces) s.spaceId]);
    _load();
  }

  /// 卡片上的名字：**对方名字**优先（老板 2026-09-22：卡片代表空间，上面写对方的名字即可）；
  /// 取不到再退回"我的名字"。
  ///
  /// 名字还没到（本地还没读过 / 网络没刷新过）→ **空串，什么都不显示**
  /// （老板 2026-10-07：宁可先空着，也不显示一串 spaceId 当名字）。
  String _titleOf(AppLockPayload space) {
    final n = _names[space.spaceId];
    if ((n?.peerName ?? '').isNotEmpty) return n!.peerName;
    if ((n?.name ?? '').isNotEmpty) return n!.name;
    return '';
  }
}

/// 切空间卡片上要平铺的一个成员（群组空间用）：member_id（拉头像）+ 显示名。
typedef SpaceMemberBrief = ({String memberId, String name});

/// 切空间卡片底色（老板 2026-10-04 定的四条规则）：
///
/// | 空间 | 取色 | 未选中（淡） | 当前（深） |
/// | --- | --- | --- | --- |
/// | duo + 性别已知 | 按性别 | 女 #D6529C / 男 #3BAFFD 的 18% tint | 女 #B83D80 / 男 #2271F7 |
/// | duo + 性别未知（对方还没加入 / 从没登记过性别） | **青** | #26C6DA 22% tint | #00838F |
/// | group | **紫** | #9575CD 18% tint | #6A4FB6 |
///
/// - 粉/蓝是**性别的象征色**（与对话气泡同源：淡 = 素雅主题气泡、深 = 渐变主题气泡）。
/// - 青 = "**还不知道是谁**"：系统里已在两处用它表同一件事——同性别第二人气泡
///   （`chat_page._bubbleColor`）与群气泡色板第 3 色。沿用，不新造色。
/// - 紫是给群组的（老板让我挑）：粉/蓝/青分别被"女/男/未知"占着，群组不该借用其中
///   任何一个（否则一眼看不出这是个群）；紫与它们同处品牌色系（群气泡色板里就有），
///   且不带性别联想的包袱。
///
/// 提成顶层函数是为了**可单测**（`test/space_card_color_test.dart` 逐条钉住上表）。
Color spaceCardColor({
  required bool isGroup,
  required String peerGender,
  required bool current,
}) {
  if (isGroup) {
    return current
        ? const Color(0xFF6A4FB6) // 深紫
        : const Color(0xFF9575CD).withValues(alpha: 0.18); // 紫 tint
  }
  if (peerGender == 'female') {
    return current
        ? const Color(0xFFB83D80)
        : const Color(0xFFD6529C).withValues(alpha: 0.18);
  }
  if (peerGender == 'male') {
    return current
        ? const Color(0xFF2271F7)
        : const Color(0xFF3BAFFD).withValues(alpha: 0.18);
  }
  // 性别未知（对方尚未加入 / 没登记过性别）→ 青
  return current
      ? const Color(0xFF00838F)
      : const Color(0xFF26C6DA).withValues(alpha: 0.22);
}

class _SpaceCard extends StatelessWidget {
  const _SpaceCard({
    required this.size,
    required this.name,
    required this.peerGender,
    required this.peerMemberId,
    required this.peerPending,
    required this.isGroup,
    required this.others,
    required this.server,
    required this.api,
    required this.unread,
    required this.current,
    required this.onTap,
    this.mouseCursor = SystemMouseCursors.click,
  });

  /// 卡片边长（正方形，含内边距）——由 [_cardSizeFor] 按弹层宽度算出。
  final double size;
  final String name;
  /// 对方性别（male/female/''）：卡片底色按它取色——选中深粉 / 深蓝，未选中淡粉 / 淡蓝；
  /// 未知 → 不给底色，用 Card 默认表面色。
  final String peerGender;
  /// 该空间里对方的 member_id（头像用；空串 → 显示默认头像）。
  final String peerMemberId;

  /// 对方**明确尚未加入**（服务端通道表里除我之外没有别的成员）→ 名字下显示「待加入」。
  /// 注意与 `peerMemberId` 为空的区别：后者也可能是"本机还没刷新过"，那种情况不该报状态。
  final bool peerPending;

  /// 群组空间（mode='group'）→ 用紫色，不按性别取色（一群人没有"对方的性别"可言）。
  final bool isGroup;

  /// 本空间**除我之外**的成员（按加入先后）：群组卡片平铺 2×2 头像+名字用。
  final List<SpaceMemberBrief> others;
  final String server;
  final ApiClient? api;
  final int unread;
  final bool current;
  final VoidCallback onTap;

  /// 桌面鼠标光标：常态 click（食指）；长按拖拽期间由 [_dragCard] 传 grabbing
  /// （抓手），拖动中指针划过其他卡时也是抓手。
  final MouseCursor mouseCursor;

  /// 卡片底色（规则见顶层 [spaceCardColor]）：当前空间用深色，其余用同色淡 tint。
  Color get _background => spaceCardColor(
        isGroup: isGroup,
        peerGender: peerGender,
        current: current,
      );

  /// 前景色（名字 / 对勾）：**当前空间**一定是深色底 → 白字；其余（淡色 tint）
  /// 返回 null → 回退主题默认深色字。
  Color? get _foreground => current ? Colors.white : null;

  /// 单人（duo）卡片的正文：头像在上、名字在下，整块**居中**
  /// （老板 2026-09-23 / 2026-09-24）。
  Widget _buildSingleBody(BuildContext context, ThemeData theme) {
    // 头像半径随卡片收缩：老板定的 24（"头像再大两号"）是**大卡片**上的取值，
    // 卡片边长最小可到 64（`_cardSizeFor` 的下限，窄窗口），那时内容区只有 48，
    // 固定的 Ø48 头像 + 6 间距 + 「待加入」那行必然溢出（实测 6px，2026-10-04）。
    // 0.22 的系数在手机上（边长 ~111）刚好回到 24，桌面（194）也是 24 → 观感不变，
    // 只在窄窗口里等比缩小。
    final singleRadius =
        (size * 0.22).clamp(10.0, _PeerAvatar.defaultRadius).toDouble();
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _PeerAvatar(
            memberId: peerMemberId, server: server, api: api, radius: singleRadius),
        const SizedBox(height: 6),
        // Flexible：名字最多 2 行、超出「…」，空间不够时也只会被压缩而不会把卡片撑破
        // （老板 2026-09-24）。「待加入」时收成 1 行：卡片是固定正方形，要给状态行留位置。
        Flexible(
          child: Text(
            name,
            maxLines: peerPending ? 1 : 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        // 「待加入」（老板 2026-09-25）：把"对方还没来"与"来了但没设头像"区分开——
        // 后者不显示任何状态行。
        if (peerPending) ...[
          const SizedBox(height: 2),
          Text(
            AppLocalizations.of(context)!.memberPending,
            style: TextStyle(
              fontSize: 11,
              color: (_foreground ?? theme.colorScheme.onSurfaceVariant)
                  .withValues(alpha: 0.85),
            ),
          ),
        ],
      ],
    );
  }

  /// **还没有人加入**（duo 对方未加入 / group 除我之外无人）时的占位正文
  /// （老板 2026-10-06）：名字区域只显示「待加入」，**不再显示我自己的名字/头像**。
  /// 图标：duo = 默认个人头像（灰底人形，与 `_PeerAvatar` 无 id 时的默认同款）；
  /// group = 创建向导第一页「群组秘境」卡片同款 `groups_outlined`（品牌蓝）。
  Widget _buildPendingBody(BuildContext context, ThemeData theme) {
    final singleRadius =
        (size * 0.22).clamp(10.0, _PeerAvatar.defaultRadius).toDouble();
    final iconRadius = isGroup ? (size * 0.28).clamp(12.0, 30.0) : singleRadius;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // group：向导第一页同款图标（groups_outlined，品牌蓝）；
        // duo：默认个人头像（与 _PeerAvatar 的默认态一致：灰底 + 人形图标）
        if (isGroup)
          CircleAvatar(
            radius: iconRadius,
            backgroundColor:
                const Color(0xFF3BAFFD).withValues(alpha: 0.18),
            child: Icon(Icons.groups_outlined,
                size: iconRadius * 1.1, color: const Color(0xFF3BAFFD)),
          )
        else
          CircleAvatar(
            radius: singleRadius,
            backgroundColor: theme.colorScheme.onSurface.withValues(alpha: 0.12),
            child: Icon(Icons.person,
                size: singleRadius,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
          ),
        const SizedBox(height: 6),
        Flexible(
          child: Text(
            AppLocalizations.of(context)!.memberPending,
            maxLines: 1,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            // 「待加入」比正常名字淡一档（老板 2026-10-06）：它是状态不是名字，
            // 不该与人名同样抢眼。当前空间白字底下也压 alpha 保持淡感。
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: (_foreground ?? theme.colorScheme.onSurface)
                  .withValues(alpha: 0.55),
            ),
          ),
        ),
      ],
    );
  }

  /// 群组卡片的正文：**除我之外**的成员按加入先后平铺成 2×2（头像 + 名字）。
  ///
  /// 尺寸全部由卡片边长 [size] 反算：边长跨度很大（窄窗下限 64 → 桌面弹层上限 194），
  /// 写死像素在两头都会出事（要么溢出、要么小得看不清）。三条自适应规则：
  /// - 头像半径、名字字号都按**格子的边长**成比例取，并各自夹在合理区间；
  /// - 格子小到装不下"头像 + 一行名字"（< 32）→ **只画头像**，宁可少画也不溢出；
  /// - 超过 4 个成员 → 前 3 个 + 第 4 格显示「+N」（默认配置 4 人再去掉我最多 3 个，
  ///   这条是给自部署把 maxMembersPerSpace 调大留的）。
  Widget _buildMembersGrid(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // 内容区 = 边长 − 内边距 8×2；两列之间留 4
    final cell = (size - 16 - 4) / 2;
    final radius = (cell * 0.32).clamp(8.0, 26.0);
    final nameSize = (cell * 0.22).clamp(8.0, 13.0);
    final showName = cell >= 32;

    final overflow = others.length > 4 ? others.length - 3 : 0;
    final shown = overflow > 0 ? others.take(3).toList() : others;
    final cells = <Widget>[
      for (final m in shown)
        _memberCell(context, l10n,
            memberId: m.memberId, name: m.name, radius: radius,
            showName: showName, nameSize: nameSize),
      if (overflow > 0) _overflowCell(context, overflow, radius, showName, nameSize),
    ];

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var row = 0; row < 2; row++) ...[
            if (row > 0) const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var col = 0; col < 2; col++) ...[
                  if (col > 0) const SizedBox(width: 4),
                  SizedBox(
                    // 格子正方：2×2 铺满卡片内容区，单数成员时最后一格留空
                    width: cell,
                    height: cell,
                    child: row * 2 + col < cells.length
                        ? cells[row * 2 + col]
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 一格成员：小头像 + 一行名字（名字空 → 「未命名」；格子太矮就不画名字）。
  Widget _memberCell(
    BuildContext context,
    AppLocalizations l10n, {
    required String memberId,
    required String name,
    required double radius,
    required bool showName,
    required double nameSize,
  }) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        _PeerAvatar(memberId: memberId, server: server, api: api, radius: radius),
        if (showName) ...[
          const SizedBox(height: 2),
          Text(
            name.isEmpty ? l10n.chatPageMembersUnnamed : name,
            maxLines: 1,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            // height 写死：格子的高度是**算出来**的（cell = 2*radius + 2 + 行高），
            // 行高交给字体默认值会让某些平台字体（行距 1.4+）把格子撑破。
            style: TextStyle(
                fontSize: nameSize, fontWeight: FontWeight.w500, height: 1.1),
          ),
        ],
      ],
    );
  }

  /// 第 4 格：成员超过 4 个时的「+N」。
  Widget _overflowCell(
    BuildContext context,
    int count,
    double radius,
    bool showName,
    double nameSize,
  ) {
    final theme = Theme.of(context);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        CircleAvatar(
          radius: radius,
          backgroundColor: theme.colorScheme.onSurface.withValues(alpha: 0.12),
          child: Text('+$count',
              style: TextStyle(fontSize: radius * 0.8, fontWeight: FontWeight.w600)),
        ),
        if (showName) ...[
          const SizedBox(height: 2),
          // 占位：与其它格（头像 + 名字）等高，保证 2×2 的行基线对齐
          Text(' ', style: TextStyle(fontSize: nameSize, height: 1.1)),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 底色 / 阴影 / 对勾的**渐变过程**（老板 2026-09-23：只保留颜色渐变，去掉放大动画）。
    const anim = Duration(milliseconds: 200);
    return SizedBox(
      // 尺寸**固定正方形**，边长按可用宽度反算，保证一行正好 3 张
      // （老板 2026-09-24：长方形不好看；iPhone 16 上 2 张空太多、3 张放不下）。
      // 选中不放大 → Wrap 不重排、弹层不跳高（老板 2026-09-23）。
      width: size,
      height: size,
      child: AnimatedContainer(
        duration: anim,
        curve: Curves.easeOut,
        // 立体阴影：只在卡片**四边之外**投一层柔和光晕，绝不在卡片底色上叠东西。
        // （早先用 Material 的 elevation，它会往底色叠 surfaceTint 把颜色压暗——就是
        // 老板说的"发暗"；这里改用 BoxDecoration 的纯外阴影，底色永远是 _background 本身。）
        decoration: BoxDecoration(
          color: _background,
          borderRadius: BorderRadius.circular(12),
          // **当前正在使用的空间：用阴影做出"浮起来"的立体感**（老板 2026-10-04）。
          // 两层叠加才像立体：近处一层小而实（贴着卡片边缘，交代"它离你更近"），
          // 远处一层大而柔（环境光晕）。单层阴影只会看着像描了一圈灰边。
          // 一律外阴影、不叠在底色上——早期用 Material elevation 会往底色叠
          // surfaceTint 把颜色压暗（老板说的"发暗"），这里不碰底色。
          boxShadow: current
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.30),
                    blurRadius: 5,
                    offset: const Offset(0, 2),
                  ),
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.16),
                    blurRadius: 14,
                    offset: const Offset(0, 6),
                  ),
                ]
              : const <BoxShadow>[],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(mouseCursor: mouseCursor,
            borderRadius: BorderRadius.circular(12),
            onTap: onTap,
            child: Padding(
              // 内边距 8（原 10）：卡片边长在 3 张/行时约 112，留出空间给
              //「头像 48 + 名字两行」
              padding: const EdgeInsets.all(8),
              // 名字颜色跟着底色一起渐变（否则底色还在淡粉时字已经先跳成白的）
              child: AnimatedDefaultTextStyle(
                duration: anim,
                curve: Curves.easeOut,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: _foreground ?? theme.colorScheme.onSurface,
                ),
                // StackFit.expand：让非定位子项吃满整块，Column 才能真正**居中**
                // （默认 loose 下 Column 会缩到内容宽度并被摆到左上角 → 看着像靠左）
                // Clip.none：未读角标要用**负偏移**贴住/超出卡片圆角（Padding
                // 之外），默认 hardEdge 会把它裁掉。
                child: Stack(
                  fit: StackFit.expand,
                  clipBehavior: Clip.none,
                  children: [
                    // 内容：群组有人时平铺成员（2×2）；**还没有人加入**（peerPending）
                    // 时 duo/group 都显示占位正文（老板 2026-10-06：duo=默认头像，
                    // group=向导第一页同款群组图标；名字区域都是「待加入」——
                    // 不再显示我自己的名字和头像）；其余是"头像在上+名字在下"居中块
                    if (isGroup && others.isNotEmpty)
                      _buildMembersGrid(context)
                    else if (peerPending)
                      _buildPendingBody(context, theme)
                    else
                      _buildSingleBody(context, theme),
                    // 当前选中**不再画圆勾**（老板 2026-10-12：群组卡片会平铺成员
                    // 头像，勾压在头像上）——选中态靠底色/前景渐变 + 浮起阴影区分。
                    // 未读角标 → **右上角**，负偏移让它贴住甚至压出卡片圆角
                    // （老板 2026-10-12：群组成员头像会顶到角上，不外移就压头像）。
                    if (unread > 0)
                      Positioned(
                        right: -8,
                        top: -8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.error,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            unread > 99 ? '99+' : '$unread',
                            style: const TextStyle(
                                color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 空间卡片上的**对方头像**（老板 2026-09-23：头像在上、名字在下，居中）。
///
/// - 有头像就用头像；没有（memberId 未知 / 服务端没有 / 网络失败）→ **默认头像**：
///   灰底 + 人形图标，与消息流那套 `chat_page._MessageAvatar` 观感一致（同一组色值/图标）。
/// - 刻意**不做跨开合缓存**：弹层每次打开都重拉一次。这样对方换了头像立刻就对，
///   不必再维护一套失效广播；成本与弹层已有的「每空间一次 unreadCount」同量级。
class _PeerAvatar extends StatefulWidget {
  const _PeerAvatar({
    required this.memberId,
    required this.server,
    this.api,
    this.radius = defaultRadius,
  });

  /// 对方的 member_id（空串 = 未知 → 直接显示默认头像，不发请求）。
  final String memberId;
  final String server;
  final ApiClient? api;

  /// 本实例的头像半径。单人卡片用 [defaultRadius]（24，老板 2026-09-24："空间的
  /// 核心是对方是谁，头像再大两号"）；群组卡片的 2×2 小格按格子边长传更小的值
  /// （见 `_SpaceCard._buildMembersGrid`）。
  final double radius;

  /// 单人卡片的头像半径：18 → 24（老板 2026-09-24）
  static const double defaultRadius = 24;

  @override
  State<_PeerAvatar> createState() => _PeerAvatarState();
}

class _PeerAvatarState extends State<_PeerAvatar> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _PeerAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 必须补这一下（老板 2026-09-25 实测的 bug：对方明明有头像，卡片却永远是默认人形）：
    // 弹层的 `_load()` 是**异步**的（先读 Spaces 表、再逐空间读 per-space 资料），
    // 首帧建卡片时 memberId 还是空串 → `initState` 那次 `_load()` 直接 return；
    // memberId 到位后父级重建，State 复用、不会重走 initState，于是再没人去拉头像。
    // （同一原因不影响未读角标：它每次 build 都从 `_unread` 现读，而头像把结果
    //   存在 State 里，所以必须自己补拉一次。）
    if (widget.memberId != oldWidget.memberId && _bytes == null) _load();
  }

  Future<void> _load() async {
    final pid = widget.memberId;
    if (pid.isEmpty) return; // 未知：保持默认头像
    try {
      final bytes = await (widget.api ?? ApiClient(widget.server)).getAvatar(pid);
      if (bytes != null && mounted) setState(() => _bytes = bytes);
    } catch (_) {
      // 网络失败：保持默认头像
    }
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    return CircleAvatar(
      radius: widget.radius,
      backgroundColor: Colors.grey.shade300,
      backgroundImage: bytes != null ? MemoryImage(bytes) : null,
      // 默认头像：人形图标（尺寸按半径等比：radius 24 → 26）
      child: bytes == null ? Icon(Icons.person, size: widget.radius * 1.08) : null,
    );
  }
}
