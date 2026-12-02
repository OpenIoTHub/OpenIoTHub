import 'package:openiothub/network/iot_manager/gateway_manager.dart';
import 'package:openiothub/network/openiothub/openiothub_service_holder.dart';
import 'package:openiothub_grpc_api/google/protobuf/empty.pb.dart';
import 'package:openiothub_grpc_api/google/protobuf/wrappers.pb.dart';
import 'package:openiothub_grpc_api/proto/manager/gatewayManager.pb.dart';
import 'package:openiothub_grpc_api/proto/mobile/mobile.pb.dart';
import 'package:openiothub/network/logging/network_log.dart';

/// 会话（网关）管理：进程内直接调用 [openIoTHubService] 的 `sessionManager`，
/// 方法与原 gRPC `SessionManager` 一一对应，出错仍抛 `GrpcError`。
class SessionApi {
  static Future createOneSession(SessionConfig config) async {
    final response =
        await openIoTHubService.sessionManager.createOneSession(config);
    netLog('SessionApi', 'createOneSession: $response');
    //  从服务器创建配置再同步，所以这里不需要保存到服务器
  }

  static Future deleteOneSession(SessionConfig config) async {
    await openIoTHubService.sessionManager.deleteOneSession(config);
    //同步删除服务器上的配置
    GatewayInfo gatewayInfo = GatewayInfo();
    gatewayInfo.gatewayUuid = config.runId;
    await GatewayManager.delGateway(gatewayInfo);
  }

  static Future<SessionList> getAllSession() async {
    final response =
        await openIoTHubService.sessionManager.getAllSession(Empty());
    netLog('SessionApi', 'getAllSession: ${response.sessionConfigs}');
    return response;
  }

  static Future<SessionConfig> getOneSession(String runId) async {
    SessionConfig sessionConfig = SessionConfig();
    sessionConfig.runId = runId;
    final newSessionConfig =
        await openIoTHubService.sessionManager.getOneSession(sessionConfig);
    return newSessionConfig;
  }

  // rpc updateSessionNameDescription (SessionConfig) returns (SessionConfig) {}
  static Future<void> updateSessionNameDescription(
      SessionConfig sessionConfig) async {
    await openIoTHubService.sessionManager
        .updateSessionNameDescription(sessionConfig);
    return;
  }

  // rpc getOneSocks5PortByRunId (google.protobuf.StringValue) returns (google.protobuf.Int64Value) {}
  static Future<int> getOneSocks5PortByRunId(String runId) async {
    final port = await openIoTHubService.sessionManager
        .getOneSOCKS5PortByRunId(StringValue(value: runId));
    return port.value.toInt();
  }
  // rpc getOneHttpProxyPortByRunId (google.protobuf.StringValue) returns (google.protobuf.Int64Value) {}
  static Future<int> getOneHttpProxyPortByRunId(String runId) async {
    final port = await openIoTHubService.sessionManager
        .getOneHttpProxyPortByRunId(StringValue(value: runId));
    return port.value.toInt();
  }

  static Future<PortList> getAllTCP(SessionConfig sessionConfig) async {
    final response =
        await openIoTHubService.sessionManager.getAllTCP(sessionConfig);
    netLog('SessionApi', 'getAllTCP: ${response.portConfigs}');
    return response;
  }

  static Future<Empty> refreshmDNSServices(SessionConfig sessionConfig) async {
    final response = await openIoTHubService.sessionManager
        .refreshmDNSProxyList(sessionConfig);
    netLog('SessionApi', 'refreshmDNSServices: $response');
    return response;
  }

  static Future<Empty> createTcpProxyList(PortList portList) async {
    final response =
        await openIoTHubService.sessionManager.createTcpProxyList(portList);
    netLog('SessionApi', 'createTcpProxyList: $response');
    return response;
  }

  // 通知这个网关删除配置文件中的token
  // rpc DeletRemoteGatewayConfig (SessionConfig) returns (OpenIoTHubOperationResponse) {}
  static Future<OpenIoTHubOperationResponse> deleteRemoteGatewayConfig(
      SessionConfig sessionConfig) async {
    OpenIoTHubOperationResponse response = await openIoTHubService
        .sessionManager
        .deleteRemoteGatewayConfig(sessionConfig);
    netLog('SessionApi',
        'deleteRemoteGatewayConfig runId=${sessionConfig.runId} response=$response');
    return response;
  }
}
