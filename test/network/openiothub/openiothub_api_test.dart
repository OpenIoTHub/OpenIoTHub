import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grpc/grpc.dart' show GrpcError, StatusCode;
import 'package:openiothub/core/config/config.dart';
import 'package:openiothub/core/storage/shared_preferences_keys.dart';
import 'package:openiothub/network/openiothub/common_device_api.dart';
import 'package:openiothub/network/openiothub/openiothub_service_holder.dart';
import 'package:openiothub/network/openiothub/session_api.dart';
import 'package:openiothub/network/openiothub/utils.dart';
import 'package:openiothub_grpc_api/proto/mobile/mobile.pb.dart';
import 'package:openiothub_service/openiothub_service.dart' show MdnsResult;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_gateway.dart';

/// 访问端服务自己报的错：与原先经 gRPC 调用 Go 服务时一样，是 code = UNKNOWN 的 [GrpcError]。
final serviceError = isA<GrpcError>().having(
  (e) => e.code,
  'code',
  StatusCode.unknown,
);

/// 云端管理后端连不上（测试里它指向本机一个没有监听的端口）。
/// 封装层先改本地、再同步云端，所以抛这个错时本地那一步已经生效。
final cloudUnreachable = isA<GrpcError>().having(
  (e) => e.code,
  'code',
  StatusCode.unavailable,
);

/// 连到本地端口，发一段数据并读回同样长度的回显。
Future<String> _echoThrough(int localPort, String text) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, localPort);
  try {
    final payload = utf8.encode(text);
    socket.add(payload);
    await socket.flush();
    final received = <int>[];
    await for (final chunk in socket.timeout(const Duration(seconds: 5))) {
      received.addAll(chunk);
      if (received.length >= payload.length) break;
    }
    return utf8.decode(received);
  } finally {
    socket.destroy();
  }
}

