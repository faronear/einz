# 序号回收补洞：何时删、删什么、怎么说

> **已于 2026-12-09 执行完毕**：App 与 CLI/TUI 两侧的补洞代码和测试均按本文删除，
> `npm run testAll` 全绿。本文保留作历史记录（说明当时为何有这套代码、为何能删）。

2026-12-07 定的「一次性修复」退役手册。将来要删这两套补洞代码时，**先读本文**。

## 触发说法（老板原话即可）

> 删掉序号回收补洞（repairReusedSequences + cli sync_repair），所有设备都跑过一次了。

只要提到「序号回收补洞 / repairReusedSequences / sync_repair」，指的就是本文这一套。
若老板只说「删掉补洞」，先确认不是别的东西（如附件元数据自愈 `_healAttachments`）。

## 删之前必须成立的四件事

1. **服务端修复已在生产**：`server/src/messages.ts` 的序号分配是
   `max(messages.seq, recalls.server_sequence) + 1`（提交 `af7ec692`）。服务端没上是
   不能删的——新的复用会继续产生，补洞是唯一补偿手段。
2. **每台在用设备都跑过一次**：App 侧标记是 app_state 键
   `space.<spaceId>.sync_repair_reused_seq_v1=1`；CLI/TUI 侧是 store JSON 字段
   `sync_repair_reused_seq_v1: true`。跑过的空间/通道才有这个标记。
3. **对方设备已升级**（或老板接受「他那台设备的旧缺口不补了」）：补洞代码在设备本地，
   对方 10 月初安卓版不升级就永远没有这段逻辑。
4. **没有人在 `recalls` 表上做删除/裁剪**：整套修复的正确性依赖 recalls append-only。
   若将来加了保留期清理，先按 `spaces.next_sequence` 方案改造（见 worklog
   `wl20261207T015616.383949Z.json` 的权衡记录），再谈删补洞。

风险提示：在有标记的设备上，补洞插进来的行已经是普通本地行，删代码不会让它们消失；
但如果**某台受影响设备还没跑过**就删了代码，它那几条历史缺口将永远无法补回（不会再
新增缺口，只是旧账补不了）。

## 删除清单

### App（Dart）

- `app/lib/data/message_repository.dart`
  - `repairReusedSequences()` 整个方法（含文档注释）
  - `_repairFlagKey` / `_repairFlagDone()` / `_markRepairDone()`
- `app/lib/chat_page.dart`
  - `_loadInitial` 里 `await _repo.repairReusedSequences();` 及其上方两行注释
- `app/test/message_repository_test.dart`
  - 4 条用例：补洞补回 / 补洞幂等 / 补洞不碰已同步 / 补洞失败不置标记
  - FakeApi 里为补洞加的：`messageAtSeq`、`recallRows`、`syncRequests`、`failSync`
    字段，以及 `sync()` 开头「补洞用例的服务端语义」分支
- app_state 里残留的 `space.<spaceId>.sync_repair_reused_seq_v1` 行：无害，可不清；
  删空间时现有规则 `space.<id>.%` 会自动带走。

### CLI/TUI（Dart）

- `cli/lib/sync_repair.dart` —— 整文件删
- `cli/test/sync_repair_test.dart` —— 整文件删
- `cli/lib/chat_core.dart` —— `import 'package:einz_cli/sync_repair.dart';` +
  `sync()` 里「一次性补洞」整段（含 `store.syncRepairReusedSeqDone` 判断/置位）
- `cli/lib/store.dart` —— 字段 `syncRepairReusedSeqDone`、构造参数、toJson 的
  `sync_repair_reused_seq_v1`、fromJson 的解析
- `cli/test/store_anchor_test.dart` —— 「序号回收补洞标记」那条用例
- store JSON 里残留的 `sync_repair_reused_seq_v1` 字段：无害（fromJson 已删时忽略未知键）。

## 不要删

- `server/src/messages.ts` 的序号分配修复（这是真修复，永久保留）
- `server/test/sync_anchor.test.ts` 里两条「序号不回收」用例
- `docs/PROTOCOL.md` §5.3「序号永不回收」与 §5.2 锚点不变式
- `app/test/...` 里其余 sync/补发/撤回用例（与补洞无关）

## 删完的验收

`npm run testAll` 全绿（app / shared / cli / server），并确认 app 里不再有
`repairReusedSequences` 字样、cli 里不再有 `sync_repair` 文件。
