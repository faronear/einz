// 回归测试（2026-12-07）：锁屏页渐变背景必须撑满全屏。
//
// 根因链（白卡版实测）：Scaffold body 给子节点松约束，Container(decoration:
// 渐变) 在松约束下缩到子高度（实测 251/844），下半屏露底色——"渐变只盖上半
// 屏"。现最小方案（老板定稿）渐变放**最外层**（_lockGradient 包 MenuScrim→
// Scaffold，Scaffold/AppBar 透明）：外层跟随 Scaffold 撑满（Scaffold 松约束
// 下仍取满），body 内容保持原始布局。
//
// 站岗点：锁屏页里 Scaffold 与渐变 Container 都必须撑满路由给的全屏尺寸。
// 若有人把渐变挪回 body 里（松约束下会缩）或去掉撑满机制，本测试红。

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:einz/data/app_lock.dart';
import 'package:einz/data/local_database.dart';
import 'package:einz/l10n/app_localizations.dart';
import 'package:einz/lock_page.dart';
import 'package:einz_shared/einz_shared.dart';

void main() {
  setUpAll(() async {
    await sodium();
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  Future<void> pumpLock(WidgetTester tester, LocalDatabase db) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: LockPage(db: db, canDismiss: false),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('无 PIN 分支：MenuScrim 下 Scaffold 撑满全屏', (WidgetTester tester) async {
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpLock(tester, db);

    final scaffoldRect = tester.getRect(find.byType(Scaffold));
    expect(scaffoldRect.height, 844,
        reason: '整页 Scaffold 必须撑满全屏（MenuScrim 松约束链路上的基线）');

    // 渐变 Container（最外层 _lockGradient）也必须撑满——Scaffold 满而它不满
    // 的话，下半屏露的是底色，同样表现为"渐变只有上半截"
    final gradientContainers = tester
        .widgetList<Container>(find.byType(Container))
        .where((c) =>
            c.decoration is BoxDecoration &&
            (c.decoration as BoxDecoration).gradient != null)
        .toList();
    expect(gradientContainers, hasLength(1), reason: '应只有一个渐变 Container');
    final gradientRect = tester.getRect(find.byWidget(gradientContainers.single));
    expect(gradientRect.height, 844,
        reason: '渐变 Container（最外层 _lockGradient）应撑满全屏（实际 ${gradientRect.height}）');
  });

  testWidgets('解锁分支：MenuScrim 下 Scaffold 撑满全屏', (WidgetTester tester) async {
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await AppLockService(db).setPin('123456',
        payload: const AppLockPayload(
          spaceKeyB64: 'dGhlLXNwYWNlLWtleQ==',
          spaceId: 'space-test',
          entranceId: 'dev-a',
          keyVersion: 1,
          token: 'tok-123',
        ));

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await pumpLock(tester, db);

    final scaffoldRect = tester.getRect(find.byType(Scaffold));
    expect(scaffoldRect.height, 844,
        reason: '解锁分支同样必须撑满全屏（与无 PIN 分支共用 _lockBodyCard）');
  });
}
