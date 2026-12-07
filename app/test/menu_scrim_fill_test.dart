// 回归测试（2026-12-07）：锁屏页渐变背景必须撑满全屏。
//
// 根因链：Scaffold body 给子节点**松约束**，Container(decoration: 渐变) 在
// 松约束下缩到子高度——_lockBodyCard 的 Column 没有撑高元素时渐变只剩内容
// 高（实测 ~250/844），下半屏露底色（真机"渐变只盖上半屏"）。向导页
// Container(渐变)→Column→**Expanded** 是已验证的撑满结构，锁屏页照搬。
//
// 站岗点：MenuScrim 包着的锁屏页里，Scaffold 与渐变 Container 都必须撑满
// 路由给的全屏尺寸。若有人去掉 Expanded（或再引入同类松约束收缩），本测试红。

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

    // 渐变 Container（_lockBodyCard 的根）也必须撑满——Scaffold 满而它不满
    // 的话，下半屏露的是 Scaffold 底色，同样表现为"渐变只有上半截"
    final gradientContainers = tester
        .widgetList<Container>(find.byType(Container))
        .where((c) =>
            c.decoration is BoxDecoration &&
            (c.decoration as BoxDecoration).gradient != null)
        .toList();
    expect(gradientContainers, hasLength(1), reason: '应只有一个渐变 Container');
    final gradientRect = tester.getRect(find.byWidget(gradientContainers.single));
    expect(gradientRect.height, 844,
        reason: '渐变 Container 应撑满全屏——body 松约束下无 Expanded 会缩到内容高（实际 ${gradientRect.height}）');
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
