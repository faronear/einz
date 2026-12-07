// 回归：设 PIN 后，前台闲置超过锁屏时长（无点/滑/打字）必须弹覆盖锁屏。
//
// 2026-12-07 方案 A：计时/触发已上收根部 AppLockEnforcer（单例）。idle Timer
// 由测试的 FakeAsync 逻辑时钟驱动，tester.pump 推进即可，无需 runAsync 实睡。
// 时长全部以 kLockSeconds 表达（默认 60s，2026-10-27 由 30 秒改来），默认值
// 再调也不破测试。
//
// 覆盖场景：
// 1. 闲置到阈值 → 弹严格锁屏（canDismiss=false，无返回箭头）；
// 2. 闲置中有交互（pointer 事件）→ 重排，不锁；
// 3. 没设 PIN → 永不锁；
// 4. **被整页路由（向导）盖着 → 照锁**（老板 2026-12-07 安全洞回归：原
//    ChatPage 局部实现在被盖着时只重排不锁，停在向导上永不锁屏）；
// 5. **被弹窗/弹层盖着 → 照锁**（同上：路由式对话框盖住也不漏）；
// 6. 通话中（held）→ 不锁；通话结束 → 恢复计时。
import 'dart:async';
import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:einz/app_lock_enforcer.dart';
import 'package:einz/chat_page.dart';
import 'package:einz/data/app_lock.dart';
import 'package:einz/data/local_database.dart';
import 'package:einz/data/lock_timer.dart';
import 'package:einz/data/vault_session.dart';
import 'package:einz/l10n/app_localizations.dart';
import 'package:einz/lock_page.dart';
import 'package:einz_shared/einz_shared.dart';

class _FakeApi extends ApiClient {
  _FakeApi() : super('http://fake');
}

/// 冷启动锁屏（StartupGate.home 同款：LockPage asOverlay=false）的测试夹具。
Future<LocalDatabase> _pumpColdStartLock(WidgetTester tester) async {
  final db = LocalDatabase.forTesting(NativeDatabase.memory());
  final spaceKey = await generateSpaceKey();
  final lock = AppLockService(db);
  final plain = AppLockPayload(
    spaceKeyB64: base64Encode(spaceKey),
    spaceId: 'space-demo',
    entranceId: 'dev-a',
    token: 'tok',
  );
  await lock.savePlain(plain);
  await lock.setPin('123456', payload: plain);
  AppLockEnforcer.instance.start(db: db);
  await tester.pumpWidget(MaterialApp(
    navigatorKey: AppLockEnforcer.navigatorKey,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('zh'),
    home: LockPage(canDismiss: false, db: db),
  ));
  await tester.pump(const Duration(milliseconds: 500)); // 等 _hasPin 刷新
  return db;
}

