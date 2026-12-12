// 回归：空间卡被 LongPressDraggable 抢走点按时，原地松手（无位移）应补做
// 「选中该空间」而不是什么都不做 / 触发一轮 _load 刷新（老板 2026-12-12）。
// 模拟方式：长按卡片 200ms（越过 150ms delay 启动 drag）后原地抬起——
// 这正是点按被长按识别器抢走的确定性等价场景，无需制造真机长帧抖动。
import 'dart:ui' show PointerDeviceKind;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:einz_shared/einz_shared.dart';

import 'package:einz/data/app_lock.dart';
import 'package:einz/data/local_database.dart';
import 'package:einz/data/vault_session.dart';
import 'package:einz/l10n/app_localizations.dart';
import 'package:einz/widgets/space_switcher.dart';

class _FakeApi extends ApiClient {
  _FakeApi() : super('http://fake');
  @override
  Future<int> unreadCount(String token) async => 0;
}

void main() {
  testWidgets('长按卡片原地松手（无位移）→ 选中该空间并关闭弹层',
      (WidgetTester tester) async {
    final db = LocalDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final spaces = <AppLockPayload>[
      AppLockPayload(
          spaceKeyB64: 'a2V5MA==',
          spaceId: 'space-0',
          entranceId: 'dev-0',
          keyVersion: 1,
          token: 'tok-0'),
      AppLockPayload(
          spaceKeyB64: 'a2V5MQ==',
          spaceId: 'space-1',
          entranceId: 'dev-1',
          keyVersion: 1,
          token: 'tok-1'),
    ];
    await db.batch((batch) => batch.insertAll(
          db.spaces,
          [for (final s in spaces) SpacesCompanion.insert(spaceId: s.spaceId)],
        ));
    VaultSession.publish(VaultPayload(spaces: spaces));
    addTearDown(() => VaultSession.publish(null));

    SpacePick? picked;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async =>
              picked = await showSpacePicker(ctx, db: db, api: _FakeApi()),
          child: const Text('开'),
        ),
      ),
    ));
    await tester.tap(find.text('开'));
    await tester.pumpAndSettle();

    // 对第一张卡长按 200ms 后原地松手（模拟被长按抢走的点按）
    final card = find.byType(LongPressDraggable<String>).first;
    final center = tester.getCenter(card);
    final gesture =
        await tester.startGesture(center, pointer: 1, kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 200)); // 越过 150ms delay
    await gesture.up();
    await tester.pumpAndSettle();

    expect(picked, isNotNull, reason: '原地松手应补做选中、关闭弹层');
    expect(picked!.spaceId, 'space-0');
  });
}
