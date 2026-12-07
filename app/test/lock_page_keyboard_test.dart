// 回归测试（2026-12-07 老板担心）：小屏手机键盘弹出压缩可视区时，锁屏页
// PIN 输入框不得溢出、必须在可视区内可见可输。
//
// 现最小方案（渐变背景+输入框白底，内容保持原始布局、无滚动包装）内容在
// 原始高度（~195 < 可视区 212 = 568-56-300），恰好放得下。站岗点：内容再
// 增高（加提示行/错误行）或 padding 加大导致溢出时本测试因 RenderFlex
// overflow 红——届时补 SingleChildScrollView（框架自动把聚焦输入框滚进
// 可视区）或精简内容。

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
    await sodium(); // setPin 的 Argon2id 加密需要 libsodium
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('小屏+键盘弹出：PIN 输入框不溢出且在可视区内', (WidgetTester tester) async {
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    // 已设 PIN → 走解锁表单分支（含 autofocus 的 TextField）
    await AppLockService(db).setPin('123456',
        payload: const AppLockPayload(
          spaceKeyB64: 'dGhlLXNwYWNlLWtleQ==',
          spaceId: 'space-test',
          entranceId: 'dev-a',
          keyVersion: 1,
          token: 'tok-123',
        ));

    // iPhone SE 级小屏：320×568 逻辑像素
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 模拟键盘弹出：数字键盘在小屏上约 300pt 高——可视区只剩 268，
    // 比表单内容（~292）还矮，无滚动包装必溢出
    const keyboardHeight = 300.0;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          viewInsets: const EdgeInsets.only(bottom: keyboardHeight),
        ),
        child: child!,
      ),
      home: LockPage(db: db, canDismiss: false),
    ));
    await tester.pumpAndSettle(); // autofocus 聚焦 + isSetup 异步读完成

    // 核心断言：PIN 输入框存在（autofocus 已聚焦）
    final field = find.byType(TextField);
    expect(field, findsOneWidget, reason: '解锁表单应渲染 PIN 输入框');
    // 且落在键盘上方的可视区内（框架自动把聚焦输入框滚进可视区；
    // 溢出未被吸收的话上面的 pumpAndSettle 阶段就会因 RenderFlex 报错红掉）
    final rect = tester.getRect(field);
    expect(rect.bottom, lessThanOrEqualTo(568 - keyboardHeight + 1),
        reason: '输入框底边不得超出键盘上方可视区（bottom=${rect.bottom}）');
  });
}
