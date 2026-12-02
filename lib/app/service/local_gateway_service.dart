import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:openiothub/core/config/config.dart';
import 'package:openiothub/network/openiothub/openiothub_service_holder.dart';

/// 启动本机网关（「本机作为网关」）。
///
/// 在进程内启动纯 Dart 网关：gRPC [Config.gatewayGrpcPort]（默认 55443）让局域网里的
/// 其他 App 发现并管理本机，HTTP [Config.gatewayHttpPort]（默认 34323）是扫码页。
/// 库模式不读配置、不自动登录；凭据仍由 App 用 SharedPreferences 里的 JWT，
/// 经 GatewayLoginManager.loginServerByToken 注入。
///
/// gRPC 端口被占用时退回进程内 API（局域网发现不了本机），HTTP 端口能绑上就仍然监听。
/// 重复调用是安全的。[stopLocalGatewayService] 与 [OpenIoTHubServiceHolder.close]
/// 都会回收网关。
Future<void> startLocalGatewayService({int? grpcPort, int? httpPort}) async {
  final grpc = grpcPort ?? Config.gatewayGrpcPort;
  final http = httpPort ?? Config.gatewayHttpPort;
  try {
    await openIoTHubService.startGateway(grpcPort: grpc, httpPort: http);
  } on SocketException catch (e) {
    debugPrint('startLocalGatewayService: $grpc/$http unavailable: $e');
    if (openIoTHubService.gateway.grpcPort == 0) {
      try {
        await openIoTHubService.startGateway(httpPort: http);
      } on SocketException catch (e2) {
        debugPrint('startLocalGatewayService: http $http unavailable: $e2');
        try {
          await openIoTHubService.startGateway();
        } catch (e3, st) {
          debugPrint('startLocalGatewayService: $e3\n$st');
        }
      } catch (e2, st) {
        debugPrint('startLocalGatewayService: $e2\n$st');
      }
    }
  } catch (e, st) {
    debugPrint('startLocalGatewayService: $e\n$st');
  }
}

/// 停止本机网关。之后可以再次 [startLocalGatewayService]。
Future<void> stopLocalGatewayService() => openIoTHubService.stopGateway();
