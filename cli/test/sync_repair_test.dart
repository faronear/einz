// 序号回收补洞的纯逻辑单测（2026-12-07）：只验证"算出要补哪几条"的规则，
// 落盘/展示由 chat_core.sync 负责（同 App 的 message_repository 测试）。
import 'package:einz_cli/sync_repair.dart';
import 'package:einz_shared/einz_shared.dart';
import 'package:test/test.dart';

MessageEnvelope _env(String messageId, int seq) => MessageEnvelope(
      v: 1,
      type: 'text',
      keyVersion: 1,
      messageId: messageId,
      senderEntranceId: 'dev-peer',
      nonce: 'bm9uY2U=',
      ciphertext: 'Y2lwaGVy',
      serverSequence: seq,
      createdAt: 1000,
    );

SyncPage _page({
  List<MessageEnvelope> messages = const [],
  List<Map<String, dynamic>> attachmentsMeta = const [],
  List<({int id, String messageId, String? memberId, int serverSequence})> recalls = const [],
  int lastRecallId = 0,
}) =>
    (
      messages: messages,
      attachmentsMeta: attachmentsMeta,
      recalls: recalls,
      lastRecallId: lastRecallId,
    );

void main() {
  test('补回被复用的 seq：候选 seq 上现在有消息、本机没有 → 返回它', () async {
    final calls = <({int after, int afterRecall})>[];
    Future<SyncPage> fetch(int after, int afterRecall) async {
      calls.add((after: after, afterRecall: afterRecall));
      if (after == 3) {
        return _page(
          recalls: [(id: 1, messageId: 'm-old', memberId: 'member-peer', serverSequence: 2)],
          lastRecallId: 1,
        );
      }
      if (after == 1) return _page(messages: [_env('m-new', 2)]);
      return _page();
    }

    final hits = await collectReusedSeqRepairs(
      anchor: 3,
      fetch: fetch,
      hasMessage: (_) => false,
    );

    expect(hits.length, 1);
    expect(hits.single.env.messageId, 'm-new');
    expect(hits.single.seq, 2);
    expect(calls, contains((after: 3, afterRecall: 0)), reason: '先取撤回标记');
    expect(calls, contains((after: 1, afterRecall: 0)), reason: '按 seq-1 精确补拉');
  });

  test('锚点 <= 0：不发任何请求（正常 sync 会从头拉全，不存在缺口）', () async {
    var called = 0;
    final hits = await collectReusedSeqRepairs(
      anchor: 0,
      fetch: (after, afterRecall) async {
        called++;
        return _page();
      },
      hasMessage: (_) => false,
    );
    expect(hits, isEmpty);
    expect(called, 0);
  });

  test('本机已有该 message_id → 跳过（幂等，不复活墓碑/已删行）', () async {
    final hits = await collectReusedSeqRepairs(
      anchor: 2,
      fetch: (after, afterRecall) async {
        if (after == 2) {
          return _page(
            recalls: [(id: 1, messageId: 'm-old', memberId: null, serverSequence: 1)],
            lastRecallId: 1,
          );
        }
        return _page(messages: [_env('m-exists', 1)]);
      },
      hasMessage: (id) => id == 'm-exists',
    );
    expect(hits, isEmpty);
  });

  test('候选 seq 现在空着（只撤没复用）→ 不补', () async {
    final hits = await collectReusedSeqRepairs(
      anchor: 5,
      fetch: (after, afterRecall) async {
        if (after == 5) {
          return _page(
            recalls: [(id: 1, messageId: 'm-old', memberId: null, serverSequence: 4)],
            lastRecallId: 1,
          );
        }
        // after=3 这一页里最小的是 seq 5（4 已被删且没复用）
        return _page(messages: [_env('m-later', 5)]);
      },
      hasMessage: (_) => false,
    );
    expect(hits, isEmpty, reason: '只认恰好落在候选 seq 的那一条');
  });

  test('撤回标记超过 500 条：按 recalls.id 水位翻页，候选不全丢', () async {
    final calls = <int>[];
    Future<SyncPage> fetch(int after, int afterRecall) async {
      calls.add(afterRecall);
      if (after >= 10) {
        if (afterRecall == 0) {
          return _page(
            recalls: [
              for (var i = 1; i <= 500; i++)
                (id: i, messageId: 'm-$i', memberId: null, serverSequence: 100 + i),
            ],
            lastRecallId: 500,
          );
        }
        return _page(
          recalls: [(id: 501, messageId: 'm-tail', memberId: null, serverSequence: 2)],
          lastRecallId: 501,
        );
      }
      // 候选 seq=2 的精确补拉页
      return _page(messages: [_env('m-tail', 2)]);
    }

    final hits = await collectReusedSeqRepairs(
      anchor: 10,
      fetch: fetch,
      hasMessage: (_) => false,
    );

    expect(calls, [0, 500, 0],
        reason: '首页满 500 才用右水位=500 翻页；第三次是候选 seq 的精确补拉');
    expect(hits.single.env.messageId, 'm-tail',
        reason: '第二页才出现的候选 seq 也要补到');
  });
}
