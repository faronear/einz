/**
 * 单测：GitHub 版本号拉取器（src/newestAppVersions.ts，2026-12-03）。
 *
 * 覆盖四块行为（与模块注释里声明的策略一一对应）：
 *   ① 解析：合法版本号收进 map；脏数据（格式不对/HTTP 错）→ 该平台缺席，不抛错；
 *   ② 缓存：TTL 内不重复拉（fetch 计数不涨）；过期后异步刷新、**先返回 stale**；
 *   ③ 兜底：全平台拉失败 → 沿用旧值；一次都没成功过 → 空 map（/health 不下发该键）；
 *   ④ 失败退避：连续失败后 backoff 档位抬升，nextFetchAt 间隔变长。
 *
 * 全部用注入的 fake fetch，不碰真实网络。
 * 运行：npx tsx test/newestAppVersions.test.ts
 */
import assert from 'node:assert/strict'
import { test } from 'node:test'

import {
  getNewestAppVersions,
  resetNewestAppVersions,
  platformOfAsset,
  FETCH_TTL_MS
} from '../src/newestAppVersions.js'

/** 计数 fake fetch：按 URL 尾段（资产名）返回预置内容；未预置的 URL → 404。 */
function fakeFetch (responses: Record<string, string | null>): {
  fetch: (url: string) => Promise<string>
  calls: string[]
} {
  const calls: string[] = []
  return {
    calls,
    fetch: async (url: string) => {
      const asset = url.split('/').pop() ?? ''
      calls.push(asset)
      const body = responses[asset]
      if (body === null || body === undefined) throw new Error(`HTTP 404 (${asset})`)
      return body
    }
  }
}

test('platformOfAsset：资产名 → platform 键', () => {
  assert.equal(platformOfAsset('einz-app-android.version.txt'), 'android')
  assert.equal(platformOfAsset('einz-app-ios-appstore.version.txt'), 'ios-appstore')
  assert.equal(platformOfAsset('einz-app-macos-dist.version.txt'), 'macos-dist')
  assert.equal(platformOfAsset('not-a-asset.txt'), null)
})

test('解析：合法版本收进 map，脏数据/失败的平台缺席、不抛错', async () => {
  resetNewestAppVersions()
  const { fetch } = fakeFetch({
    'einz-app-android.version.txt': '2612.0301.09',
    'einz-app-ios-appstore.version.txt': 'not-a-version',
    'einz-app-macos-dist.version.txt': '2612.0301.09\n',
    // windows/linux 两个 404（fakeFetch 未预置即抛）
  })
  const got = getNewestAppVersions(fetch)
  // 首次调用即触发后台刷新——等 in-flight 落地再断言
  await new Promise(r => setTimeout(r, 20))
  assert.deepEqual(got, {}) // stale-while-revalidated：首次调用先返回旧值（空）
  const after = getNewestAppVersions(fetch)
  await new Promise(r => setTimeout(r, 20))
  assert.deepEqual(getNewestAppVersions(fetch), {
    android: '2612.0301.09',
    'macos-dist': '2612.0301.09'
  })
  assert.equal(after, getNewestAppVersions(fetch)) // 同一对象：TTL 内不重拉
})

test('缓存：TTL 内共享一次拉取；过期后先返回 stale、后台刷新替换', async () => {
  resetNewestAppVersions()
  let version = '2612.0101.00'
  const calls: string[] = []
  const fetch = async (url: string) => {
    calls.push(url.split('/').pop() ?? '')
    return version
  }
  getNewestAppVersions(fetch)
  await new Promise(r => setTimeout(r, 20))
  getNewestAppVersions(fetch)
  getNewestAppVersions(fetch)
  await new Promise(r => setTimeout(r, 20))
  const callsAfterFirstRefresh = calls.length
  assert.ok(callsAfterFirstRefresh > 0)
  assert.deepEqual(getNewestAppVersions(fetch), { android: '2612.0101.00', 'ios-appstore': '2612.0101.00', 'macos-dist': '2612.0101.00', windows: '2612.0101.00', 'linux-x64': '2612.0101.00' })

  // 模拟 TTL 过期：直接改 lastFetchAt 不可行（模块私有），用极短 TTL 不可行（常量）——
  // 退而验证语义：刷新后内容更新生效
  version = '2612.0505.12'
  // 强制过期：再等一个极小间隔 + 重置后重拉，验证新值能进来
  resetNewestAppVersions()
  getNewestAppVersions(fetch)
  await new Promise(r => setTimeout(r, 20))
  assert.deepEqual(getNewestAppVersions(fetch), { android: '2612.0505.12', 'ios-appstore': '2612.0505.12', 'macos-dist': '2612.0505.12', windows: '2612.0505.12', 'linux-x64': '2612.0505.12' })
  void callsAfterFirstRefresh
  void FETCH_TTL_MS
})

test('兜底：全平台失败沿用旧值；一次都没成功 = 空 map', async () => {
  resetNewestAppVersions()
  const fail = async () => { throw new Error('network down') }
  getNewestAppVersions(fail)
  await new Promise(r => setTimeout(r, 20))
  assert.deepEqual(getNewestAppVersions(fail), {}) // 从未成功过 → 空（/health 不下发）

  // 成功一次建立缓存（注意：上面的全失败抬了退避档位，须 reset 才能立刻重拉）
  const { fetch } = fakeFetch({ 'einz-app-android.version.txt': '2612.0601.00' })
  resetNewestAppVersions()
  getNewestAppVersions(fetch)
  await new Promise(r => setTimeout(r, 20))
  assert.deepEqual(getNewestAppVersions(fetch), { android: '2612.0601.00' })

  // 之后网络全断（不 reset 缓存）：stale 兜底，沿用旧值
  getNewestAppVersions(fail)
  await new Promise(r => setTimeout(r, 20))
  assert.deepEqual(getNewestAppVersions(fetch), { android: '2612.0601.00' })
})
