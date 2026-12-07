/**
 * 同步锚点语义回归（2026-12-07，"消息部分同步"取证）：
 * 客户端用 /sync 响应的 last_sequence 推进本地锚点（只前进）。不变式：
 * **has_more=false 时 last_sequence 必须等于本空间真实 MAX(server_sequence)**——
 * 若小于真实最大值，锚点会跳过未拉取的 seq，那些消息永远不再下发（永久丢消息）。
 *
 * 现实现取"本页最后一条的 seq"：在同步单写者（better-sqlite3 同一请求内无交错）
 * 与完整翻页（has_more 由页外探测行决定、探测行下一页必重拉）下与真实最大值恒等。
 * 本文件钉死该等价——将来改动查询/翻页结构若破坏等价，这里先红。
 *
 * 运行：npm test（tsx test/sync_anchor.test.ts）
 */
import assert from 'node:assert/strict'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'

import { hashSessionToken } from '../src/auth.js'
import { getDb, openDb } from '../src/db.js'
import { recallMessage, syncMessages } from '../src/messages.js'

/** 单空间单通道 a1；种入 [count] 条消息，seq 1..count。 */
function seed (count: number): void {
  const db = getDb()
  const now = Date.now()
  db.prepare(
    `INSERT INTO spaces (space_id, space_address, space_public_key, created_at, updated_at)
     VALUES ('space-a', 'addr-a', 'pk-a', ?, ?)`,
  ).run(now, now)
  db.prepare(
    `INSERT INTO entrances (entrance_id, member_id, public_key, status, last_seen, created_at)
     VALUES ('a1', 'p1', 'pk', 'active', ?, ?)`,
  ).run(now, now)
  db.prepare(
    `INSERT INTO space_members (space_id, member_id, slot, status, joined_at)
     VALUES ('space-a', 'p1', 0, 'active', ?)`,
  ).run(now)
  db.prepare(
    `INSERT INTO sessions (session_token, entrance_id, space_id, expires_at, created_at)
     VALUES (?, 'a1', 'space-a', ?, ?)`,
  ).run(hashSessionToken('tok-a1'), now + 3_600_000, now)

  const ins = db.prepare(
    `INSERT INTO messages (message_id, space_id, sender_entrance_id, sender_member_id, type, key_version, nonce, ciphertext, server_sequence, created_at)
     VALUES (?, 'space-a', 'a1', 'p1', 'text', 1, 'bm9uY2U=', 'Y2lwaGVy', ?, ?)`,
  )
  for (let i = 1; i <= count; i++) ins.run(`m-${i}`, i, now + i)
}

/** 本空间真实最大 seq（锚点不变式的参照值）。 */
function trueMax (): number {
  return (getDb()
    .prepare(`SELECT COALESCE(MAX(server_sequence), 0) AS m FROM messages WHERE space_id = 'space-a'`)
    .get() as { m: number }).m
}

function withDb (fn: () => void): void {
  const dir = mkdtempSync(join(tmpdir(), 'einz-sync-anchor-'))
  try {
    openDb(join(dir, 'sync-anchor.db'))
    fn()
  } finally {
    rmSync(dir, { recursive: true, force: true })
  }
}

test('单页拉全：last_sequence = 真实最大 seq', () => {
  withDb(() => {
    seed(5)
    const r = syncMessages('tok-a1', 0, 100, 0)
    assert.equal(r.messages.length, 5)
    assert.equal(r.has_more, false)
    assert.equal(r.last_sequence, 5)
    assert.equal(r.last_sequence, trueMax(), 'has_more=false → last_sequence 必须等于真实最大 seq')
  })
})

test('多页翻页收敛：无漏无重，逐页推进的锚点最终到达真实最大 seq', () => {
  withDb(() => {
    seed(250)
    const seen: number[] = []
    let after = 0 // 请求游标（after 参数）
    let anchor = 0 // 客户端锚点：忠实模拟 message_repository.sync()——非空页即推进（含末页），再判 has_more
    let rounds = 0
    for (;;) {
      const r = syncMessages('tok-a1', after, 100, 0)
      seen.push(...r.messages.map(m => m.server_sequence))
      rounds++
      assert.ok(rounds < 10, '翻页必须收敛（防死循环）')
      if (r.messages.length > 0) {
        after = r.last_sequence // 游标翻页
        anchor = r.last_sequence // 锚点推进（客户端 _advanceAnchor(lastSequence)）
      }
      if (!r.has_more) break
    }
    assert.equal(seen.length, 250, '250 条全部拉到，无漏')
    assert.equal(new Set(seen).size, 250, '无重复（探测行下一页重拉不产生重复）')
    assert.equal(anchor, trueMax(), '客户端逐页推进锚点后恰等于真实最大 seq')
  })
})

test('撤回删除尾部消息：last_sequence 跟随删除后的真实最大 seq（锚点不跳过现存消息）', () => {
  withDb(() => {
    seed(5)
    recallMessage('tok-a1', 'm-5') // 删 seq 5（无 receipts 水位 → 可撤）
    const r = syncMessages('tok-a1', 0, 100, 0)
    assert.deepEqual(r.messages.map(m => m.server_sequence), [1, 2, 3, 4])
    assert.equal(r.has_more, false)
    assert.equal(r.last_sequence, 4)
    assert.equal(r.last_sequence, trueMax(), '尾部被删后真实最大 seq = 4')
    assert.equal(r.recalls.length, 1, '撤回标记随 sync 下发（客户端据此墓碑，不靠 seq）')
  })
})

test('撤回删除中间消息：小页多轮翻页仍完整有序拉全现存消息', () => {
  withDb(() => {
    seed(5)
    recallMessage('tok-a1', 'm-3') // 删中间 seq 3 → 现存 1,2,4,5 有洞
    const seen: number[] = []
    let after = 0
    for (;;) {
      const r = syncMessages('tok-a1', after, 2, 0) // 小页强制多轮 + 页外探测行
      seen.push(...r.messages.map(m => m.server_sequence))
      if (!r.has_more) {
        assert.equal(r.last_sequence, trueMax())
        break
      }
      after = r.last_sequence
    }
    assert.deepEqual(seen, [1, 2, 4, 5], '中间洞不影响：现存消息按序完整拉全')
  })
})

test('recalls 携带撤回发起者 member_id（2026-12-07：客户端据它决定是否补建占位行）', () => {
  withDb(() => {
    seed(3)
    recallMessage('tok-a1', 'm-2')
    const r = syncMessages('tok-a1', 0, 100, 0)
    assert.equal(r.recalls.length, 1)
    assert.equal(r.recalls[0].member_id, 'p1', '撤回发起者 member_id 随标记下发')
  })
})
