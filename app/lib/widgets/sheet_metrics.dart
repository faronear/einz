/// 底部弹层的统一尺寸策略（老板 2026-12-21：对齐 dawn 的
/// `dawnWallet/app/lib/widgets/sheet_metrics.dart`）：所有弹层封顶在
/// [kSheetMaxHeight]，不盖住顶栏与双方状态胶囊；内容矮时贴合内容。
/// 单一源，改一处全局生效。
library;

import 'package:flutter/material.dart';

/// 双方状态胶囊实际占据的顶栏下方高度 = kStatusAvatarSize(40) + margin 上下 4/6 = 50。
/// kStatusAvatarSize 定义在 chat_page.dart，但不能反向 import（会成环），
/// 故在此写死并注明来源——实测胶囊 rect 顶 V+56、底 V+106（V=状态栏），即 50 高。
const double kSheetTopStatusBarCapsule = 50;

/// 状态胶囊往上推的量（老板 2026-12-21）：胶囊视觉上移 8、不与聊天区一起挪，
/// 拉开它与聊天区的间距，给"通知条卡在胶囊与弹层之间"留出位置。实现见
/// chat_page.dart 胶囊的 Transform.translate（只动视觉、不动布局占高）。
const double kStatusCapsuleRise = 8;

/// 弹层最高高度：屏高 − 状态栏 − 顶栏 − 状态胶囊（上推后） − 胶囊与弹层间距。
///
/// [statusBarTop] 必须从**调用方** context 用 [MediaQuery.viewPaddingOf] 取纯状态栏：
/// 弹层 route 内顶部 padding 被 removePadding 抹成 0，且 gradient 风格下 Scaffold
/// 把 body 的 padding.top 改成含工具栏（AppBar 高），只有 viewPadding.top 是纯状态栏。
///
/// 胶囊实测占 V+56..V+106，往上推 [kStatusCapsuleRise](8) 后底边在 V+98。弹层顶边定在
/// V+98+18 = V+116：既盖不住胶囊，又只留 18（原来 64，能塞下一个聊天气泡）；
/// 单行通知条（29 高，顶 V+92）正好卡在胶囊底与弹层顶之间，两头各压一点。
const double kSheetTopReserved = kToolbarHeight +
    kSheetTopStatusBarCapsule -
    kStatusCapsuleRise +
    18;

double kSheetMaxHeight(double screenHeight, double statusBarTop) =>
    screenHeight - statusBarTop - kSheetTopReserved;

/// 统一的底部弹层入口：解除默认 9/16 屏高上限，但封顶在 [kSheetMaxHeight]，
/// 不会盖住顶栏与双方状态胶囊；内容矮时仍贴合内容。
///
/// maxHeight 不能只在打开瞬间算一次：窗口 resize 后旧上限不动，高弹层会顶到
/// 窗口顶部、把关闭钮压到手机系统时间上点不到（dawn 2026-12-21 踩过）。这里在
/// builder 内按当前 MediaQuery 每次重建实时算，窗口变矮弹层随之收窄。
Future<T?> showEinzBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  BoxConstraints? constraints,
}) {
  final statusBarTop = MediaQuery.viewPaddingOf(context).top;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: backgroundColor,
    constraints: constraints,
    builder: (sheetContext) => ConstrainedBox(
      // copyWith 只改 maxHeight，保留调用方传入的 maxWidth 限宽（如「我的资料」）。
      constraints: (constraints ?? const BoxConstraints()).copyWith(
        maxHeight: kSheetMaxHeight(
          MediaQuery.sizeOf(sheetContext).height,
          statusBarTop,
        ),
      ),
      child: builder(sheetContext),
    ),
  );
}
