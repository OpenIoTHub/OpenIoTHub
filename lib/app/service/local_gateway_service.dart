import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:openiothub_mobile_service/openiothub_mobile_service.dart'
    as openiothub_mobile_service;
import 'package:path_provider/path_provider.dart';

// 本机网关（「本机作为网关」）的启动入口，也是全应用唯一加载 Go 动态库的地方。
//
// 现状：访问端服务已经改由纯 Dart 的 openiothub_service 在进程内提供
// （见 lib/network/openiothub/openiothub_service_holder.dart），Go 动态库只为它内嵌的
// gateway-go 保留：gRPC `GatewayLoginManager` 监听 [Config.gatewayGrpcPort]（55443），
// 并以 `_openiothub-gateway._tcp` 在局域网通告自己。应用经
// lib/network/gateway/gateway_login_manager.dart 让它登录服务器。
//
// Go 库只导出一个无参的 `Run()`，无法只启动网关：它同时还会拉起自己的访问端服务并监听 2080
// （HTTP + gRPC）。应用已不再使用那个端口，Dart 服务的 WebSocket API 为此改用
// [Config.webRestfulPort]（2081）。
//
// 替换点：Dart 版内嵌网关就绪后，把 [startLocalGatewayService] 的实现换成启动 Dart 网关，
// 删除 [openIoTHubMobileServiceIsolateEntry] 与 pubspec 里的 openiothub_mobile_service 依赖即可；
// [Config.webRestfulPort] 也可以改回 2080。

/// 同一 Android 进程内若因前台服务等未退出而再次执行 `main`，不得重复 [Isolate.spawn] 调用原生
/// [openiothub_mobile_service.run]，否则 Go 层易崩溃，表现为再次点开图标闪退。
@pragma('vm:entry-point')
void openIoTHubMobileServiceIsolateEntry(Object? message) {
  RandomAccessFile? raf;
  if (message is String && message.isNotEmpty) {
    try {
      final file = File(message);
      file.parent.createSync(recursive: true);
      raf = file.openSync(mode: FileMode.write);
      raf.lockSync(FileLock.exclusive);
      debugPrint(
        '[OpenIoTHub][mobile_isolate] acquired lock, starting native Run()',
      );
    } catch (e) {
      debugPrint(
        '[OpenIoTHub][mobile_isolate] lock held by existing isolate, skip Run(): $e',
      );
      try {
        raf?.closeSync();
      } catch (_) {}
      return;
    }
  }
  openiothub_mobile_service.run();
}

/// 启动本机网关。目前是在后台 Isolate 里运行 Go 动态库（`Run()` 不会返回）。
Future<void> startLocalGatewayService() async {
  try {
    if (Platform.isAndroid) {
      final dir = await getTemporaryDirectory();
      final lockPath = '${dir.path}/openiothub_mobile_service.lock';
      await Isolate.spawn(openIoTHubMobileServiceIsolateEntry, lockPath);
    } else {
      await Isolate.spawn(openIoTHubMobileServiceIsolateEntry, null);
    }
  } catch (e, st) {
    debugPrint('startLocalGatewayService: $e\n$st');
  }
}
