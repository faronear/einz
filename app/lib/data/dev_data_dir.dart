import 'dart:io';

import 'package:flutter/foundation.dart';

/// dev 运行的数据目录隔离：`--dart-define=einzDevDataDir=<子目录名>`。
///
/// 测试版（Debug/Profile）现在有独立 bundle id / applicationId `cc.tic.einz.dev`，
/// 与正式版 `cc.tic.einz` 是两个 app、两个沙盒容器（各自 Keychain 与 TCC 权限，
/// 可并排安装）。但**仍保留**这层 dart-define 隔离：把这次运行用到的目录挪到基础目录下的
/// `dev/` 子目录里。用到的三处（DB 在 Documents、附件在 Application Support、
/// 媒体缓存在 Caches）都经 [applyDevDataDir]；密钥那半边由 SecureStore 的
/// `einzSecurePrefix` 负责（见 `secure_store.dart`）。
///
/// 2026-09-22 曾因 `No profiles for 'cc.tic.einz.dev' were found` 放弃换 id；
/// 2026-12-03 老板注册 App ID 后，用 `xcodebuild -allowProvisioningUpdates`
/// 自动生成 profile 解决（见 `aimemo/worklog/` 当日条目）。
///
/// 用法见 `package.json` 的 `app-mac-run` / `app-apk-run`。
///
/// ⚠ 发布脚本与 CI 绝不传这两个 define（同 `docs/SERVER_SETTINGS.md` §6 的红线）。
/// 另外这里的开关**只在非 release 构建里生效**（[devDataDirIsolated] 内含
/// `!kReleaseMode`），所以万一真被烘进发布包，也只是被忽略，不会让正式版"看起来没数据"。
const String kDevDataDir = String.fromEnvironment('einzDevDataDir');

/// 本次运行是否启用 dev 数据目录隔离。
bool get devDataDirIsolated => !kReleaseMode && kDevDataDir.isNotEmpty;

/// 在 [base] 目录下追加 dev 子目录并确保存在。
///
/// 只在 [devDataDirIsolated] 为真时调用（DB 那处是这个用法：`databaseDirectory` 传
/// null 等于"用 drift 默认"，所以生产路径连一次函数调用都不多）。
Future<Directory> devSubDir(Future<Directory> Function() base) async {
  final dir = await base();
  final sub = Directory('${dir.path}${Platform.pathSeparator}$kDevDataDir');
  await sub.create(recursive: true); // create 幂等，已存在时 no-op
  return sub;
}

/// 统一入口：启用隔离 → dev 子目录；否则原样返回基础目录（**生产行为不变**）。
Future<Directory> applyDevDataDir(Future<Directory> Function() base) =>
    devDataDirIsolated ? devSubDir(base) : base();
