# 应用标识登记（bundle id / package id）

各平台、发行版与测试版的唯一标识集中登记处。

> 与 dawnWallet 不同：einz 已有正式版发布，Keychain 前缀仍用硬编码
> `securePrefix` define（见 `secure_store.dart`），**不是**由 bundle id 派生。
> 本文件只登记 bundle id / package id 本身，不混写前缀规则。

## 正式版（发行）

| 平台 | bundle id / applicationId | 配置位置 |
|---|---|---|
| iOS | `cc.tic.einz` | `app/ios/Runner.xcodeproj/project.pbxproj` Release (97C14707) |
| macOS | `cc.tic.einz` | `app/macos/Runner/Configs/AppInfo.xcconfig` (`PRODUCT_BUNDLE_IDENTIFIER`) |
| Android | `cc.tic.einz` | `app/android/app/build.gradle.kts` `defaultConfig.applicationId`（namespace 同值） |

## 测试版（Debug / Profile）

| 平台 | bundle id / applicationId | 配置位置 |
|---|---|---|
| iOS | `cc.tic.einz.dev` | `app/ios/Runner.xcodeproj/project.pbxproj` Debug (97C14706) + Profile (249021D4) |
| macOS | `cc.tic.einz.dev` | `app/macos/Runner.xcodeproj/project.pbxproj` Debug (33CC10FC) + Profile (338D0CEA) |
| Android | `cc.tic.einz.dev` | `app/android/app/build.gradle.kts` `buildTypes.debug.applicationIdSuffix = ".dev"` |

测试版与正式版是两个 app、两个沙盒容器（各自 Keychain 与 TCC 权限，可并排安装）。

## 测试 target（非 app 产物）

| 平台 | bundle id | 说明 |
|---|---|---|
| iOS RunnerTests | `cc.tic.einz.RunnerTests` | Debug/Release/Profile 三个配置同值 |
| macOS RunnerTests | `cc.tic.einz.RunnerTests` | Debug/Release/Profile 三个配置同值 |

## 相关约定（当前仍生效）

- **Keychain 前缀**：`securePrefix` dart-define，debug 值 `einz.secure.dev.`、默认 `einz.secure.`（正式版路径），见 `secure_store.dart` 与 `package.json`。
- **dev 数据目录**：`devDataDir=dev` define（2026-12-09 由 `einzDevDataDir` 改名）让 SQLite/附件/缓存落进沙盒基础目录下的 `dev/` 子目录，见 `app/lib/data/dev_data_dir.dart`。
- **Android 模拟器**：`android_emu`（2026-12-09 由 `einz_emu` 改名，与 dawnWallet 共用同一 AVD），见 `package.json` 的 `app-apk-boot*`。
- **签名/团队**：`DEVELOPMENT_TEAM = CQ6733CTMV`；iOS Release 用 `Faronear Dist Adhoc` profile；macOS 公证 profile `einz-notary`（外部凭证名）。

## 变更记录

- 2026-12-03：测试版换用独立 bundle id `cc.tic.einz.dev`（注册 App ID + `-allowProvisioningUpdates` 自动生成 profile），Android 加 `.dev` 后缀；Keychain 前缀与 dev 目录 define 原样保留作第二层隔离（`wl20261203T060744.933182Z.json`）。
- 2026-12-09：`einzDevDataDir` → `devDataDir`（仅键名，值仍 `dev`，正式版不受影响）；AVD `einz_emu` → `android_emu` 与 dawnWallet 共享（`wl20261209T064007.201440Z.json`）。
