// 冒烟测试（2026-12-07）：新建空间（零消息）进聊天页——reverse 列表改造
// （commit 1799c657）后，空消息流必须正常构建不抛错。
// 老板真机报「新建秘境 → 欢迎弹窗 → 进不去对话页」：验证聊天页挂载/构建。

import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:einz/chat_page.dart';
import 'package:einz/data/local_database.dart';
import 'package:einz/l10n/app_localizations.dart';
import 'package:einz_shared/einz_shared.dart';

void main() {
  testWidgets('新空间（零消息）进聊天页：页面正常渲染出输入框', (WidgetTester tester) async {
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: ChatPage(
        spaceId: 'space-brand-new',
        entranceId: 'dev1',
        spaceKey: Uint8List.fromList(List<int>.filled(32, 1)),
        keyVersion: 1,
        token: 'tok',
        db: db,
        api: ApiClient('http://fake'),
        enableWs: false,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    // 消息流（空）+ 底部输入框都在：页面没有构建崩溃
    expect(find.byType(ChatPage), findsOneWidget);
    expect(find.byType(TextField), findsWidgets,
        reason: '空空间的聊天页应渲染出输入框（页面未崩溃）');
  });
}
