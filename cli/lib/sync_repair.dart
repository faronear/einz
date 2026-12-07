// 序号回收补洞（纯逻辑，可单测）——与 App 的 MessageRepository.repairReusedSequences
// 同款，2026-12-07。
//
// 背景：服务端曾按 MAX(server_sequence)+1 分配序号，而撤回是真删消息行 → 撤回尾部
// 后新消息复用了**已发放**的旧 seq。客户端锚点只前进，锚点已越过该 seq 的设备就
// 永远拉不到那条新消息（各设备锚点不同 → 各设备缺的条各不相同）。服务端已改成
// "序号永不回收"，本函数负责把**已发生**的缺口按本机锚点补回来。
//
// 本文件只做"算出要补哪几条"：不落盘、不推进锚点。调用方（chat_core）负责写入
// 本地库；[hasMessage] 用来跳过本机已有的 message_id（幂等、不复活墓碑行）。

import 'package:einz_shared/einz_shared.dart';

/// `/sync` 的最小页面形状（只取补洞需要的字段，便于注入假实现单测）。
typedef SyncPage = ({
  List<MessageEnvelope> messages,
  List<Map<String, dynamic>> attachmentsMeta,
  List<({int id, String messageId, String? memberId, int serverSequence})> recalls,
  int lastRecallId,
});

/// [after] / [afterRecall] 两个游标各取一页（与 ApiClient.sync 同名参数语义一致）。
typedef SyncPageFetch = Future<SyncPage> Function(int after, int afterRecall);

/// 补回的一条：信封 + 其 seq + 该页附带的附件元数据。
typedef ReusedSeqHit = ({
  MessageEnvelope env,
  int seq,
  List<Map<String, dynamic>> attachmentsMeta,
});

/// 按本机锚点算出"被复用的 seq 上现在存着、而本机没有"的那几条消息。
///
/// 步骤：① 翻页取全部撤回标记，收集 `seq <= anchor` 的候选（只有被撤回删掉的
/// seq 才可能被复用）；② 对每个候选 S 精确请求一页 `after=S-1, limit=1`，只认
/// 恰好落在 S 的那条。
///
/// 返回按 seq 升序。anchor <= 0（从没同步过/新装）直接返回空——正常 sync 会从
/// 头拉全，不存在缺口。
Future<List<ReusedSeqHit>> collectReusedSeqRepairs({
  required int anchor,
  required SyncPageFetch fetch,
  required bool Function(String messageId) hasMessage,
}) async {
  if (anchor <= 0) return const [];

  // 1) 撤回标记 → 候选 seq（每页 500，按 recalls.id 水位翻页）
  final candidates = <int>{};
  var recallCursor = 0;
  while (true) {
    final page = await fetch(anchor, recallCursor);
    for (final recall in page.recalls) {
      if (recall.serverSequence <= anchor) candidates.add(recall.serverSequence);
    }
    if (page.recalls.length < 500) break;
    recallCursor = page.recalls.last.id;
  }

  // 2) 逐个候选精确补拉：只看恰好落在该 seq 的那一条
  final out = <ReusedSeqHit>[];
  for (final seq in candidates.toList()..sort()) {
    final page = await fetch(seq - 1, 0);
    final matches = page.messages.where((m) => m.serverSequence == seq);
    if (matches.isEmpty) continue; // 该 seq 现在空着（只撤没复用）
    final env = matches.first;
    if (hasMessage(env.messageId)) continue; // 本机已有：幂等，不重复写
    out.add((env: env, seq: seq, attachmentsMeta: page.attachmentsMeta));
  }
  return out;
}