void main() {
  late FakeGateway gateway;
  late EchoServer echo;
  late String savedManagerHost;
  late int savedManagerPort;
  late int savedWebPort;

  /// 管理后端格式的配置（`UserManager.getAllConfig` 的返回值）：一个网关、一台主机、一个 TCP 端口。
  String cloudConfig() => jsonEncode({
    'MyGateways': [
      {
        'Uuid': gateway.runId,
        'Name': '家里',
        'Description': '测试网关',
        'OpenIoTHubJwt': gateway.token,
      },
    ],
    'SharedGateways': <Object>[],
    'Hosts': [
      {
        'Uuid': 'host-1',
        'Name': 'NAS',
        'Description': '',
        'HostAddr': '127.0.0.1',
        'HostMac': '',
        'Gateway': {'Uuid': gateway.runId},
        'Ports': [
          {
            'Uuid': 'port-1',
            'Name': 'web',
            'Description': '',
            'Port': echo.port,
            'LocalPort': 0,
            'BindAllAddr': false,
            'Domain': '',
            'NetworkProtocol': {'Name': 'tcp'},
            'ApplicationProtocol': {'Name': 'http'},
          },
        ],
      },
    ],
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // 云端同步一律指向本机一个没有监听的端口：测试不访问线上后端，同步步骤会立即失败
    savedManagerHost = Config.iotManagerGrpcIp;
    savedManagerPort = Config.iotManagerGrpcPort;
    savedWebPort = Config.webRestfulPort;
    Config.iotManagerGrpcIp = '127.0.0.1';
    Config.iotManagerGrpcPort = await unusedPort();
    gateway = await FakeGateway.start();
    echo = await EchoServer.start();
  });

  tearDown(() async {
    await OpenIoTHubServiceHolder.close();
    await gateway.close();
    await echo.close();
    Config.iotManagerGrpcIp = savedManagerHost;
    Config.iotManagerGrpcPort = savedManagerPort;
    Config.webRestfulPort = savedWebPort;
  });

  Future<void> waitOnline() => waitUntil(
    () async => (await SessionApi.getOneSession(gateway.runId)).statusToClient,
    reason: 'session online',
  );

  group('SessionApi', () {
    test('创建会话后登录网关，状态变为在线', () async {
      await SessionApi.createOneSession(
        SessionConfig(token: gateway.token, name: '家里', description: 'd'),
      );
      await waitOnline();

      final all = await SessionApi.getAllSession();
      expect(all.sessionConfigs, hasLength(1));
      final session = all.sessionConfigs.single;
      expect(session.runId, gateway.runId);
      expect(session.name, '家里');
      expect(session.description, 'd');
      expect(session.token, gateway.token);
      expect(session.statusToClient, isTrue);
      expect(gateway.loginCount, 1);
    });

    test('未注册的会话与无效令牌抛 GrpcError', () async {
      await expectLater(
        SessionApi.getOneSession('no-such-run-id'),
        throwsA(serviceError),
      );
      await expectLater(
        SessionApi.createOneSession(SessionConfig(token: 'not-a-jwt')),
        throwsA(serviceError),
      );
      expect((await SessionApi.getAllSession()).sessionConfigs, isEmpty);
    });

    test('修改名称描述、取代理端口、通知网关删除令牌', () async {
      await SessionApi.createOneSession(SessionConfig(token: gateway.token));
      await waitOnline();

      await SessionApi.updateSessionNameDescription(
        SessionConfig(runId: gateway.runId, name: '新名字', description: '新描述'),
      );
      final session = await SessionApi.getOneSession(gateway.runId);
      expect(session.name, '新名字');
      expect(session.description, '新描述');

      expect(
        await SessionApi.getOneSocks5PortByRunId(gateway.runId),
        greaterThan(0),
      );
      expect(
        await SessionApi.getOneHttpProxyPortByRunId(gateway.runId),
        greaterThan(0),
      );

      final response = await SessionApi.deleteRemoteGatewayConfig(session);
      expect(response.code, 0);
      expect(gateway.deleteJwtRequests, 1);
    });

    test('刷新 mDNS 后，网关局域网里的服务被映射到本地端口', () async {
      gateway.mdns = (service) {
        if (service == '_services._dns-sd._udp') {
          return [MdnsResult(instance: '_http._tcp.local')];
        }
        if (service == '_http._tcp') {
          return [
            MdnsResult(
              instance: 'nas',
              service: '_http._tcp',
              domain: 'local',
              hostName: 'nas.local.',
              port: echo.port,
              text: ['name=NAS', 'id=nas-1'],
              addrIPv4: ['127.0.0.1'],
            ),
          ];
        }
        return <MdnsResult>[];
      };
      await SessionApi.createOneSession(SessionConfig(token: gateway.token));
      await waitOnline();
      final session = SessionConfig(runId: gateway.runId);

      await SessionApi.refreshmDNSServices(session);
      final list = await SessionApi.getAllTCP(session);

      expect(list.portConfigs, hasLength(1));
      final port = list.portConfigs.single;
      expect(port.remotePort, echo.port);
      expect(port.localProt, greaterThan(0));
      expect(port.device.runId, gateway.runId);
      // 智能页靠这些字段识别设备
      expect(port.mDNSInfo.info['service'], '_http._tcp');
      expect(port.mDNSInfo.info['name'], 'NAS');
      expect(port.mDNSInfo.info['id'], 'nas-1');
      expect(await _echoThrough(port.localProt, 'mdns'), 'mdns');
    });

    test('createTcpProxyList 在会话上批量建立映射', () async {
      await SessionApi.createOneSession(SessionConfig(token: gateway.token));
      await waitOnline();
      final session = SessionConfig(runId: gateway.runId);

      await SessionApi.createTcpProxyList(
        PortList(
          portConfigs: [
            PortConfig(
              device: Device(runId: gateway.runId, addr: '127.0.0.1'),
              name: 'app',
              remotePort: echo.port,
              networkProtocol: 'tcp',
            ),
          ],
        ),
      );
      // 映射在后台建立
      await waitUntil(
        () async =>
            (await SessionApi.getAllTCP(session)).portConfigs.isNotEmpty,
        reason: 'tcp proxy list',
      );
      final port = (await SessionApi.getAllTCP(session)).portConfigs.single;
      expect(await _echoThrough(port.localProt, 'batch'), 'batch');
    });

    test('删除会话：本地立即删除，云端同步失败时抛 GrpcError', () async {
      await SessionApi.createOneSession(SessionConfig(token: gateway.token));
      await waitOnline();

      await expectLater(
        SessionApi.deleteOneSession(SessionConfig(runId: gateway.runId)),
        throwsA(cloudUnreachable),
      );
      expect((await SessionApi.getAllSession()).sessionConfigs, isEmpty);
    });
  });

  group('CommonDeviceApi', () {
    Future<Device> addSessionAndDevice() async {
      await SessionApi.createOneSession(SessionConfig(token: gateway.token));
      await waitOnline();
      final device = Device(
        uuid: 'host-1',
        runId: gateway.runId,
        addr: '127.0.0.1',
        name: 'NAS',
      );
      // 本地先生效；随后的云端同步在测试里必然失败
      await expectLater(
        CommonDeviceApi.createOneDevice(device),
        throwsA(cloudUnreachable),
      );
      return device;
    }

    test('添加主机与 TCP 端口映射，映射出的本地端口可通', () async {
      final device = await addSessionAndDevice();
      final devices = await CommonDeviceApi.getAllDevice();
      expect(devices.devices.map((d) => d.uuid), ['host-1']);

      final config = PortConfig(
        device: device,
        name: 'web',
        remotePort: echo.port,
        localProt: 0,
        networkProtocol: 'tcp',
        applicationProtocol: 'http',
      );
      await expectLater(
        CommonDeviceApi.createOneTCP(config),
        throwsA(cloudUnreachable),
      );
      // 封装层分配了 uuid
      expect(config.uuid, isNotEmpty);

      final list = await CommonDeviceApi.getAllTCP(device);
      expect(list.portConfigs, hasLength(1));
      final created = list.portConfigs.single;
      expect(created.uuid, config.uuid);
      expect(created.remotePort, echo.port);
      expect(created.localProt, greaterThan(0));
      expect(created.networkProtocol, 'tcp');
      expect(created.applicationProtocol, 'http');

      expect(await _echoThrough(created.localProt, 'hello'), 'hello');
      expect(gateway.tcpTargets, contains('127.0.0.1:${echo.port}'));

      final one = await CommonDeviceApi.getOneTCP(created);
      expect(one.localProt, created.localProt);
    });

    test('同主机同协议的远程端口重复时拒绝，不调用服务', () async {
      final device = await addSessionAndDevice();
      PortConfig config() => PortConfig(
        device: device,
        remotePort: echo.port,
        networkProtocol: 'tcp',
      );
      await expectLater(
        CommonDeviceApi.createOneTCP(config()),
        throwsA(cloudUnreachable),
      );

      await expectLater(
        CommonDeviceApi.createOneTCP(config()),
        throwsA(isA<RemotePortDuplicateException>()),
      );
      expect(
        await CommonDeviceApi.hostHasConflictingRemotePort(
          device,
          'udp',
          echo.port,
        ),
        isFalse,
      );
      expect(
        (await CommonDeviceApi.getAllTCP(device)).portConfigs,
        hasLength(1),
      );
    });

    test('删除端口映射与主机', () async {
      final device = await addSessionAndDevice();
      final config = PortConfig(
        device: device,
        remotePort: echo.port,
        networkProtocol: 'tcp',
      );
      await expectLater(
        CommonDeviceApi.createOneTCP(config),
        throwsA(cloudUnreachable),
      );
      final created = (await CommonDeviceApi.getAllTCP(
        device,
      )).portConfigs.single;

      await expectLater(
        CommonDeviceApi.deleteOnePortForConfig(created),
        throwsA(cloudUnreachable),
      );
      expect((await CommonDeviceApi.getAllTCP(device)).portConfigs, isEmpty);
      // 本地端口已经释放
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, created.localProt),
        throwsA(isA<SocketException>()),
      );
      // 已经删掉的映射再删一次：服务报错
      await expectLater(
        CommonDeviceApi.deleteOneTCP(created),
        throwsA(serviceError),
      );

      await expectLater(
        CommonDeviceApi.deleteOneDevice(device),
        throwsA(cloudUnreachable),
      );
      expect((await CommonDeviceApi.getAllDevice()).devices, isEmpty);
    });

    test('UDP / FTP 映射的增查删', () async {
      final device = await addSessionAndDevice();
      final udp = PortConfig(
        device: device,
        remotePort: 5353,
        networkProtocol: 'udp',
      );
      await expectLater(
        CommonDeviceApi.createOneUDP(udp),
        throwsA(cloudUnreachable),
      );
      final ftp = PortConfig(
        device: device,
        remotePort: 21,
        networkProtocol: 'tcp',
        applicationProtocol: 'ftp',
      );
      await expectLater(
        CommonDeviceApi.createOneFTP(ftp),
        throwsA(cloudUnreachable),
      );

      final udpList = await CommonDeviceApi.getAllUDP(device);
      final ftpList = await CommonDeviceApi.getAllFTP(device);
      expect(udpList.portConfigs.single.remotePort, 5353);
      expect(ftpList.portConfigs.single.remotePort, 21);
      expect(
        (await CommonDeviceApi.getOneUDP(udpList.portConfigs.single)).uuid,
        udp.uuid,
      );
      expect(
        (await CommonDeviceApi.getOneFTP(ftpList.portConfigs.single)).uuid,
        ftp.uuid,
      );
      // FTP 走 TCP：与 TCP 映射一起参与远程端口查重
      expect(
        await CommonDeviceApi.hostHasConflictingRemotePort(device, 'tcp', 21),
        isTrue,
      );

      await expectLater(
        CommonDeviceApi.deleteOnePortForConfig(udpList.portConfigs.single),
        throwsA(cloudUnreachable),
      );
      await expectLater(
        CommonDeviceApi.deleteOnePortForConfig(ftpList.portConfigs.single),
        throwsA(cloudUnreachable),
      );
      expect((await CommonDeviceApi.getAllUDP(device)).portConfigs, isEmpty);
      expect((await CommonDeviceApi.getAllFTP(device)).portConfigs, isEmpty);
    });

    test('不存在的主机抛 GrpcError', () async {
      await expectLater(
        CommonDeviceApi.getAllTCP(Device(uuid: 'missing')),
        throwsA(serviceError),
      );
      await expectLater(
        CommonDeviceApi.wakeOnLAN(Device(uuid: 'missing')),
        throwsA(serviceError),
      );
    });
  });

  group('UtilApi', () {
    test('ping 恒为 ok', () async {
      expect(await UtilApi.ping(), 'ok');
    });

    test('启动时的配置同步：云端配置 JSON 建立会话、主机与端口映射', () async {
      final response = await UtilApi.syncConfigWithJsonConfig(cloudConfig());
      expect(response.code, 0);
      await waitOnline();

      final sessions = await SessionApi.getAllSession();
      expect(sessions.sessionConfigs.single.runId, gateway.runId);
      expect(sessions.sessionConfigs.single.name, '家里');

      final devices = await CommonDeviceApi.getAllDevice();
      final device = devices.devices.single;
      expect(device.uuid, 'host-1');
      expect(device.runId, gateway.runId);
      expect(device.addr, '127.0.0.1');

      final port = (await CommonDeviceApi.getAllTCP(device)).portConfigs.single;
      expect(port.uuid, 'port-1');
      expect(port.remotePort, echo.port);
      expect(await _echoThrough(port.localProt, 'synced'), 'synced');

      // 再同步一次（应用每次启动、登录后都会同步）：不重复登录，也不重复建映射
      expect((await UtilApi.syncConfigWithJsonConfig(cloudConfig())).code, 0);
      expect((await SessionApi.getAllSession()).sessionConfigs, hasLength(1));
      expect(
        (await CommonDeviceApi.getAllTCP(device)).portConfigs,
        hasLength(1),
      );
      expect(gateway.loginCount, 1);
    });

    test('配置 JSON 不合法时返回 code 1，不抛异常', () async {
      final response = await UtilApi.syncConfigWithJsonConfig('not json');
      expect(response.code, 1);
      expect(response.msg, isNotEmpty);
    });

    test('syncConfigWithToken 在管理后端不可达时返回 code 1', () async {
      final response = await UtilApi.syncConfigWithToken();
      expect(response.code, 1);
      expect((await SessionApi.getAllSession()).sessionConfigs, isEmpty);
    });

    test('saveAllConfig / loadAllConfig 经 SharedPreferences 往返', () async {
      await UtilApi.syncConfigWithJsonConfig(cloudConfig());
      await waitOnline();
      await UtilApi.saveAllConfig();
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(
        SharedPreferencesKey.openiothubGoAarConfigKey,
      );
      expect(saved, isNotNull);
      final decoded = jsonDecode(saved!) as Map<String, dynamic>;
      expect(
        (decoded['Sessions'] as Map<String, dynamic>)['Sessions'],
        contains(gateway.runId),
      );

      // 换一个全新的服务（相当于应用重启），从本地存储恢复
      await OpenIoTHubServiceHolder.close();
      expect((await SessionApi.getAllSession()).sessionConfigs, isEmpty);
      await UtilApi.loadAllConfig();
      await waitOnline();

      expect(
        (await SessionApi.getAllSession()).sessionConfigs.single.name,
        '家里',
      );
      final device = (await CommonDeviceApi.getAllDevice()).devices.single;
      expect(device.uuid, 'host-1');
      final port = (await CommonDeviceApi.getAllTCP(device)).portConfigs.single;
      expect(port.uuid, 'port-1');
      expect(await _echoThrough(port.localProt, 'restored'), 'restored');
    });

    test('loadAllConfig 在没有保存过配置时什么都不做', () async {
      await UtilApi.loadAllConfig();
      expect((await SessionApi.getAllSession()).sessionConfigs, isEmpty);
    });

    test('setAllConfig 遇到非法 JSON 抛 GrpcError', () async {
      await expectLater(
        UtilApi.setAllConfig('not json'),
        throwsA(serviceError),
      );
    });

    test('getTokenModel 解析令牌，convertOctonaryUtf8 还原转义', () async {
      final model = await UtilApi.getTokenModel(gateway.token);
      expect(model.runId, gateway.runId);
      expect(model.host, '127.0.0.1');
      expect(model.tcpPort, gateway.port);
      await expectLater(UtilApi.getTokenModel('bad'), throwsA(serviceError));

      expect(
        await UtilApi.convertOctonaryUtf8(r'\228\184\178\229\143\163TCP'),
        '串口TCP',
      );
    });
  });

  group('内置网页用的 WebSocket API', () {
    test('VNC 网页的 websockify 地址可用：把 WebSocket 接到本机 TCP 端口', () async {
      Config.webRestfulPort = await unusedPort();
      await OpenIoTHubServiceHolder.start();

      // 与 lib/plugins/mdns_service/services/vncrfb_web_page.dart 拼出的地址一致
      final url =
          'ws://${Config.webgRpcIp}:${Config.webRestfulPort}'
          '/proxy/ws/connect/websockify?ip=127.0.0.1&port=${echo.port}';
      final ws = await WebSocket.connect(url, protocols: ['binary']);
      addTearDown(ws.close);
      expect(ws.protocol, 'binary');

      ws.add(<int>[1, 2, 3, 4]);
      final first = await ws.first.timeout(const Duration(seconds: 5));
      expect(first, <int>[1, 2, 3, 4]);
    });
  });
}