Future<LocalDatabase> _pumpChat(WidgetTester tester,
    {required bool withPin}) async {
  final db = LocalDatabase.forTesting(NativeDatabase.memory());
  final spaceKey = await generateSpaceKey();
  if (withPin) {
    // 老板的真实路径：向导跳过 PIN（明文包），后来在菜单里补设了 PIN
    final lock = AppLockService(db);
    final plain = AppLockPayload(
      spaceKeyB64: base64Encode(spaceKey),
      spaceId: 'space-demo',
      entranceId: 'dev-a',
      token: 'tok',
    );
    await lock.savePlain(plain);
    await lock.setPin('123456', payload: plain);
  }
  AppLockEnforcer.instance.start(db: db);
  await tester.pumpWidget(MaterialApp(
    navigatorKey: AppLockEnforcer.navigatorKey,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('zh'),
    home: ChatPage(
      spaceId: 'space-demo',
      entranceId: 'dev-a',
      spaceKey: spaceKey,
      keyVersion: 1,
      token: 'tok',
      db: db,
      api: _FakeApi(),
      enableWs: false,
    ),
  ));
  await tester.pump(const Duration(milliseconds: 300)); // 等 _hasPin 刷新
  return db;
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    VaultSession.publish(null);
    AppLockEnforcer.instance.resetForTest();
    // 测试结束时执法器的 idle Timer 可能还挂着（未到点/未锁的用例）：
    // 复位掉，避免 "Timer is still pending" 断言失败。
    addTearDown(AppLockEnforcer.instance.resetForTest);
  });

  testWidgets('前台闲置达到默认时长 → 弹严格锁屏', (tester) async {
    final db = await _pumpChat(tester, withPin: true);
    addTearDown(db.close);
    expect(find.byType(LockPage), findsNothing);

    // 闲置到阈值前一瞬：不锁
    await tester.pump(Duration(seconds: kLockSeconds - 1));
    expect(find.byType(LockPage), findsNothing);
    // 跨过阈值：锁
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsOneWidget);
    expect(find.byType(BackButton), findsNothing); // 严格锁：无返回箭头
  });

  testWidgets('闲置中有交互 → 计时重排，不锁', (tester) async {
    final db = await _pumpChat(tester, withPin: true);
    addTearDown(db.close);

    // 闲置半程时点一下屏幕（任意位置，根 Listener 收到）→ 计时重排
    await tester.pump(Duration(seconds: kLockSeconds ~/ 2));
    await tester.tap(find.byType(ChatPage), warnIfMissed: false);
    await tester.pump();
    // 再过一个整程（距上次交互仅半程 < 阈值）：不锁
    await tester.pump(Duration(seconds: kLockSeconds ~/ 2));
    expect(find.byType(LockPage), findsNothing);
    // 距上次交互阈值+1s：锁
    await tester.pump(const Duration(seconds: kLockSeconds ~/ 2 + 1));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
  });

  testWidgets('没设 PIN → 闲置再久也不锁', (tester) async {
    final db = await _pumpChat(tester, withPin: false);
    addTearDown(db.close);

    await tester.pump(const Duration(seconds: 65));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsNothing);
  });

  testWidgets('被整页路由（向导）盖着 → 闲置到点照锁（安全洞回归）', (tester) async {
    final db = await _pumpChat(tester, withPin: true);
    addTearDown(db.close);

    // 模拟从聊天页进入向导：ChatPage 被整页路由盖住（原实现在这条路径上
    // 因 ModalRoute.isCurrent=false 只重排不锁，向导上停留永不锁屏）
    unawaited(Navigator.of(testStateContext(tester))
        .push(MaterialPageRoute(builder: (_) => const Scaffold())));
    await tester.pumpAndSettle();

    await tester.pump(const Duration(seconds: kLockSeconds + 1));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsOneWidget,
        reason: '被整页路由盖着也必须照锁（2026-12-07 安全洞）');
  });

  testWidgets('被路由式弹窗盖着（如验证锁屏码）→ 闲置到点照锁（安全洞回归）', (tester) async {
    final db = await _pumpChat(tester, withPin: true);
    addTearDown(db.close);

    unawaited(showDialog<void>(
      context: testStateContext(tester),
      builder: (_) => const AlertDialog(title: Text('弹窗占位')),
    ));
    await tester.pumpAndSettle();
    expect(find.text('弹窗占位'), findsOneWidget);

    await tester.pump(const Duration(seconds: kLockSeconds + 1));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsOneWidget,
        reason: '被路由式弹窗盖着也必须照锁（2026-12-07 安全洞）');
  });

  testWidgets('通话中不锁；通话结束恢复计时', (tester) async {
    final db = await _pumpChat(tester, withPin: true);
    addTearDown(db.close);

    AppLockEnforcer.instance.setHeld(true);
    await tester.pump(const Duration(seconds: kLockSeconds + 5));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsNothing);

    // 通话结束（ChatPage 按通话状态翻转 held 并重排）→ 给完整新窗口后照锁
    AppLockEnforcer.instance.setHeld(false);
    await tester.pump(const Duration(seconds: kLockSeconds - 1));
    expect(find.byType(LockPage), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsOneWidget);
  });

  testWidgets('冷启动锁屏页闲置到点 → 不叠第二层锁屏', (tester) async {
    final db = await _pumpColdStartLock(tester);
    addTearDown(db.close);
    expect(find.byType(LockPage, skipOffstage: false), findsOneWidget);

    await tester.pump(Duration(seconds: kLockSeconds + 2));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage, skipOffstage: false), findsOneWidget,
        reason: '冷启动 home 锁屏页也算"屏幕已锁"，不能再 push 一层');
    // dispose 会重新布防：显式复位，避免 widget tree 销毁后仍挂 pending Timer
    AppLockEnforcer.instance.resetForTest();
  });

  testWidgets('冷启动锁屏解锁离场 → idle 窗口重置', (tester) async {
    final db = await _pumpColdStartLock(tester);
    addTearDown(db.close);
    await tester.pump(Duration(seconds: kLockSeconds - 5));
    expect(find.byType(LockPage, skipOffstage: false), findsOneWidget);

    // 解锁离场（真实路径由 LockPage.dispose 回报 setColdStartLockVisible(false)）
    AppLockEnforcer.instance.setColdStartLockVisible(false);
    // 这里正好是旧计时器本该到点的时刻：重置后不该锁
    await tester.pump(Duration(seconds: kLockSeconds - 5));
    expect(find.byType(LockPage, skipOffstage: false), findsOneWidget,
        reason: '解锁后给完整新窗口，不能沿用启动时的旧计时');
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage, skipOffstage: false), findsNWidgets(2));
    AppLockEnforcer.instance.resetForTest();
  });

  testWidgets('通话中 ChatPage 被销毁 → held 复位，仍会照锁', (tester) async {
    final db = await _pumpChat(tester, withPin: true);
    addTearDown(db.close);

    // 通话中：状态回调把 held 翻到 true（owner=页面实例，真实路径同款），
    // 闲置再久也不锁
    AppLockEnforcer.instance
        .setHeld(true, owner: tester.state(find.byType(ChatPage)));
    await tester.pump(Duration(seconds: kLockSeconds + 5));
    expect(find.byType(LockPage), findsNothing);

    // 页面被销毁（切空间/回向导/通道被撤销的真实路径）——dispose 兜底清 held
    unawaited(Navigator.of(testStateContext(tester)).pushReplacement(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('away'))),
    ));
    await tester.pumpAndSettle();
    expect(AppLockEnforcer.instance.held, isFalse);

    await tester.pump(Duration(seconds: kLockSeconds + 2));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsOneWidget);
  });

  testWidgets('未置过 held 的 ChatPage 销毁 → 不清他人的通话豁免（归属 P3）', (tester) async {
    final db = await _pumpChat(tester, withPin: true);
    addTearDown(db.close);

    // 另一共存实例（真实路径：pushReplacement 过渡期两个 ChatPage 短暂共存）
    // 已把豁免置 true（owner=那个页面）；本页从未通话、没置过 held。
    AppLockEnforcer.instance.setHeld(true, owner: Object());

    // 本页销毁（pushReplacement 走 dispose 兜底）→ 不得误清他人的豁免
    unawaited(Navigator.of(testStateContext(tester)).pushReplacement(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('away'))),
    ));
    await tester.pumpAndSettle();
    expect(AppLockEnforcer.instance.held, isTrue,
        reason: 'dispose 只清自己置过的 held（_reportedHeld 归属）');

    // 豁免仍在 → 闲置到点照旧不锁
    await tester.pump(Duration(seconds: kLockSeconds + 2));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsNothing);
    AppLockEnforcer.instance.resetForTest();
  });

  testWidgets('广播增量有界：外部清 PIN 不产生广播回环', (tester) async {
    // 2026-12-07 dawnWallet 评审建议：挡住"接收方在广播回调里无守卫回报"的
    // 误改——那会把"广播→重查→回报→广播"回环放回来（真变守卫是承重墙）。
    final db = await _pumpChat(tester, withPin: true);
    addTearDown(db.close);
    final revisionBefore = AppLockEnforcer.instance.configRevision.value;

    // 外部路径（向导页弹窗）：写库清除 + 集中回报执法器
    await AppLockService(db).clearPackage();
    AppLockEnforcer.instance.setPinStatus(false);
    await tester.pumpAndSettle();

    // 增量应收敛：+1 外部回报，+1 ChatPage 自查回报（真变守卫后）。
    // 若守卫被删，回环会让增量爆掉或 pumpAndSettle 挂起，两者都算失败。
    final delta = AppLockEnforcer.instance.configRevision.value - revisionBefore;
    expect(delta, inInclusiveRange(1, 2),
        reason: '外部清 PIN 的广播应收敛（外部回报 + ChatPage 自查回报各一次）');
    AppLockEnforcer.instance.resetForTest();
  });
}

/// 测试里拿 Navigator 的便捷入口：MaterialApp 挂了执法器的根 key。
BuildContext testStateContext(WidgetTester tester) =>
    AppLockEnforcer.navigatorKey.currentState!.context;
