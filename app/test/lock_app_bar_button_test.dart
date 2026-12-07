// LockAppBarButton（顶栏锁屏按钮共享组件，聊天页/向导页共用）单测：
// 1. 已设 PIN → 显示图标+时长标签，单击弹严格覆盖锁屏；
// 2. 未设 PIN → 恒不显示（锁屏不激活，摆着误导）；
// 3. 长按回调触发后组件自动重查状态（清除 PIN 后按钮消失）。
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:einz/app_lock_enforcer.dart';
import 'package:einz/chat_page.dart' show showSetLockDialogFor;
import 'package:einz/data/app_lock.dart';
import 'package:einz/data/local_database.dart';
import 'package:einz/data/vault_session.dart';
import 'package:einz/l10n/app_localizations.dart';
import 'package:einz/lock_page.dart';
import 'package:einz/widgets/lock_app_bar_button.dart';
import 'package:einz_shared/einz_shared.dart';

Future<LocalDatabase> _pumpButton(
  WidgetTester tester, {
  required bool withPin,
  Future<void> Function()? onConfigure,
}) async {
  final db = LocalDatabase.forTesting(NativeDatabase.memory());
  final spaceKey = await generateSpaceKey();
  if (withPin) {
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
  await tester.pumpWidget(MaterialApp(
    navigatorKey: AppLockEnforcer.navigatorKey,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('zh'),
    home: Scaffold(
      appBar: AppBar(actions: [
        LockAppBarButton(db: db, onConfigure: onConfigure),
      ]),
      body: const SizedBox(),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 300)); // 等 PIN/时长自查完成
  return db;
}

/// 文案断言一律走 l10n 生成代码（不绑字面串）。
final AppLocalizations _zh = lookupAppLocalizations(const Locale('zh'));

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    VaultSession.publish(null);
    AppLockEnforcer.instance.resetForTest();
  });

  testWidgets('已设 PIN → 显示图标+时长标签；单击弹严格覆盖锁屏', (tester) async {
    final db = await _pumpButton(tester, withPin: true);
    addTearDown(db.close);

    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    // 徽标用只量纲单位（d/h/m/s，与聊天页阅后即焚徽标同规则），非中文文案
    expect(find.text('1m'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.lock_outline));
    await tester.pumpAndSettle();
    expect(find.byType(LockPage), findsOneWidget);
    expect(find.byType(BackButton), findsNothing); // 严格锁：无返回箭头
  });

  testWidgets('未设 PIN → 恒不显示', (tester) async {
    final db = await _pumpButton(tester, withPin: false);
    addTearDown(db.close);

    expect(find.byIcon(Icons.lock_outline), findsNothing);
  });

  testWidgets('外部路径清 PIN（菜单）→ 执法器广播后按钮自动消失（回归）', (tester) async {
    final db = await _pumpButton(tester, withPin: true);
    addTearDown(db.close);
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);

    // 模拟菜单「锁屏码」路径：写库清除 + 集中回报执法器
    //（showSetLockDialogFor 落盘后的同款回报，不经过按钮长按回调）
    await AppLockService(db).clearPackage();
    AppLockEnforcer.instance.setPinStatus(false);
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.lock_outline), findsNothing,
        reason: '菜单清 PIN 后执法器广播，按钮监听自查 DB → 自动消失');
  });

  testWidgets('长按回调落盘后组件自动重查：PIN 被清除 → 按钮消失', (tester) async {
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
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

    // 模拟宿主的"长按弹窗"：清除 PIN（真实路径走 _SetLockDialog 清除页）
    Future<void> onConfigure() async {
      await AppLockService(db).clearPackage();
    }

    await tester.pumpWidget(MaterialApp(
      navigatorKey: AppLockEnforcer.navigatorKey,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Scaffold(
        appBar: AppBar(
          actions: [LockAppBarButton(db: db, onConfigure: onConfigure)],
        ),
        body: const SizedBox(),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);

    await tester.longPress(find.byIcon(Icons.lock_outline));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.lock_outline), findsNothing,
        reason: '长按回调清除 PIN 后，组件自查刷新 → 按钮消失');
  });

  testWidgets('showSetLockDialogFor：清 PIN 后根部执法器同步停锁、时长以库为准',
      (tester) async {
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final spaceKey = await generateSpaceKey();
    final plain = AppLockPayload(
      spaceKeyB64: base64Encode(spaceKey),
      spaceId: 'space-demo',
      entranceId: 'dev-a',
      token: 'tok',
    );
    final lock = AppLockService(db);
    await lock.savePlain(plain);
    await lock.setPin('123456', payload: plain);

    final enforcer = AppLockEnforcer.instance;
    enforcer.start(db: db);
    await tester.pump(const Duration(milliseconds: 300)); // 等 start 的 PIN 自查
    // 把执法器时长调到一个与库不同的值：弹窗关闭后应被集中回报纠正回库里的值。
    // 用 1 小时避免它在弹窗交互期间真的到点布防。
    enforcer.setSeconds(3600);

    await tester.pumpWidget(MaterialApp(
      navigatorKey: AppLockEnforcer.navigatorKey,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Scaffold(
        body: Builder(builder: (context) => FilledButton(
          onPressed: () async {
            await showSetLockDialogFor(context, payload: plain, db: db);
          },
          child: const Text('open'),
        )),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 切「清除」标签页 → 输旧码 → 点主按钮（文案走 l10n，不绑字面串）
    await tester.tap(find.ancestor(
      of: find.text(_zh.chatPageSetLockClearButton),
      matching: find.byType(GestureDetector),
    ));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(TextField)),
        '123456');
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
    await tester.pumpAndSettle();

    expect(await lock.isSetup, isFalse, reason: 'PIN 应已清除');
    expect(enforcer.lockSeconds, await lock.loadLockSeconds(),
        reason: '弹窗落盘后执法器时长应以库为准同步');
    // 旧代码 enforcer 仍持 _hasPin=true：此后任何重排（这里用 setSeconds 模拟）
    // 都会布防，到点弹出"尚未设置锁屏码"的无效锁屏。
    enforcer.setSeconds(1);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(LockPage), findsNothing,
        reason: '清 PIN 回报后执法器应停锁，不再弹无效锁屏');
  });
}
