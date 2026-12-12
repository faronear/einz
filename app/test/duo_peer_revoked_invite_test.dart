// 回归测试（老板 2026-12-12 实测）：duo 空间里对方**加入过、但所有通道都被撤销**
// （丢了手机/unbind 了设备）时，状态条与切秘境卡片曾把它当成"从没加入"：
//  ① 状态行写「待加入 / Waiting」（名字明明显示着对方）；
//  ② 尾块挂「邀请」——点下去服务端 409 DUO_FULL（duo 恒 2 人，身份没少），
//     通知条报"这是双人秘境，不可添加成员"。
// 正确口径：身份在 = 只有「重新邀请」（attach 回原身份，要共享口令）；「待加入」
// 只留给"空间里除我之外没有别的身份"。切秘境卡片的 peerJoined 同口径。

import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:einz/chat_page.dart';
import 'package:einz/data/app_lock.dart';
import 'package:einz/data/local_database.dart';
import 'package:einz/l10n/app_localizations.dart';
import 'package:einz_shared/einz_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'real_async_settle.dart';

/// 文案断言一律从 l10n 取（改文案不弄红测试）。
final AppLocalizations _zh = lookupAppLocalizations(const Locale('zh'));

/// 成员表里有对方（身份在），但通道表里只有我的一条在用通道 + 对方一条**已撤销**
/// 的通道——正是老板本机那个 duo 空间的形状（对方 unbind 了设备）。
class _Api extends ApiClient {
  _Api({this.peerInSpace = true}) : super('http://fake');

  final bool peerInSpace;

  @override
  Future<SpaceResult> getSpace(String token) async => SpaceResult(
        spaceId: 'space-demo',
        entrances: const [],
        memberNames: {
          'member-me': 'Lukas',
          if (peerInSpace) 'member-peer': '1111',
        },
        memberGenders: {
          'member-me': 'male',
          if (peerInSpace) 'member-peer': 'female',
        },
        memberSlots: {
          'member-me': 0,
          if (peerInSpace) 'member-peer': 1,
        },
        mode: 'duo',
        maxMembers: 0,
      );

  @override
  Future<List<Map<String, dynamic>>> listEntrances(String token) async => [
        {
          'entrance_id': 'dev-a',
          'entrance_name': 'iMac',
          'member_id': 'member-me',
          'connected_at': null,
          'status': 'active',
        },
        if (peerInSpace)
          {
            'entrance_id': 'dev-b',
            'entrance_name': 'iPhone',
            'member_id': 'member-peer',
            'connected_at': null,
            'offline_since': DateTime.now().millisecondsSinceEpoch,
            'status': 'revoked',
          },
      ];

  @override
  Future<Uint8List?> getAvatar(String memberId) async => null;

  @override
  Future<NotifyEmailStatus> getNotifyEmail(String token) async =>
      NotifyEmailStatus(state: 'none');

  @override
  Future<({List<MessageEnvelope> messages, List<Map<String, dynamic>> attachmentsMeta, int lastSequence, bool hasMore, List<({int id, String messageId, String? memberId, int serverSequence})> recalls, int lastRecallId})>
      sync(String token, {int after = 0, int limit = 100, int afterRecall = 0}) async => (
            messages: <MessageEnvelope>[],
            attachmentsMeta: <Map<String, dynamic>>[],
            lastSequence: after,
            hasMore: false,
            recalls: const <({int id, String messageId, String? memberId, int serverSequence})>[],
            lastRecallId: 0,
          );
}

Future<LocalDatabase> _pumpChat(WidgetTester tester, _Api api) async {
  final db = LocalDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final spaceKey = await generateSpaceKey();
  await tester.pumpWidget(MaterialApp(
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
      api: api,
      enableWs: false,
      memberId: 'member-me',
      memberName: 'Lukas',
      entranceName: 'iMac',
      peerName: '1111',
    ),
  ));
  await tester.pump(const Duration(milliseconds: 300)); // 等 getSpace / listEntrances
  await tester.pumpAndSettle();
  return db;
}

void main() {
  disableAnimationsInTests();

  testWidgets('对方身份在、通道已撤销 → 状态条挂「重新邀请」，不挂「邀请」、不写「待加入」',
      (tester) async {
    await _pumpChat(tester, _Api());

    expect(find.text(_zh.chatPageInviteJoinLink), findsNothing,
        reason: '身份已存在：再「邀请」会开新身份，duo 满 2 人必被 DUO_FULL 挡回');
    expect(find.text(_zh.chatPageMembersReinvite), findsOneWidget,
        reason: '只能「重新邀请」（attach 回原身份）');
    expect(find.text(_zh.memberPending), findsNothing,
        reason: '对方加入过，名字都显示着——不该再写「待加入」');
  });

  testWidgets('点状态条「重新邀请」→ 先要共享口令（与「我的同伴」弹层同一动作）',
      (tester) async {
    await _pumpChat(tester, _Api());

    await tester.tap(find.text(_zh.chatPageMembersReinvite));
    await tester.pumpAndSettle();
    expect(find.text(_zh.chatPageReinvitePassphraseTitle), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空间里确实只有我一个身份 → 仍挂「邀请」+「待加入」', (tester) async {
    await _pumpChat(tester, _Api(peerInSpace: false));

    expect(find.text(_zh.chatPageInviteJoinLink), findsOneWidget);
    expect(find.text(_zh.chatPageMembersReinvite), findsNothing);
    expect(find.text(_zh.memberPending), findsOneWidget);
  });

  testWidgets('身份在、通道已撤销 → 落盘 peerJoined=true（切秘境卡片也不写「待加入」）',
      (tester) async {
    final db = await _pumpChat(tester, _Api());
    final profile = await AppLockService(db).loadProfile(spaceId: 'space-demo');
    expect(profile['peerMemberId'], 'member-peer',
        reason: '卡片要能按身份显示对方头像');
    expect(profile['peerJoined'], isTrue,
        reason: '判据是成员表：身份在就算加入过（设备被 unbind 也不算没来）');
  });

  testWidgets('空间里确实只有我一个身份 → 落盘 peerJoined=false', (tester) async {
    final db = await _pumpChat(tester, _Api(peerInSpace: false));
    final profile = await AppLockService(db).loadProfile(spaceId: 'space-demo');
    expect(profile['peerJoined'], isFalse);
    expect(profile['peerMemberId'], ''); // 没记过 → loadProfile 归一成空串
  });
}
