// 回归测试（2026-12-10 老板定：解绑最后一个空间时连 PIN 一起删）：
// 单空间 + PIN → removeSpace 解绑 → 设备上已无任何秘密，锁包/防爆破状态应被
// 清掉（isSetup 翻 false），随后回向导走**纯明文模式**完成——全程不再有锁屏码
// 验证弹窗（「锁屏码错误」/完成页卡死系列 bug 的共同根源就是「空 Vault + PIN」）。
//
// 链路：removeSpace（聊天页无 pin 路径）→ _clearPinIfNoSpacesLeft →
// pushSetupFlow 的向导（existingPin=null）→ create 全流程 → savePlain 落盘。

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

  // —— 第一段：纯凭证层（普通 test()，避开 FakeAsync，好定位挂点）——
  test('解绑最后一个空间：PIN 连带清除', () async {
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    // 本机只有一个空间，且已设锁屏码（老板场景）
    final lock = AppLockService(db);
    await lock.setPin('123456', payload: _payload('space-old', 'tok-old'));
    expect(await lock.isSetup, true, reason: '前置：锁屏码已设置');

    // 解绑（聊天页路径：没有 pin 可给）
    await lock.removeSpace('space-old');

    // ★ 核心断言：最后一个空间解绑后 PIN 连带清除（老板 2026-12-10 定）——
    // 否则冷启动还会进锁屏页、回向导每一步都要再过一次锁屏码
    expect(await lock.isSetup, false, reason: '最后空间解绑后 PIN 应连带清除');
    expect(VaultSession.current!.spaces, isEmpty, reason: '内存 Vault 应为空');
  }, timeout: const Timeout(Duration(minutes: 2)));

  // —— 第二段：向导纯明文全流程（testWidgets）——
  testWidgets('解绑后向导纯明文完成且不再要锁屏码', (WidgetTester tester) async {
    debugPrint('TEST-MARK: wizard-start');
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final lock = AppLockService(db);
    // runAsync：FakeAsync 里真实异步 IO（文件删除/SecureStore/加密）的回包永远
    // 送不进测试事件循环，setPin/removeSpace 直接 await 会挂到超时——放进
    // runAsync 用真实事件循环跑（见 testWidgets 用例的 timeout 说明）。
    await tester.runAsync(() async {
      await lock.setPin('123456', payload: _payload('space-old', 'tok-old'));
      await lock.removeSpace('space-old');
    });
    expect(await lock.isSetup, false, reason: '前置：PIN 应已随解绑清除');

    // 回向导（pushSetupFlow 的明文路径：existingPin 不传）。锁屏码验证弹窗
    // 不应出现——明文模式下凭证由向导 savePlain 直接落盘。
    debugPrint('TEST-MARK: before-pump');
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: SetupPage(
        db: db,
        probeServer: (_) async {
          debugPrint('TEST-MARK: probe-called');
          return const ServerHealth(ok: true, protocolVersion: 'v2-multiverse', capabilities: <String>[]);
        },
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
        // 与 pushSetupFlow 的完成回调同构：已设锁才索取 pin，未设锁只有导航
        onCompleted: (wizardContext, payload) async {
          expect(await lock.isSetup, false,
              reason: '完成回调里仍不应有锁屏码——明文模式不需要验证');
        },
      ),
    ));
    debugPrint('TEST-MARK: before-first-settle');
    await tester.pumpAndSettle(const Duration(seconds: 1), EnginePhase.paint, const Duration(seconds: 5));
    debugPrint('TEST-MARK: pumped+settled');
    await tester.pumpAndSettle();
    debugPrint('TEST-MARK: entry-settled');

    // 走完 create 向导到欢迎弹窗（同 add_space_pin_flow_test）
    await tester.tap(find.text(_zh.setupEntryCreate));
    debugPrint('TEST-MARK: tapped-create');
    await tester.pumpAndSettle();
    debugPrint('TEST-MARK: create-settled');
    await tester.enterText(find.byType(TextField), 'Lukas');
    await tester.tap(find.byIcon(Icons.male));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_zh.wizardNext));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_zh.wizardSpaceKindDuo));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_zh.wizardNext));
    debugPrint('TEST-MARK: tapped-next-to-passphrase');
    await tester.pumpAndSettle();
    debugPrint('TEST-MARK: passphrase-settled');
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'abc12345');
    await tester.enterText(fields.last, 'abc12345');
    await tester.tap(find.text(_zh.wizardNext));
    debugPrint('TEST-MARK: tapped-next-final');
    await tester.pumpAndSettle();
    debugPrint('TEST-MARK: final-settled');

    // 2026-12-11 双方案并存：本用例模拟"解绑最后空间后重走向导"（onCompleted
    // 非空，与 pushSetupFlow 同构）→ 分流走直达完成，不弹欢迎窗
    expect(find.text(_zh.welcomeDialogTitleCreate), findsNothing,
        reason: '多空间路径跳过仪式页，不应弹欢迎窗');

    // ★ 核心断言 2：全程没有锁屏码验证弹窗（明文模式不该再要 PIN）
    expect(find.text(_zh.promptLockCodeTitle), findsNothing,
        reason: '明文模式向导不应出现锁屏码验证弹窗');

    // _finish → onCompleted；等异步链（saveProfile/savePlain 里的多轮加密 IO）
    // 真正走完再断言
    debugPrint('TEST-MARK: finish-async-done');
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    // 凭证层：新空间已明文落盘并成为 active（savePlain → writePlainVault 发布）
    expect(VaultSession.current!.active!.spaceId, 'space-new',
        reason: '明文落盘后新空间应为当前空间');
    final plain = await lock.loadPlain();
    expect(plain, isNotNull, reason: '应存在明文 Vault（未设锁模式的落盘形态）');
    expect(plain!.spaceId, 'space-new');
    // 明文落盘不应复活 PIN
    expect(await lock.isSetup, false, reason: '明文落盘后仍不应有锁屏码');
  }, timeout: const Timeout(Duration(seconds: 60)));
}
