// 复现测试（2026-12-07 老板真机报）：已有空间 + 已设锁屏码，从「新建/加入空间」
// 再建一个秘境——欢迎弹窗点「进入秘境」后停在渐变空页，进不了对话页。
//
// 链路：addSpaceFlow（space_switcher.dart）onCompleted =
//   addSpace(payload, pin) → pop 向导 → switchToSpace 换进新空间。
// _finish 里 unawaited(_fire-and-forget)——onCompleted 若抛异常会被静默吞掉，
// 现象正是"弹窗关了但没反应"。

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:einz_shared/einz_shared.dart';

import 'package:einz/data/app_lock.dart';
import 'package:einz/data/local_database.dart';
import 'package:einz/data/server_config.dart';
import 'package:einz/data/vault_session.dart';
import 'package:einz/l10n/app_localizations.dart';
import 'package:einz/setup_page.dart';

final AppLocalizations _zh = lookupAppLocalizations(const Locale('zh'));

AppLockPayload _payload(String spaceId, String token) => AppLockPayload(
      spaceId: spaceId,
      entranceId: 'dev-$spaceId',
      spaceKeyB64: 'a2V5LSRzPACE'.replaceAll('\$', spaceId), // 不重要，非空即可
      keyVersion: 1,
      token: token,
      publicKeyB64: 'pk',
      privateKeyB64: 'sk',
    );

void main() {
  setUpAll(() async {
    await sodium(); // Space Key 生成 + PIN 包 Argon2 加密都需要 libsodium
    FlutterSecureStorage.setMockInitialValues({});
    // _autoEntranceName 走 device_info_plus 平台通道——测试 fake-async 下
    // 平台消息永不返回会让 _finish 挂死，mock 掉（model 非空即可）
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('dev.fluttercommunity.plus/device_info'),
            (call) async => {'model': 'TestMac'});
  });

  setUp(() {
    VaultSession.publish(null);
  });

  testWidgets('已有 PIN + addSpaceFlow 闭包：create 完成后应换进新空间聊天页',
      (WidgetTester tester) async {
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    // 本机已有空间 space-old，且已设锁屏码（老板场景）
    final lock = AppLockService(db);
    await lock.setPin('123456', payload: _payload('space-old', 'tok-old'));
    expect(VaultSession.current!.active!.spaceId, 'space-old');

    final onCompletedLog = <String>[];
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Scaffold(
        body: Builder(builder: (outerContext) {
          // 真实 addSpaceFlow 结构：从"旧聊天页"push 向导——switchToSpace 的
          // pushReplacement 才有路由可替换
          return Center(
            child: FilledButton(
              onPressed: () => Navigator.of(outerContext).push(MaterialPageRoute(
                builder: (_) => Builder(builder: (wizardContext) {
                  // ★ 与 space_switcher.addSpaceFlow 的 onCompleted 逐行同款
                  return SetupPage(
                    db: db,
                    existingPin: '123456',
                    probeServer: (_) async => const ServerHealth(
                        ok: true, protocolVersion: 'v2-multiverse', capabilities: <String>[]),
                    createOverride: () async => const SpaceCreateResult(
                      spaceId: 'space-new',
                      spaceAddress: '0x00',
                      joinToken: 'tok-1',
                      link: 'https://einz.tic.cc/join/tok-1',
                      expiresAt: 9999999999,
                      entranceId: 'dev1',
                      creatorMemberId: 'memberA',
                      sessionToken: 'tok-new',
                    ),
                    onCompleted: (wizardContext, payload) async {
                      try {
                        await lock.addSpace(payload, pin: '123456');
                        onCompletedLog.add('addSpace-ok');
                      } catch (e) {
                        onCompletedLog.add('addSpace-throw: $e');
                      }
                      if (!wizardContext.mounted) {
                        onCompletedLog.add('context-unmounted-before-pop');
                        return;
                      }
                      Navigator.of(wizardContext).pop();
                      if (!outerContext.mounted) {
                        onCompletedLog.add('context-unmounted-before-switch');
                        return;
                      }
                      // switchToSpace 的凭证半边（导航半边 pushReplacement 换
                      // ChatPage 不在此测：测试环境挂真实 ChatPage 会连 WS，
                      // 其渲染由 chat_page_empty_space_test 冒烟覆盖）
                      onCompletedLog.add('setActiveSpace');
                      await AppLockService(db).setActiveSpace(payload.spaceId);
                      onCompletedLog.add('setActiveSpace-done');
                    },
                  );
                }),
              )),
              child: const Text('open-wizard'),
            ),
          );
        }),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('open-wizard'));
    await tester.pumpAndSettle();

    // 走完 create 向导到欢迎弹窗（同 setup_create_complete_test）
    await tester.tap(find.text(_zh.setupEntryCreate));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Lukas');
    await tester.tap(find.byIcon(Icons.male));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_zh.wizardNext));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_zh.wizardSpaceKindDuo));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_zh.wizardNext));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'abc12345');
    await tester.enterText(fields.last, 'abc12345');
    await tester.tap(find.text(_zh.wizardNext));
    await tester.pumpAndSettle();

    expect(find.text(_zh.welcomeDialogTitleCreate), findsOneWidget);

    // ★ 核心：点「进入秘境」→ onCompleted 链路 → 应换进新空间
    await tester.tap(find.text(_zh.welcomeDialogStart));
    // onCompleted 是 unawaited fire-and-forget：等异步链（saveProfile/addSpace/
    // switchToSpace 里有多轮文件与加密 IO）真正走完再断言
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 1));
    }

    // 凭证层：新空间已入 Vault 且为 active
    expect(VaultSession.current!.active!.spaceId, 'space-new',
        reason: 'addSpace 后新空间应为当前空间');
    // 导航层：欢迎弹窗已关、向导页已关（switchToSpace pushReplacement 换进聊天页）
    expect(find.text(_zh.welcomeDialogStart), findsNothing,
        reason: '欢迎弹窗应已关闭');
    expect(find.byType(SetupPage), findsNothing,
        reason: '点「进入秘境」后向导页应被关闭并进入聊天页');
  });
}
