import 'dart:async';

import 'package:openiothub/core/config/config.dart';
import 'package:openiothub/network/gateway/gateway_channel.dart';
import 'package:openiothub/network/logging/network_log.dart';
import 'package:openiothub/network/openiothub/openiothub_service_holder.dart';
import 'package:openiothub_grpc_api/google/protobuf/empty.pb.dart';
import 'package:openiothub_grpc_api/proto/gateway/gateway.pbgrpc.dart';

class GatewayLoginManager {
  /// 本机网关走进程内 API。局域网里发现的其他网关仍走 gRPC。
  static bool _isLocal(String ip, int port) =>
      (ip == '127.0.0.1' || ip == 'localhost') &&
      port == Config.gatewayGrpcPort;

  static Future<LoginResponse> checkGatewayLoginStatus(
    String gatewayIp,
    int gatewayPort,
  ) async {
    if (_isLocal(gatewayIp, gatewayPort)) {
      final loginResponse = await openIoTHubService.gatewayLoginManager
          .checkGatewayLoginStatus(Empty());
      netLog(
        'GatewayLoginManager',
        'checkGatewayLoginStatus(local): $loginResponse',
      );
      return loginResponse;
    }
    final channel = await Channel.getGatewayChannel(gatewayIp, gatewayPort);
    try {
      final stub = GatewayLoginManagerClient(channel);
      final loginResponse = await stub.checkGatewayLoginStatus(Empty());
      netLog('GatewayLoginManager', 'checkGatewayLoginStatus: $loginResponse');
      return loginResponse;
    } finally {
      // 不等连接排空：对端不发 GOAWAY 时 shutdown 会一直挂着
      unawaited(channel.shutdown().then<void>((_) {}, onError: (Object _) {}));
    }
  }

  static Future<LoginResponse> loginServerByToken(
    String tokenValue,
    String gatewayIp,
    int gatewayPort,
  ) async {
    if (_isLocal(gatewayIp, gatewayPort)) {
      final loginResponse = await openIoTHubService.gatewayLoginManager
          .loginServerByToken(Token(value: tokenValue));
      netLog(
        'GatewayLoginManager',
        'loginServerByToken(local): $loginResponse',
      );
      return loginResponse;
    }
    final channel = await Channel.getGatewayChannel(gatewayIp, gatewayPort);
    try {
      final stub = GatewayLoginManagerClient(channel);
      final loginResponse = await stub.loginServerByToken(
        Token(value: tokenValue),
      );
      netLog('GatewayLoginManager', 'loginServerByToken: $loginResponse');
      return loginResponse;
    } finally {
      unawaited(channel.shutdown().then<void>((_) {}, onError: (Object _) {}));
    }
  }
}
